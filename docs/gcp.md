# Google Cloud

_Written 2026-10-11. The provisioner project was made on 2026-10-12, and `kthais-identity` and
`kthais-mattermost` were created by the first apply on 2026-10-13. Still open: whether those two are
owned by named people or by a Google group._

KTHAIS uses Google Cloud for almost nothing but sign-in. An audit of the kthais.com organization on
2026-10-11 found 42 projects and, across all of them, no machines, buckets or databases that we run.
What we rely on is a handful of sign-in clients and one service account.

The organization is being reduced to seven projects:

| Name | ID | How it's made | What it holds |
|---|---|---|---|
| provisioner | set in `tofu.yml`, see below | By hand, once. The only project that isn't in code | The accounts CI runs OpenTofu as, and the sign-in from GitHub Actions |
| identity | `kthais-identity` | By OpenTofu | The one Google sign-in client, used by the [identity service](identity-service.md), and the account that manages Google Workspace |
| mattermost | `kthais-mattermost` | By OpenTofu | Mattermost's sign-in client |
| lucid | `kthais-lucid` | By OpenTofu | Lucid's Gmail clients, one per environment, for "Connect Gmail". Lucid's sign-in goes through identity |
| course-community | `kthais-course-community` | By OpenTofu | KTH Course Community's sign-in clients, one per environment. It signs people in itself, not through identity |
| orbit | `kthais-orbit` | By OpenTofu | Orbit's sign-in clients, one per environment. It signs people in itself until it moves to identity, then the project goes |
| kortslutning | `kthais-kortslutning` | By OpenTofu | kortslutning's sign-in clients (the `ktha.is` dashboard), one per environment. It signs people in itself until it moves to identity, then the project goes |

### Why the IDs start with `kthais-`

We call the projects provisioner, identity, mattermost, lucid, course-community, orbit and kortslutning, and those are
their names in the console. Their IDs can't be those words:

- **An ID has to be unique across all of Google Cloud**, not only inside our organization. Bare words
  are long gone: someone else's project is already `mattermost`.
- **Left to itself, Google adds a random number**, which is how the old projects got IDs like
  `mattermost-423409` and `clean-healer-452020-n9`. Those say nothing about whose they are.
- **An ID can never be changed**, and it shows up everywhere: in code, in service account addresses
  (`workspace-admin@kthais-identity.iam.gserviceaccount.com`) and in logs.

So each ID is `kthais-` plus the name: readable, clearly ours, and chosen once.

