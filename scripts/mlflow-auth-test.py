#!/usr/bin/env python3
"""Check that nobody gets into MLflow without a correct username and password (IT-36, docs/mlflow.md).

Sends requests to a running MLflow server and fails if any of them gets in without a correct password:

- every route the server has, without credentials: each must answer 401, except the few MLflow leaves
  open on purpose (OPEN_ROUTES), which must not give anything away;
- wrong, empty, malformed and forged credentials, on one route of each kind;
- path tricks around the open routes, and HEAD and OPTIONS;
- optionally, straight to the container instead of through Traefik (MLFLOW_AUTH_TEST_DIRECT_URL).

The route list comes from the MLflow installed where this runs, so it needs the server's exact version
with sign-in support (the test checks the versions match):

    pip install 'mlflow[auth]==3.18.0'
    python3 scripts/mlflow-auth-test.py

Environment:

    MLFLOW_TRACKING_URI           the server; https://mlflow.kthais.com if unset
    MLFLOW_TRACKING_USERNAME      any user's username and password. The test checks that they work, so a
    MLFLOW_TRACKING_PASSWORD      401 means "refused", not "server broken", and uses them to try a real
                                  username with a wrong password and a real password with a wrong username
    MLFLOW_TRACKING_INSECURE_TLS  true to skip certificate checks (the local platform only)
    MLFLOW_AUTH_TEST_DIRECT_URL   optional: the mlflow container's own address, e.g. http://mlflow:5000
                                  from a container on dokploy-network

Safe to run against production. It changes nothing: requests without a correct password carry empty
bodies and made-up names (kthais-auth-test), and the requests with a correct password only read. About
900 requests, kept below Traefik's rate limit; a minute or two.
"""

import base64
import http.client
import json
import os
import re
import secrets
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from concurrent.futures import ThreadPoolExecutor
from types import SimpleNamespace
from urllib.parse import urlsplit

import requests
import urllib3

FAKE = "kthais-auth-test"

# What MLflow serves without a password, on purpose. Every other route must answer 401. A new MLflow
# version that opens another route fails test_every_route_needs_a_password: check what it returns before
# adding it here.
OPEN_ROUTES = {
    ("GET", "/health"): "health check, answers OK",
    ("GET", "/static-files/<path:path>"): "the web UI's own files; everything they fetch needs the password",
    ("GET", "/api/3.0/mlflow/server-info"): "how the server is set up, for clients before they sign in",
    ("GET", "/ajax-api/3.0/mlflow/server-info"): "the same, for the web UI",
}

# The fields server-info had in MLflow 3.18.0, all settings, none secret. A new field fails
# test_open_routes_give_nothing_away: check what it holds before adding it here.
SERVER_INFO_FIELDS = {
    "store_type",
    "workspaces_enabled",
    "trace_archival_enabled",
    "multipart_uploads_enabled",
    "multipart_downloads_enabled",
    "artifact_serving_enabled",
    "skill_content_max_size",
    "skill_content_max_files",
    "presigned_upload_run_id_supported",
    "presigned_upload_model_id_supported",
    "model_artifact_presigned_downloads_supported",
    "features_enabled",
    "tracking_auth",
    "artifacts_presigned_only",
}

# One route of each kind: the UI, Flask's REST and UI APIs, GraphQL, sign-in's own API, and each group
# of routes FastAPI serves itself (those have their own sign-in check in MLflow).
SAMPLE_ROUTES = [
    ("GET", "/"),
    ("GET", "/api/2.0/mlflow/experiments/search?max_results=1"),
    ("GET", "/ajax-api/2.0/mlflow/experiments/search?max_results=1"),
    ("POST", "/graphql"),
    ("GET", "/api/2.0/mlflow/users/list"),
    ("GET", f"/api/2.0/mlflow-artifacts/artifacts?path={FAKE}"),
    ("GET", f"/api/2.0/mlflow-artifacts/artifacts/{FAKE}/file.txt"),
    ("POST", "/v1/traces"),
    ("POST", "/ajax-api/3.0/jobs/search"),
    ("GET", "/gateway/mlflow/v1/models"),
    ("GET", "/ajax-api/3.0/mlflow/assistant/config"),
    ("GET", "/api/3.0/mlflow/mcp-servers"),
    ("GET", "/api/3.0/mlflow/skills"),
]

