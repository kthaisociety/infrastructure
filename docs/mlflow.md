# MLflow

Experiment tracking and model registry for the research team (IT-36), at `https://mlflow.kthais.com`.

| | |
|---|---|
| Runs, metrics, params | Postgres database `mlflow` in MLflow's compose, backed up daily ([database-backups.md](database-backups.md)) |
| Users and permissions | Database `mlflow_auth`, same Postgres, backed up daily |
| Artifacts (files, models) | GleSYS instance and bucket `kthais-mlflow-production`, through the server. **Not backed up** |
| Admin password, Flask secret key | OpenBao, `secret/mlflow/production/database/mlflow-auth` (`ADMIN_PASSWORD`, `FLASK_SECRET_KEY`), generated once. Read-only for people |
| Code | [`terraform/dokploy/mlflow.tf`](../terraform/dokploy/mlflow.tf), [`terraform/openbao/mlflow.tf`](../terraform/openbao/mlflow.tf), `mlflow` in [`terraform/openbao/projects.yaml`](../terraform/openbao/projects.yaml), [`scripts/mlflow-auth-test.py`](../scripts/mlflow-auth-test.py) |

It runs here as a Dokploy compose, like OpenBao, not through `kthaisociety/deployments`: we don't build or
release MLflow. Production only.

**Sign-in is MLflow's own** (its basic-auth app): one user per person, the username is their kthais.com
email, and an admin creates it. Every request needs the username and password. Everyone can read every
experiment; only the person who created one, and whoever they grant access, can change it. It's a stopgap
until the identity service (IT-5).

## For researchers

Ask an MLflow admin for an account. They send you a password privately; change it when you first sign in
(below).

```sh
pip install mlflow
export MLFLOW_TRACKING_URI=https://mlflow.kthais.com
export MLFLOW_TRACKING_USERNAME=you@kthais.com
export MLFLOW_TRACKING_PASSWORD=<your password>
```

Or, instead of the last two, a file `~/.mlflow/credentials` (`chmod 600` it). The environment variables win
over it:

```ini
[mlflow]
mlflow_tracking_username = you@kthais.com
mlflow_tracking_password = <your password>
```

```python
import mlflow

mlflow.set_experiment("my-experiment")
with mlflow.start_run():
    mlflow.log_param("lr", 0.001)
    mlflow.log_metric("loss", 0.42)
    mlflow.log_artifact("model.pt")
```

The UI asks for the same username and password.

**Letting others change your experiment.** Everyone can already see it. To let a colleague log runs to it
(`EDIT`) or also delete and share it (`MANAGE`), with `pip install 'mlflow[auth]'` (plain `mlflow` can log
runs but not use these calls: they need Flask-WTF):

```python
from mlflow.server import get_app_client

client = get_app_client("basic-auth", tracking_uri="https://mlflow.kthais.com")
client.grant_user_permission("colleague@kthais.com", "experiment", "<experiment id>", "EDIT")
```

**Changing your password:** in the UI, at `https://mlflow.kthais.com/#/account`. At least 12 characters;
make it long and random.

## Users

The admin account is `admin`, with `ADMIN_PASSWORD` from `secret/mlflow/production/database/mlflow-auth`.
Use it only to manage users, never to log runs. Users are managed in the UI: sign in as `admin` and open
`https://mlflow.kthais.com/#/admin`, which lists every user.

- **Onboarding:** **Create User**. The username is their kthais.com email, all lowercase; MLflow doesn't
  check this, so get it right. Generate a random password (32 characters), send it to them privately, and
  have them change it at `#/account` when they first sign in.
- **Offboarding:** when someone leaves KTHAIS or the research team, select them and **Delete users**.
  Nothing does this automatically: compare the list with the member list each semester. Their
  experiments and runs stay; other users can read them, and an admin can still change them.
- **Forgotten password:** delete and create again. That loses the grants others gave them.

`admin`'s password changes only through MLflow (`/#/account`, signed in as `admin`), never through
OpenBao: MLflow reads `ADMIN_PASSWORD` only when it starts with no users. If you change it, the value in
OpenBao is stale; say so where the team keeps such notes.

## Setting it up

1. **`dnscontrol`**: `mlflow` pointing at the Synapse host, like `bao`. Merge it first, so Let's Encrypt
   can issue the certificate.