Every project that exists today is on its way out ([Projects being retired](#projects-being-retired)).

## What's in code

`terraform/gcp` creates `kthais-identity`, `kthais-mattermost`, `kthais-lucid`,
`kthais-course-community`, `kthais-orbit` and `kthais-kortslutning`: the project, its owners, the APIs it needs, and in
`kthais-identity` the `workspace-admin` service account. The list is `local.projects` in
[`projects.tf`](../terraform/gcp/projects.tf).

Google also turns on about twenty APIs of its own on every new project (BigQuery, Cloud Storage, Logging,
Monitoring and others), on top of the ones we enable. They're free, we don't use them, and the code
leaves them alone. The provisioner project has them too.

A project's owners are exactly the members listed there, plus CI: someone made owner by hand is removed
by the next apply. Other roles on a project aren't touched. For mattermost the list is the two
organization admins; [identity-service.md](identity-service.md) calls for a Google group, which has to
exist first. Identity's and kortslutning's owners are the two organization admins and Pavlos, Lucid's are
Sam, Angelos and Pavlos, Course Community's are Sam and Pavlos, and Orbit's are Sam, Sreenija and Pavlos.

## Made by hand

These can't be in code. Each is listed here so it can be rebuilt.

### Sign-in clients

Google has no API to create the OAuth clients behind "Sign in with Google", as far as we know. They're
made in the console (APIs & Services → Credentials) of the project that holds them.

| Project | Client | Used by | Its ID and secret are set in |
|---|---|---|---|
| `kthais-identity` | `identity-production`, made 2026-11-14 | the identity service on production, `https://identity.kthais.com/auth/callback`, and through it every KTHAIS app | OpenBao, `secret/identity-service/production`, as `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` |
| `kthais-identity` | `identity-staging`, made 2026-11-14 | the identity service on staging, `https://identity-staging.kthais.com/auth/callback` | OpenBao, `secret/identity-service/staging`, as `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` |
| `kthais-mattermost` | not made yet | `chat.aisociety.se` | Mattermost's own settings |
| `kthais-lucid` | `lucid-gmail-production`, made 2026-11-05 | Lucid's "Connect Gmail" on production, `https://lucid.kthais.com/auth/gmail/callback` | OpenBao, `secret/lucid/production`, as `GMAIL_CLIENT_ID` and `GMAIL_CLIENT_SECRET` |
| `kthais-lucid` | `lucid-gmail-staging`, made 2026-11-05 | Lucid's "Connect Gmail" on staging, `https://lucid-staging.kthais.com/auth/gmail/callback` | OpenBao, `secret/lucid/staging`, as `GMAIL_CLIENT_ID` and `GMAIL_CLIENT_SECRET` |
| `kthais-course-community` | `course-community-production`, made 2026-11-24 | KTH Course Community's sign-in on production, `https://kthcoursecommunity.kthais.com/api/auth/callback/google` | OpenBao, `secret/kth-course-community/production`, as `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` |
| `kthais-course-community` | `course-community-staging`, made 2026-11-24 | KTH Course Community's sign-in on staging, `https://kthcoursecommunity-staging.kthais.com/api/auth/callback/google`, and on a developer's own machine, `http://localhost:3000/api/auth/callback/google` (added 2026-11-28) | OpenBao, `secret/kth-course-community/staging`, as `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` |
| `kthais-orbit` | `orbit-production`, made 2026-12-08 | Orbit's sign-in on production, `https://orbit.kthais.com/auth/callback` | OpenBao, `secret/orbit/production`, as `OIDC_CLIENT_ID` and `OIDC_CLIENT_SECRET` |
| `kthais-orbit` | `orbit-staging`, made 2026-12-08 | Orbit's sign-in on staging, `https://orbit-staging.kthais.com/auth/callback` | OpenBao, `secret/orbit/staging`, as `OIDC_CLIENT_ID` and `OIDC_CLIENT_SECRET` |
| `kthais-kortslutning` | `kortslutning-production`, made 2026-12-27 | kortslutning's dashboard on production, `https://app.ktha.is/api/auth/callback/google` | OpenBao, `secret/kortslutning/production`, as `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` |
| `kthais-kortslutning` | `kortslutning-staging`, made 2026-12-27 | kortslutning's dashboard on staging, `https://app-staging.ktha.is/api/auth/callback/google`, and on a developer's own machine, `http://localhost:3000/api/auth/callback/google` | OpenBao, `secret/kortslutning/staging`, as `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` |

When a client is made, write its name and redirect addresses here.

Lucid has one client per environment, each with only its own callback, so staging's client can't be used
to get a production grant. Both sit behind one consent screen, also made by hand (Google Auth Platform →
Get started): app name `Lucid`, audience **Internal**, and
`https://www.googleapis.com/auth/gmail.readonly` under Data access. Internal limits it to kthais.com
accounts, which is why Gmail read-only, a restricted scope, needs no review by Google.

KTH Course Community gets one client per environment too, for the same reason. Its consent screen is
the opposite of Lucid's: audience **External**, because its users are any KTH student, signing in with
whatever Google account they have. An External screen left in Testing only lets the test users listed
on it sign in, so it has to be published. It asks for nothing beyond sign-in (`openid`, `email`,
`profile`). It is an exception to "every app signs in through identity": identity only covers
kthais.com sign-ins for now (Linear IT-53).

Orbit gets one client per environment as well. Its consent screen is like Lucid's: audience
**Internal**, so only kthais.com accounts can sign in, and nothing beyond sign-in (`openid`, `email`,
`profile`). Its users are kthais.com accounts, who should sign in through identity, but Orbit's move to
identity is on hold, so it signs people in itself for now (Linear IT-90). Once it signs in through
identity, its clients and the project go.

kortslutning is set up like Orbit: one client per environment, audience **Internal**, nothing beyond
sign-in. Local development uses the staging client, as Course Community's does (below). It signs people
in itself until it moves to identity (Linear IT-150); then its clients and the project go.

How Course Community's screen is set up, for a rebuild (Google Auth Platform → Branding and Audience):

- **App name** `KTH Course Community`, which is what people see when they sign in.
- **Home page** `https://kthcoursecommunity.kthais.com`, **privacy policy**
  `https://kthais.com/legal/privacy-and-cookies` and **terms of service**
  `https://kthais.com/legal/terms-and-conditions`: the same pages the app's own emails link to. Google
  asks for a home page and a privacy policy before an External screen can be published.
- **Authorized domain** `kthais.com`, which covers the production and staging callbacks. The staging
  client's `localhost` needs none.
- **Publishing status** In production, since 2026-11-24. With only the sign-in scopes, Google doesn't
  review the app.

Local development signs in through the staging client, which also allows `localhost`, so developers
keep staging's ID and secret in their own `.env.local`. Staging holds no real data, and the client
asks only for sign-in, so a secret kept on laptops is a small risk (Linear IT-53). It's also one client
fewer to keep alive: a development client of its own would be the one most likely to sit unused for six
months (below).

- **A secret is shown once**, when it's made. If one is lost, add a new secret to the same client rather
  than making a new client: the client ID and redirect addresses stay.
- **Google deletes a client nobody has signed in through for six months**, after marking it "unused" in
  the console. A deleted client can be restored for 30 days.

Identity also has one client per environment, each with only its own callback. Both sit behind one
consent screen, made by hand the same way:

- **App name `KTH AI Society`.** Google shows it on the sign-in of every KTHAIS app ("to continue to KTH AI
  Society"), since they all sign in through identity. The society's name means something to a member
  whichever app sent them; one app's name, or "identity", wouldn't.
- **Audience Internal:** only kthais.com accounts sign in, as decided on IT-86 for now. Opening it to
  other accounts is a change of audience (Google Auth Platform → Audience), and can bring Google's
  verification.
- **User support email `pavlos.spanoudakis@kthais.com`:** the wizard offers only your own address and
  groups you manage. Change it (Branding) once a shared group exists.
- **Developer contacts:** Pavlos, Sam, Teoman and `ops@kthais.com`, where Google sends notices about the
  project, such as a client about to be deleted.

### The Workspace admin account

`workspace-admin` in `kthais-identity` is in code. Two things about it aren't:

- **Its key.** A key made by OpenTofu would sit in state, so it's made in the console and put in OpenBao.
- **Its right to act as a Workspace admin.** A Workspace super admin grants it in the Google Workspace
  admin console (Security → API controls → Domain-wide delegation), to the account's client ID,
  `106879629454145161083`. Nothing in Google Cloud shows or controls it. The ID isn't secret. It changes
  only if the account is ever made again, and `terraform/gcp` prints the current one as
  `workspace_admin_client_id` on every apply.

### Access to the whole organization

Who is an organization admin, and what every kthais.com account may do, is set on the organization by
hand. Today every kthais.com account can create projects and billing accounts, which is Google's default
and why the organization grew to 42 projects.

### Billing

None of the projects is linked to a billing account, and none needs one: sign-in clients and the APIs we
use are free. When KTHAIS's central billing account exists
([plan.md](plan.md#later-gcp-as-code) has the steps), set `billing_account` in
[`variables.tf`](../terraform/gcp/variables.tf) and, by hand, give CI's apply account the Billing
Account User role on that account.

## The provisioner project

CI can't create the identity it signs in with, so this one project is made by hand and stays out of the
code. That also means CI can't change its own sign-in, by mistake or otherwise. It was made on 2026-10-12
with the steps below, which are kept so it can be rebuilt.

It holds two service accounts: the **plan account**, read-only, for PRs, and the **apply account**, for
`main`.

**The project's ID and the two accounts' names are written in one place:** `GCP_PROVISIONER_PROJECT`,
`GCP_PLAN_ACCOUNT` and `GCP_APPLY_ACCOUNT` at the top of
[`.github/workflows/tofu.yml`](../.github/workflows/tofu.yml). The gcp jobs build the accounts' addresses
from them and pass them to `terraform/gcp`, and the commands below read them from there. None of the three
can be changed once created.

Steps 1 and 2 can be run by any kthais.com account, which then owns the project. Step 3 needs an
organization admin. Run them from the root of this repo, in bash or zsh.

Two things in the commands are there on purpose:

- **`--billing-project`** makes gcloud count a request against the new project. Without it gcloud uses a
  shared project of its own, which is rate-limited and refuses the sign-in commands outright, even for
  the project's owner.
- **Braces around every variable**, as in `${P}`. In zsh, the default shell on macOS,
  `$SUBJECT:environment` is read as `$SUBJECT` with a modifier, and the value is lost.

1. The project, its APIs and the sign-in. CI's requests count against this project, so every API CI
   calls is enabled here. All are free. The `echo` prints what is about to be created: check it before
   going on.

   ```sh
   setting() { sed -n "s/^  ${1}: *//p" .github/workflows/tofu.yml; }
   P=$(setting GCP_PROVISIONER_PROJECT)
   PLAN=$(setting GCP_PLAN_ACCOUNT)
   APPLY=$(setting GCP_APPLY_ACCOUNT)
   echo "project: ${P}  accounts: ${PLAN}, ${APPLY}"

   gcloud projects create "${P}" --name="provisioner" --organization=914442966401
   gcloud services enable --project="${P}" \
     cloudbilling.googleapis.com cloudresourcemanager.googleapis.com iam.googleapis.com \
     iamcredentials.googleapis.com serviceusage.googleapis.com sts.googleapis.com

   gcloud iam workload-identity-pools create github --project="${P}" --billing-project="${P}" \
     --location=global --display-name="GitHub Actions"
   gcloud iam workload-identity-pools providers create-oidc github \
     --project="${P}" --billing-project="${P}" --location=global \
     --workload-identity-pool=github --display-name="GitHub Actions" \
     --issuer-uri=https://token.actions.githubusercontent.com \
     --attribute-mapping=google.subject=assertion.sub \
     --attribute-condition="assertion.repository_owner_id == '57193069' && assertion.repository_id == '1397232852'"
   ```

2. The two service accounts, each usable from one environment of this repo:

   ```sh
   gcloud iam service-accounts create "${PLAN}" --project="${P}" --billing-project="${P}" \
     --display-name="OpenTofu plan (GitHub Actions, read-only)"
   gcloud iam service-accounts create "${APPLY}" --project="${P}" --billing-project="${P}" \
     --display-name="OpenTofu apply (GitHub Actions)"

   N=$(gcloud projects describe "${P}" --billing-project="${P}" --format='value(projectNumber)')
   SUBJECT="principal://iam.googleapis.com/projects/${N}/locations/global/workloadIdentityPools/github/subject/repo:kthaisociety@57193069/infrastructure@1397232852"
   gcloud iam service-accounts add-iam-policy-binding "${PLAN}@${P}.iam.gserviceaccount.com" \
     --project="${P}" --billing-project="${P}" --role=roles/iam.workloadIdentityUser \
     --member="${SUBJECT}:environment:plan"
   gcloud iam service-accounts add-iam-policy-binding "${APPLY}@${P}.iam.gserviceaccount.com" \
     --project="${P}" --billing-project="${P}" --role=roles/iam.workloadIdentityUser \
     --member="${SUBJECT}:environment:production"
   ```

3. Let the apply account create projects in the organization:

   ```sh
   gcloud organizations add-iam-policy-binding 914442966401 --billing-project="${P}" \
     --role=roles/resourcemanager.projectCreator \
     --member="serviceAccount:${APPLY}@${P}.iam.gserviceaccount.com"
   ```

4. Put the project number (`echo "${N}"`) into `GCP_WORKLOAD_IDENTITY_PROVIDER`, the line below those
   three in `.github/workflows/tofu.yml`. Nothing else needs the ID, the names or the number.

## How CI signs in

A job in `.github/workflows/tofu.yml` trades its GitHub OIDC token for a short-lived Google token. There
are no key files.

| Job | GitHub environment | Becomes | May |
|---|---|---|---|
| `gcp-plan` (PRs) | `plan`: a reviewer approves each run | the plan account | read the projects in `terraform/gcp`: Viewer and Security Reviewer, granted in code |
| `gcp-apply` (`main`) | `production`: `main` only | the apply account | create projects in the organization, and everything in the ones it created: Owner |

- Google accepts tokens from this repo only, matched by GitHub's org and repo IDs, not their names.
- Each service account can be used from exactly one environment.
- As owner of every project in `terraform/gcp`, the apply account could read the sign-in clients'
  secrets. `production` already holds secrets of that weight.
- Neither account has any role in the provisioner project itself.

**If CI can't sign in**, the cause is in the provisioner project or on GitHub's side, since nothing in
this repo can change the sign-in. Compare the project with the steps above and repair it by hand.

## Adding a project

Add it to `local.projects`. The next apply creates it, with CI and the listed people as its owners.

On the PR that adds it, `gcp-plan` can't read the new project yet: the plan account's Viewer and Security
Reviewer roles on it are granted by this same code. The plan just shows the project as new, and the roles
exist once that PR is applied.

## Projects being retired

None of the projects that existed before this module is in code. Each stays as it is until nothing uses
it, then it's deleted. These are the ones something still depends on, or that belong to an app in use:

| Project | Holds | Goes when |
|---|---|---|
| `clean-healer-452020-n9` ("website") | Sign-in clients: `production-client` (kthais.com), `kortslutning-production` (`app.ktha.is`), `openbao` (`bao.kthais.com`), and `dev-client` (**use not known**, made 2026-09-27) | kthais.com and OpenBao sign in through the identity service, and kortslutning's hand-made app is deleted, a week after its switchover to the pipeline (IT-150). Until then a rollback needs `kortslutning-production` here; the pipeline's app uses the client of the same name in `kthais-kortslutning` |
| `mattermost-423409` | Sign-in client `Mattermost - KTH AI Society` (`chat.aisociety.se`) | Mattermost is switched to a new client in `kthais-mattermost` |
| `course-community-507412` ("Course Community") | Sign-in client `dev`: KTH Course Community's hand-made app, on `kthcoursecommunity-dev.kthais.com` | Course Community runs on the pipeline with its new clients in `kthais-course-community` (IT-53) |
| `kth-course-community` | Sign-in client `Web client 1`. The deployed app doesn't use it | With `course-community-507412`, once its owner confirms nothing else uses it |
| `kthais-website-492616` ("KTHAIS-website") | `onboarding-service-account` and its key, in OpenBao as `GOOGLE_ADMIN_SERVICE_ACCOUNT_JSON` ([onboarding-service-migration.md](onboarding-service-migration.md)) | the identity service manages Workspace with `workspace-admin` |

`production-client` and Mattermost's client are confirmed by where the live sites send a sign-in, and
Course Community's `dev` by the client ID in its app's settings (2026-11-10). The other two named clients
in "website" are matched by name only.

> ⚠️ **A project that only holds sign-in clients looks dead.** It has no resources, makes no API calls and
> never changes, so every usage signal Google offers says it's unused. `mattermost-423409` is one, and
> deleting it today would lock everyone out of Mattermost. Before deleting any project, open its
> Credentials page in the console and look for clients.

**Members' own projects.** A project that exists only for Google sign-in isn't needed: the app should
sign in through the identity service instead. An app whose users aren't kthais.com accounts, like KTH
Course Community, gets a project in code instead (above), and so do Orbit and kortslutning until they
move to identity. Projects with another purpose, and the ones Google makes on its own for AI Studio API
keys, are decided case by case.