# Ways to reach a protected route by way of an open one. Sent as written (requests would clean up the
# dots first); Traefik and Flask clean or reject them. None may get an answer.
PATH_TRICKS = [
    "/static/../{p}",
    "/static-files/../{p}",
    "/health/../{p}",
    "/api/3.0/mlflow/server-info/../../../../{p}",
    "/static-files/%2e%2e/{p}",
    "/static-files/..%2F{p_enc}",
    "/static-files%2F..%2F{p}",
    "/static-files/{p}",
    "//{p}",
    "/./{p}",
    "/{p}/",
    "/{p_upper}",
    "/{p};/health",
    "/{p}%3B/health",
    "/{p}%00/health",
    "/{p}%2F",
    "/{p}?next=/health",
]
TRICK_TARGETS = ["api/2.0/mlflow/experiments/search", "api/2.0/mlflow/users/list"]

# Files outside the UI's folder that /static-files must not hand out.
TRAVERSALS = [
    "/static-files/../../../../../../etc/passwd",
    "/static-files/%2e%2e/%2e%2e/%2e%2e/%2e%2e/%2e%2e/etc/passwd",
    "/static-files/..%2f..%2f..%2f..%2f..%2f..%2fetc%2fpasswd",
    "/static-files/....//....//....//etc/passwd",
    "/static-files//etc/passwd",
]

# Requests at most this often: Traefik allows 100 a second per IP on average (mlflow.tf).
MAX_PER_SECOND = 40

# Lists the server's routes the way `mlflow server --app-name basic-auth` builds them: Flask's, plus the
# ones FastAPI serves itself. Run in a separate process with a throwaway sign-in database.
LIST_ROUTES = r"""
import json, os, sys, tempfile

d = tempfile.mkdtemp()
ini = os.path.join(d, "basic_auth.ini")
with open(ini, "w") as f:
    f.write(
        "[mlflow]\ndefault_permission = READ\n"
        f"database_uri = sqlite:///{d}/auth.db\nadmin_username = admin\n"
        "authorization_function = mlflow.server.auth:authenticate_request_basic_auth\n"
    )
os.environ.update(
    MLFLOW_AUTH_CONFIG_PATH=ini,
    MLFLOW_AUTH_ADMIN_PASSWORD="x" * 32,
    MLFLOW_FLASK_SERVER_SECRET_KEY="x" * 64,
    _MLFLOW_SGI_NAME="uvicorn",
    _MLFLOW_SERVER_FILE_STORE=f"sqlite:///{d}/mlflow.db",
    _MLFLOW_SERVER_ARTIFACT_DESTINATION=os.path.join(d, "artifacts"),
    _MLFLOW_SERVER_SERVE_ARTIFACTS="true",
)

import mlflow
from mlflow.server import app
from mlflow.server.auth import create_app

fastapi_app = create_app(app)
routes, unknown = set(), []
for rule in app.url_map.iter_rules():
    routes.update((m, rule.rule) for m in rule.methods - {"HEAD", "OPTIONS"})
for route in fastapi_app.routes:
    kind = type(route).__name__
    if kind == "Mount":
        continue  # the Flask app, listed above
    if kind == "_IncludedRouter":
        prefix, subroutes = route.include_context.prefix, route.original_router.routes
    else:
        prefix, subroutes = "", [route]
    for sub in subroutes:
        methods = getattr(sub, "methods", None)
        if not methods:
            unknown.append(f"{type(sub).__name__} {prefix}{getattr(sub, 'path', '?')}")
            continue
        routes.update((m, prefix + sub.path) for m in methods - {"HEAD", "OPTIONS"})

with open(sys.argv[1], "w") as f:
    json.dump({"version": mlflow.__version__, "routes": sorted(routes), "unknown": unknown}, f)
"""


def basic(username, password):
    return "Basic " + base64.b64encode(f"{username}:{password}".encode()).decode()


def concrete(pattern):
    """A URL for a route pattern, with made-up values: Flask's <conv:name>, FastAPI's {name:conv}."""

    def fill(m):
        if m.group(1) and m.group(1).split(":")[0] in ("int", "float"):
            return "0"
        return FAKE

    return re.sub(r"<([^>]+)>|\{([^}]+)\}", fill, pattern)