2. **This repo**: merge the PR. The apply runs glesys (instance, bucket, credential), then openbao
   (`secret/mlflow/production/storage`, `secret/mlflow/production/database/mlflow-auth`, the
   `mlflow-production` policy and token), then dokploy (the project, vault provider, compose and two backups).
3. Check:
   - Dokploy → `mlflow` → the compose's logs: `postgres` ready, then `mlflow` creating its tables,
     `Created admin user 'admin'`, and starting.
   - `https://mlflow.kthais.com` asks for a username and password; `http://` redirects.
   - Add yourself (Users, above), then run the snippet above from a laptop: the run and its artifact show
     in the UI, and the artifact is in the bucket.
   - The compose → Backups → **Run Manual Backup** on both: dumps arrive in
     `kthais-database-backups/<app_name>_postgres/mlflow/` and `…_postgres/mlflow_auth/`.
   - The sign-in test passes (next section).

## Checking the sign-in

[`scripts/mlflow-auth-test.py`](../scripts/mlflow-auth-test.py) checks that nothing gets in without a
correct password. It tries:

- every route the server has, without credentials;
- wrong, empty, malformed and forged credentials;
- path tricks around the routes MLflow leaves open (`/health`, the UI's files, `server-info`).

Run it after setting up, after every MLflow bump, and after any change to the compose's sign-in or Traefik
labels. It changes nothing on the server, and takes a minute or two (about 900 requests, below the rate
limit). It needs MLflow at the server's exact version (it checks), and any user's credentials, such as
your own:

```sh
pip install 'mlflow[auth]==3.18.0'
export MLFLOW_TRACKING_USERNAME=you@kthais.com MLFLOW_TRACKING_PASSWORD=<your password>
scripts/mlflow-auth-test.py
```

To also check that going straight to the container, past Traefik, needs the password, run it on the server,
on `dokploy-network`, with the MLflow image from `mlflow.tf` and the two variables in an env file:

```sh
sudo docker run --rm --network dokploy-network --env-file creds.env \
  -e MLFLOW_AUTH_TEST_DIRECT_URL=http://<app_name>-mlflow-1:5000 \
  -v "$PWD/mlflow-auth-test.py:/t.py:ro" <image> python /t.py
```

If it fails:

- **A route answers without a password:** don't add users until it's understood.
- **After a bump, a new route or `server-info` field:** read what it returns. If it's meant to be open
  and holds nothing private, add it to `OPEN_ROUTES` or `SERVER_INFO_FIELDS` in the script, with the reason.

It doesn't check permissions between users (READ vs EDIT), the rate limit, or that Postgres stays off
`dokploy-network`.

## Upgrading

The images are pinned in `terraform/dokploy/mlflow.tf`. MLflow migrates both databases on start, and
rolling the image back doesn't undo that. So, for an MLflow bump:

1. The compose → Backups → **Run Manual Backup** on both, and check the dumps arrived.
2. Merge the bump. The logs show the migrations, then the server.
3. Run the sign-in test with the new version (above).
4. If it fails: restore those dumps (below) and go back to the previous image.

Postgres follows `17-alpine`. A new major version needs a dump and restore, not a bump.

The sign-in is still called experimental by MLflow (a warning in the logs on every start), so read the
release notes' auth section before a bump.

## Restoring the database

As in [database-backups.md](database-backups.md#without-dokploy-disaster-recovery-or-into-another-database),
with MLflow's names: the user is `mlflow`, the database `mlflow` (runs) or `mlflow_auth` (users).
`<app_name>` is the compose's App Name (Dokploy → the compose → General).

The dumps aren't in `<app_name>/` as on that page, but in a folder per database,
`<app_name>_postgres/mlflow/` and `<app_name>_postgres/mlflow_auth/`. With that page's credential and
`s3` helper:

```sh
s3 lsf :s3:kthais-database-backups/<app_name>_postgres/mlflow/       # mlflow's dumps, newest last
s3 lsf :s3:kthais-database-backups/<app_name>_postgres/mlflow_auth/  # mlflow_auth's
s3 copyto :s3:kthais-database-backups/<app_name>_postgres/mlflow/<timestamp>.sql.gz /out/app.sql.gz       # mlflow
s3 copyto :s3:kthais-database-backups/<app_name>_postgres/mlflow_auth/<timestamp>.sql.gz /out/app.sql.gz  # or mlflow_auth
sudo gunzip /tmp/app.sql.gz                                          # now /tmp/app.sql
```

Then restore. Stop `mlflow` first, so nothing writes:

```sh
sudo docker stop $(sudo docker ps -q --filter label=com.docker.compose.project=<app_name> --filter label=com.docker.compose.service=mlflow)
DB=$(sudo docker ps -q --filter label=com.docker.compose.project=<app_name> --filter label=com.docker.compose.service=postgres)
sudo docker cp /tmp/app.sql "$DB":/tmp/app.dump
sudo docker exec "$DB" pg_restore -U mlflow -d <mlflow or mlflow_auth> --no-owner --no-privileges \
  --clean --if-exists --single-transaction /tmp/app.dump
```

Then Deploy the compose again. Restoring only `mlflow_auth` brings back users and grants as they were;
restoring only `mlflow` can leave grants for experiments that no longer exist, which is harmless.

## Memory

MLflow shares the Dokploy host with every other app, so `terraform/dokploy/mlflow.tf` keeps it small: two
web workers instead of four (`MLFLOW_WORKERS`), no server-side GenAI jobs
(`MLFLOW_SERVER_ENABLE_JOB_EXECUTION = "false"`), and a limit of 1.5 GB on the container (`mem_limit`).
Memory used by MLflow's programs, measured locally on 2026-12-20 (arm64, MLflow 3.18.0):

| | MLflow's defaults | These settings |
|---|---|---|
| Idle | 2.5 GB | 0.6 GB |
| After 24 runs | 2.7 GB | 0.75 GB |
| After 750 runs, 16 at a time | not measured | 1.2 GB, where it levels off |

Postgres comes on top: 0.1 to 0.25 GB.

- **Past the limit**, the kernel kills a process in MLflow's container, not another app's. Requests it was
  handling fail. If it happens, raise the limit, after checking that the host has room.
- **Without the jobs**, these answer with an error that names the setting: automatic scoring of new traces,
  and evaluations, prompt optimization and issue detection started from the UI. `mlflow.genai.evaluate()` in
  a script still works, since it runs on the researcher's machine. Turning the jobs on starts nine more
  processes, about 1.6 GB, so raise the limit with it.

## Things to know

- **Deleting or replacing the compose deletes both databases.** Dokploy removes a compose's volumes with
  it. Nothing stops a plan from doing that yet: `prevent_destroy` goes on the compose once MLflow runs,
  before anyone logs to it (`mlflow.tf` says why). Until then, check every plan for it; after that, never
  work around it without fresh dumps.
- **Postgres has no password.** It's on the compose's own network only, where just `mlflow` can reach it.
  Keep it off `dokploy-network`.
- **What the sign-in doesn't do.** No single sign-on, no MFA, no lockout after wrong passwords, and
  nothing removes people who leave. Permissions keep people from changing each other's work by accident;
  don't rely on them to keep secrets from other users. Any user can list all usernames.
- **Rate limit.** Traefik allows each IP 100 requests a second on average, bursts of 500, then answers
  429. Generous for training scripts; it slows password guessing but doesn't stop it, so passwords must be
  long and random.
- **The MLflow Assistant stays off.** With sign-in on, its tools would run on the server; MLflow refuses
  it to anyone not on the server itself (403) unless `MLFLOW_ENABLE_REMOTE_ASSISTANT` is set. Never set it.
- **A deleted user or changed password can work for up to a minute** on other server workers
  (`auth_cache_ttl_seconds = 60`, which saves hashing the password on every request).
- **A `Bearer` or `Digest` login gets 500, not 401**, on most routes, with an `AttributeError` in the
  logs: with that cache on, MLflow 3.18 tries to hash the missing password and crashes. It happens in the
  sign-in check, before anything else runs, so nobody gets in. Scanners will trigger it.
- **Artifacts are never expired.** Deleting a run in MLflow only marks it deleted; `mlflow gc` removes it
  and its artifacts.
- **Changing the bucket's credential needs a Deploy** of the compose: Dokploy reads OpenBao only when it
  deploys.
