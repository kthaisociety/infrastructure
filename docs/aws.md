# AWS

_Written 2026-12-02. The organization, its accounts and sign-in were set up by hand on 2026-12-01 and
2026-12-02. Still on the old personal account: the SES sending of the apps that used it before, to be
moved here one app at a time._

KTHAIS uses AWS for email through Amazon SES, nothing else yet. Everything is in one organization with
three accounts, all in eu-north-1 (Stockholm):

| Account | ID | What it holds |
|---|---|---|
| `kthais-management` | `163596510599` | The organization, billing (the KTHAIS card), sign-in (IAM Identity Center) and CI's roles. No apps |
| `kthais-staging` | `343772187025` | Staging's SES, kept in the SES sandbox, and staging's app users |
| `kthais-production` | `769558552376` | Production's SES, with production access, and production's app users |

## Signing in

People sign in at <https://kthais.awsapps.com/start> with their kthais.com Google account. Google
Workspace is IAM Identity Center's identity source: a SAML app in the Google Admin console (the "Amazon
Web Services" preset), with automatic provisioning (SCIM), scoped to the ops group. So whoever is in ops
exists in AWS, and leaving ops suspends them there.

Google syncs users, not groups, and with SCIM on the console can't edit group membership. So access is
given per user: AdministratorAccess (4-hour sessions) on all three accounts.

From the CLI:

```sh
aws sso login --sso-session kthais
aws sts get-caller-identity --profile kthais-production
```

with this in `~/.aws/config`:

```ini
[sso-session kthais]
sso_start_url = https://kthais.awsapps.com/start
sso_region = eu-north-1
sso_registration_scopes = sso:account:access

[profile kthais-production]
sso_session = kthais
sso_account_id = 769558552376
sso_role_name = AdministratorAccess
region = eu-north-1
```

and the same for `kthais-management` and `kthais-staging`.

**The SCIM token expires on 2027-12-01.** After that, Google silently stops adding and removing people.
Make a new one in IAM Identity Center (Settings → Identity source → Automatic provisioning) and paste it
into the Google app's auto-provisioning settings before then.

## Root users

Only the management account has a root login: `ops@kthais.com`, its password and a passkey in
1Password. Members have none (IAM → Root access management, both options on): root-only tasks in them,
such as unlocking an S3 bucket whose policy locks everyone out, are done from management. Their root
emails, `ops+aws-staging@kthais.com` and `ops+aws-production@kthais.com`, reach the ops group, so
membership of ops is part of root access.

## What's in code

`terraform/aws/`:

- `organization.tf`: the organization's settings and the two member accounts (imported).
- `ses.tf`: kthais.com as an SES identity in both accounts, with DKIM and the MAIL FROM domain
  `ses.kthais.com`; staging's verified recipients.
- `apps.tf`: an IAM user per app per environment (below).
- `budget.tf`: a $10 monthly budget, alerting ops@ at 50% and 100% of actual spend and 100% of
  forecast. It only alerts; hard limits are IT-40.

## Made by hand

- The management account, the organization, and creating the two members.
- IAM Identity Center and its Google connection, users' access, root access management.
- Billing: the card.
- CI's sign-in, below.
- SES production access (granted 2026-12-01).
- Apps' access keys.

## How CI signs in

GitHub Actions signs in with its OIDC token; there are no AWS keys in GitHub. Made by hand with the CLI on
2026-12-02, and not in code since OpenTofu signs in through them:

| Account | Role | Permissions | Who can assume it |
|---|---|---|---|
| management | `tofu-plan` | ReadOnlyAccess, plus `sts:AssumeRole` on the members' `tofu-plan` (inline policy `assume-member-tofu-plan`) | GitHub Actions in kthaisociety/infrastructure, environment `plan` |
| management | `tofu-apply` | AdministratorAccess | The same, environment `production` |
| staging, production | `tofu-plan` | ReadOnlyAccess | Management's `tofu-plan` |

The roles match GitHub's token on its immutable subject, with the org's and repo's IDs, as OpenBao's CI
login does: `repo:kthaisociety@57193069/infrastructure@1397232852:environment:<plan|production>`. A
renamed repo keeps working; a deleted and recreated one doesn't.

Plus the identity provider `token.actions.githubusercontent.com` (audience `sts.amazonaws.com`) in
management. `tofu-apply` reaches the member accounts through `OrganizationAccountAccessRole`, which AWS
Organizations made in each.

`tofu-apply` is admin because OpenTofu manages IAM users and the organization, which PowerUserAccess
excludes, and anything that can write IAM policies can give itself any permission anyway. It's guarded by
who can assume it: only a job in the `production` environment, which only runs on `main`.

The aws jobs in `tofu.yml` pass the state credential to the backend with `-backend-config`, not as
`AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY` like the other roots: the AWS provider reads those names too.

## Email (SES)

Both accounts send as kthais.com. Each signs with its own DKIM keys, so each has three CNAMEs in
kthaisociety/dnscontrol (`domains/kthais.com.js`); `tofu output dkim_records` lists them. Bounces go to
`ses.kthais.com`, whose MX and SPF records serve every account.

- **Production** has production access: it can mail anyone, up to 50,000 a day.
- **Staging** stays in the SES sandbox on purpose. SES only delivers to verified addresses there, so a
  staging app can't mail a real user. Those addresses are `staging_recipients` in `ses.tf`; adding one
  sends it a link from AWS, which has to be clicked once.

Bounces and complaints: SES's account-level suppression list stops repeat sends to addresses that
bounced or complained.

## Adding an app

1. Add a line to `apps.tf`: `my-app = { sender = "my-app@kthais.com" }`. After the apply, the app has an
   IAM user `my-app` in staging and in production that may send email as that address and nothing else.
   The sender needs no mailbox; set a Reply-To that someone reads.
2. For each environment, sign in to the account, open IAM → Users → `my-app` → Security credentials →
   Create access key (use case: "Application running outside AWS"), and put it in OpenBao at
   `secret/my-app/<env>` as `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY`.
3. In kthaisociety/deployments, list those two under the project's `secrets`, and set `AWS_REGION:
   eu-north-1` and the app's sender settings under `env`.

To rotate a key: create a second one, update OpenBao, redeploy, then deactivate and delete the old one.
If an app later needs more of AWS, give its user more permissions in `modules/aws-app-user`; its key
stays the same.