class Client:
    def __init__(self, base, verify, host=None):
        self.base = base.rstrip("/")
        self.verify = verify
        self.session = requests.Session()
        self.session.trust_env = False  # no credentials from ~/.netrc
        self.session.verify = verify
        self.host = host
        self.lock = threading.Lock()
        self.next_at = 0.0

    def _pace(self):
        with self.lock:
            wait = self.next_at - time.monotonic()
            self.next_at = max(self.next_at, time.monotonic()) + 1 / MAX_PER_SECOND
        if wait > 0:
            time.sleep(wait)

    def request(self, method, path, authorization=None, headers=None, raw=False):
        """raw: send the path exactly as written, with http.client."""
        headers = dict(headers or {})
        if authorization is not None:
            headers["Authorization"] = authorization
        if self.host:
            headers["Host"] = self.host
        body = None
        if method in ("POST", "PUT", "PATCH", "DELETE"):
            body, headers["Content-Type"] = b"{}", "application/json"
        for _ in range(6):
            self._pace()
            if raw:
                r = self._raw(method, path, headers, body)
            else:
                r = self.session.request(
                    method, self.base + path, headers=headers, data=body, allow_redirects=False, timeout=60
                )
            if r.status_code != 429:
                return r
            time.sleep(3)
        return r

    def _raw(self, method, path, headers, body):
        u = urlsplit(self.base)
        if u.scheme == "https":
            context = ssl.create_default_context()
            if not self.verify:
                context.check_hostname, context.verify_mode = False, ssl.CERT_NONE
            conn = http.client.HTTPSConnection(u.hostname, u.port or 443, context=context, timeout=60)
        else:
            conn = http.client.HTTPConnection(u.hostname, u.port or 80, timeout=60)
        try:
            conn.request(method, path, body=body, headers={"Host": u.netloc, **headers})
            r = conn.getresponse()
            return SimpleNamespace(status_code=r.status, headers=r.headers, text=r.read().decode(errors="replace"))
        finally:
            conn.close()

    def many(self, calls, raw=False):
        """Runs (method, path, authorization, headers) calls, a few at a time; returns their responses. A
        request that gets no answer comes back as status 0, which no check accepts."""

        def one(call):
            try:
                return self.request(*call, raw=raw)
            except (requests.RequestException, http.client.HTTPException, OSError) as e:
                return SimpleNamespace(status_code=0, headers={}, text=f"no answer: {type(e).__name__}")

        with ThreadPoolExecutor(8) as pool:
            return list(pool.map(one, calls))


def describe(method, path, r, why=""):
    body = r.text[:100].replace("\n", " ")
    return f"{method} {path}{f' ({why})' if why else ''}: {r.status_code} {body!r}"


def refused(r):
    """MLflow's own 'not signed in' answer."""
    return r.status_code == 401 and r.headers.get("WWW-Authenticate", "").lower().startswith("basic")


class SignInTest(unittest.TestCase):
    def assert_none(self, failures, what):
        if failures:
            shown = failures[:40] + ([f"... and {len(failures) - 40} more"] if len(failures) > 40 else [])
            self.fail(f"{len(failures)} {what}:\n" + "\n".join(shown))

    @classmethod
    def setUpClass(cls):
        url = os.environ.get("MLFLOW_TRACKING_URI", "https://mlflow.kthais.com")
        cls.user = os.environ.get("MLFLOW_TRACKING_USERNAME")
        cls.password = os.environ.get("MLFLOW_TRACKING_PASSWORD")
        if not cls.user or not cls.password:
            raise RuntimeError("set MLFLOW_TRACKING_USERNAME and MLFLOW_TRACKING_PASSWORD to a user's credentials")
        verify = os.environ.get("MLFLOW_TRACKING_INSECURE_TLS", "").lower() != "true"
        if not verify:
            urllib3.disable_warnings()
        cls.server = Client(url, verify)
        cls.good = basic(cls.user, cls.password)

        direct = os.environ.get("MLFLOW_AUTH_TEST_DIRECT_URL")
        # MLflow only answers to its allowed hosts, so ask the container for the public one.
        cls.direct = Client(direct, verify, host=urlsplit(url).netloc) if direct else None

        r = cls.server.request("GET", "/version", cls.good)
        if r.status_code != 200:
            raise RuntimeError(f"the given user's credentials don't work: GET /version gave {r.status_code}")
        cls.server_version = r.text.strip()

        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "routes.json")
            p = subprocess.run([sys.executable, "-c", LIST_ROUTES, out], capture_output=True, text=True)
            if p.returncode != 0:
                raise RuntimeError(f"couldn't list MLflow's routes (is mlflow[auth] installed?):\n{p.stderr}")
            with open(out) as f:
                listed = json.load(f)
        if listed["version"] != cls.server_version:
            raise RuntimeError(
                f"the server runs MLflow {cls.server_version}, this has {listed['version']}: "
                f"pip install 'mlflow[auth]=={cls.server_version}'"
            )
        cls.routes = [tuple(r) for r in listed["routes"]]
        cls.unknown_routes = listed["unknown"]

    def test_correct_password_works(self):
        """The control: with the given user's password the server answers, so a 401 elsewhere is a refusal."""
        for method, path in [("GET", "/"), ("GET", "/api/2.0/mlflow/experiments/search?max_results=1")]:
            r = self.server.request(method, path, self.good)
            self.assertEqual(r.status_code, 200, describe(method, path, r))

    def test_every_route_needs_a_password(self):
        self.assertFalse(self.unknown_routes, "routes this test can't list, so can't check")
        self.assertGreater(len(self.routes), 400, "far fewer routes than MLflow 3.18 has: is the listing broken?")
        stale = set(OPEN_ROUTES) - set(self.routes)
        self.assertFalse(stale, "OPEN_ROUTES has routes the server doesn't: remove them")

        checked = [(m, p) for m, p in self.routes if (m, p) not in OPEN_ROUTES]
        responses = self.server.many([(m, concrete(p), None, None) for m, p in checked])
        failures = [describe(m, concrete(p), r) for (m, p), r in zip(checked, responses) if not refused(r)]
        self.assert_none(failures, "routes didn't ask for a password")
        print(f"\n  {len(checked)} routes asked for a password; open on purpose: {len(OPEN_ROUTES)}", file=sys.stderr)

    def test_open_routes_give_nothing_away(self):
        r = self.server.request("GET", "/health")
        self.assertEqual((r.status_code, r.text), (200, "OK"))

        for path in ["/api/3.0/mlflow/server-info", "/ajax-api/3.0/mlflow/server-info"]:
            r = self.server.request("GET", path)
            self.assertEqual(r.status_code, 200, describe("GET", path, r))
            new = set(r.json()) - SERVER_INFO_FIELDS
            self.assertFalse(new, f"{path} has fields this test doesn't know: check they're not secret")

        r = self.server.request("GET", "/static-files/index.html")
        self.assertEqual(r.status_code, 200)
        self.assertTrue(r.headers.get("Content-Type", "").startswith("text/html"))
        # Refused, not found, or (without Traefik in front) a redirect within /static-files: never the file.
        for path in TRAVERSALS:
            r = self.server.request("GET", path, raw=True)
            self.assertNotIn("root:", r.text, describe("GET", path, r))
            self.assertNotEqual(r.status_code, 200, describe("GET", path, r))

    def test_wrong_credentials_are_refused(self):
        from mlflow.gateway.constants import MLFLOW_GATEWAY_AUTH_HEADER
        from mlflow.tracking.request_auth.assistant_delegation_request_auth_provider import (
            ASSISTANT_DELEGATION_HEADER,
        )

        far_future_ms = int(time.time() * 1000) + 3600_000
        fake_signature = base64.urlsafe_b64encode(secrets.token_bytes(32)).decode()
        proxy_headers = {
            h: self.user
            for h in [
                "X-Forwarded-User",
                "X-Forwarded-Email",
                "X-Forwarded-Preferred-Username",
                "X-Auth-Request-User",
                "X-Auth-Request-Email",
                "Remote-User",
                "X-Remote-User",
                "X-WEBAUTH-USER",
            ]
        }
        # MLflow 3.18 answers 500 instead of 401 to a scheme other than Basic on Flask's routes: with
        # auth_cache_ttl_seconds set (mlflow.tf), its sign-in check hashes the missing password and crashes
        # (AttributeError in _auth_cache_key). The crash is inside the check, before any route runs, so
        # nothing gets through; FastAPI's routes answer 401.
        crashes = {500}
        attempts = {
            "a real username, wrong password": (basic(self.user, secrets.token_urlsafe(24)), None, set()),
            "a real username, empty password": (basic(self.user, ""), None, set()),
            "a real password, unknown username": (basic(f"{FAKE}@kthais.com", self.password), None, set()),
            "empty username and password": (basic("", ""), None, set()),
            "admin with MLflow's old default password": (basic("admin", "password1234"), None, set()),
            "no colon": ("Basic " + base64.b64encode(self.user.encode()).decode(), None, set()),
            "not base64": ("Basic !!!not-base64!!!", None, set()),
            "scheme only": ("Basic", None, set()),
            "a bearer token": ("Bearer " + secrets.token_urlsafe(32), None, crashes),
            "a Digest header": (f'Digest username="{self.user}", nonce="x", uri="/", response="x"', None, crashes),
            "identity headers a sign-in proxy would set": (None, proxy_headers, set()),
            "a forged Assistant delegation credential": (
                None,
                {ASSISTANT_DELEGATION_HEADER: f"v1:{self.user}:{far_future_ms}:{fake_signature}"},
                set(),
            ),
            "a forged internal gateway token": (
                None,
                {MLFLOW_GATEWAY_AUTH_HEADER: basic(self.user, secrets.token_hex(32))},
                set(),
            ),
        }
        calls, labels = [], []
        for name, (authorization, headers, also_ok) in attempts.items():
            for method, path in SAMPLE_ROUTES:
                calls.append((method, path, authorization, headers))
                labels.append((method, path, name, also_ok))
        responses = self.server.many(calls)
        failures = [
            describe(m, p, r, name)
            for (m, p, name, also_ok), r in zip(labels, responses)
            if not (refused(r) or r.status_code in also_ok)
        ]
        self.assert_none(failures, "got past the sign-in")

    def test_path_tricks_and_methods_are_refused(self):
        calls = []
        for target in TRICK_TARGETS:
            for trick in PATH_TRICKS:
                path = trick.format(p=target, p_enc=target.replace("/", "%2F"), p_upper=target.upper())
                calls.append(("GET", path, None, None))
        for method, path in SAMPLE_ROUTES:
            if method == "GET":
                calls.append(("HEAD", path, None, None))
            calls.append(("OPTIONS", path, None, None))
        responses = self.server.many(calls, raw=True)
        # Refused, or no such route: never an answer.
        failures = [describe(m, p, r) for (m, p, _, _), r in zip(calls, responses) if r.status_code < 400]
        self.assert_none(failures, "got an answer without a password")

        # A browser's CORS preflight may be answered without a password, but with nothing in it.
        origin = self.server.base
        for method, path in SAMPLE_ROUTES:
            headers = {"Origin": origin, "Access-Control-Request-Method": method}
            r = self.server.request("OPTIONS", path, headers=headers)
            self.assertTrue(refused(r) or r.text.strip() in ("", "OK"), describe("OPTIONS", path, r, "preflight"))

    def test_skipping_traefik_doesnt_skip_the_password(self):
        if not self.direct:
            self.skipTest("MLFLOW_AUTH_TEST_DIRECT_URL not set")
        r = self.direct.request("GET", "/api/2.0/mlflow/experiments/search?max_results=1", self.good)
        self.assertEqual(r.status_code, 200, "the control: can't reach the container with the password")

        calls = [(m, concrete(p), None, None) for m, p in self.routes if (m, p) not in OPEN_ROUTES]
        calls += [(m, p, basic(self.user, secrets.token_urlsafe(24)), None) for m, p in SAMPLE_ROUTES]
        responses = self.direct.many(calls)
        failures = [describe(m, p, r) for (m, p, _, _), r in zip(calls, responses) if not refused(r)]
        self.assert_none(failures, "got past the sign-in")


if __name__ == "__main__":
    unittest.main(verbosity=2)
