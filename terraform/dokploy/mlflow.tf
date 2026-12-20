# MLflow, experiment tracking for the research team (IT-36). Runbook: docs/mlflow.md.
# Not a kthaisociety/deployments project: we don't build or release MLflow, so it runs here as a compose,
# like OpenBao, and changes by PR. Production only.
#
#   postgres  two databases: `mlflow` (runs) and `mlflow_auth` (users and permissions). On the compose's
#             own network only, so it needs no password (trust auth): only the mlflow container can reach
#             it. Never put it on dokploy-network. Both backed up daily.
#   mlflow    the server, at https://mlflow.kthais.com. Artifacts go to its own GleSYS bucket through
#             the server (artifact proxying), so clients never hold the bucket's keys.
#
# Sign-in is MLflow's own basic-auth app: a user per person, username = their kthais.com email, created by
# an admin (docs/mlflow.md). Every request needs a username and password, except /health and /static.
# Everyone can read every experiment (default_permission = READ); only its creator, or someone they grant
# EDIT or MANAGE, can change it. Traefik limits requests per IP, generously: training scripts send many.
#
# The bucket's credentials and the sign-in secrets are ${{vault…}} references in the compose's env,
# resolved by Dokploy at deploy time from secret/mlflow/production/storage (terraform/openbao, storage.tf)
# and secret/mlflow/production/database/mlflow-auth (terraform/openbao, mlflow.tf). They never enter this
# state.

locals {
  mlflow_host = "mlflow.kthais.com"

  # Bump by PR, after a manual backup: a new MLflow can migrate the database (docs/mlflow.md).
  # -full has the Postgres and S3 drivers (psycopg2, boto3) that the plain image lacks.
  mlflow_image          = "ghcr.io/mlflow/mlflow:v3.18.0-full@sha256:a8459ca08b1e8a0dc287b4e226d4f2338f56052d7e2d333a4aa5891be0670919"
  mlflow_postgres_image = "postgres:17-alpine"

  # Postgres's name on the compose's own network. Not the service name, `postgres`: the mlflow container is
  # also on dokploy-network, and Docker's DNS answers from either, so anything called `postgres` there could
  # take its place.
  mlflow_postgres_host = "mlflow-postgres"

  # Named as in terraform/openbao (modules/project-secrets): <project>-<environment>.
  mlflow_provider_name = "mlflow-production"
  # Empty in a PR's plan until the apply has added mlflow to terraform/openbao, which runs before this
  # root on merge (tofu.yml). So one PR is enough.
  mlflow_provider_token = try(data.terraform_remote_state.openbao.outputs.dokploy_providers[local.mlflow_provider_name].token, "")

  mlflow_env = join("\n", concat(
    [
      for k in ["S3_ACCESS_KEY_ID", "S3_SECRET_ACCESS_KEY", "S3_ENDPOINT", "S3_REGION", "S3_BUCKET"] :
      "${k}=$${{vault.${local.mlflow_provider_name}.mlflow/production/storage:${k}}}"
    ],
    [
      for k in ["ADMIN_PASSWORD", "FLASK_SECRET_KEY"] :
      "${k}=$${{vault.${local.mlflow_provider_name}.mlflow/production/database/mlflow-auth:${k}}}"
    ],
  ))

  # MLflow's basic-auth app. The admin's password comes from the env (MLFLOW_AUTH_ADMIN_PASSWORD), which
  # wins over this file; MLflow uses it only to create `admin` in an empty user store.
  # auth_cache_ttl_seconds: each worker remembers a correct password for 60 s instead of hashing it again
  # on every request (scrypt, slow by design). A deleted user or changed password can still work on other
  # workers for up to that long.
  mlflow_auth_ini = <<-EOT
    [mlflow]
    default_permission = READ
    database_uri = postgresql://mlflow@${local.mlflow_postgres_host}:5432/mlflow_auth
    admin_username = admin
    authorization_function = mlflow.server.auth:authenticate_request_basic_auth
    auth_cache_ttl_seconds = 60
  EOT

  # Postgres's image creates only POSTGRES_DB, and only in an empty volume. This creates mlflow_auth
  # when it's missing, so it also works on a database that already exists.
  mlflow_create_auth_db = <<-EOT
    import psycopg2

    conn = psycopg2.connect("postgresql://mlflow@${local.mlflow_postgres_host}:5432/mlflow")
    conn.autocommit = True
    with conn.cursor() as cur:
        cur.execute("SELECT 1 FROM pg_database WHERE datname = 'mlflow_auth'")
        if cur.fetchone() is None:
            cur.execute("CREATE DATABASE mlflow_auth")
    conn.close()
  EOT

  # Same router pattern as OpenBao's (openbao.tf): http redirects to https.
  mlflow_labels = [
    "traefik.enable=true",
    "traefik.docker.network=dokploy-network",
    "traefik.http.services.mlflow.loadbalancer.server.port=5000",

    "traefik.http.routers.mlflow-web.rule=Host(`${local.mlflow_host}`)",
    "traefik.http.routers.mlflow-web.entrypoints=web",
    "traefik.http.routers.mlflow-web.middlewares=redirect-to-https@file",
    "traefik.http.routers.mlflow-web.service=mlflow",

    "traefik.http.routers.mlflow.rule=Host(`${local.mlflow_host}`)",
    "traefik.http.routers.mlflow.entrypoints=websecure",
    "traefik.http.routers.mlflow.tls.certresolver=letsencrypt",
    "traefik.http.routers.mlflow.middlewares=mlflow-ratelimit",
    "traefik.http.routers.mlflow.service=mlflow",
    # Per client IP: 100 requests a second on average, bursts of 500. Generous, since a training script
    # logs a metric per request and the UI loads dozens at once. It slows password guessing; it doesn't
    # stop it, so passwords must be long and random (docs/mlflow.md).
    "traefik.http.middlewares.mlflow-ratelimit.ratelimit.average=100",
    "traefik.http.middlewares.mlflow-ratelimit.ratelimit.burst=500",
  ]
}

# terraform/openbao's state, for the mlflow-production provider token.
data "terraform_remote_state" "openbao" {
  backend = "s3"
  config = {
    bucket    = "kthais-tfstate"
    key       = "openbao/terraform.tfstate"
    endpoints = { s3 = "https://objects.dc-sto1.glesys.net" }
    region    = "us-east-1"

    use_path_style              = true
    skip_credentials_validation = true
    skip_region_validation      = true
    skip_requesting_account_id  = true
    skip_metadata_api_check     = true
    skip_s3_checksum            = true
  }
}

# Its own Dokploy project, so its vault provider can't be used for secret/infrastructure/*.
resource "dokploy_project" "mlflow" {
  name        = "mlflow"
  description = "MLflow for the research team, managed by github.com/kthaisociety/infrastructure (terraform/dokploy/mlflow.tf)"
}

# Lets the compose resolve ${{vault.mlflow-production.…}}. The token's policy,
# dokploy-project-mlflow-production (modules/project-secrets), reads secret/mlflow/production, its
# database/* and storage secrets, and the shared store secret/shared/production.
resource "dokploy_vault_provider" "mlflow" {
  name = local.mlflow_provider_name

  hashicorp = {
    url              = "http://openbao:8200"
    mount            = "secret"
    token_wo         = local.mlflow_provider_token
    token_wo_version = parseint(substr(sha256(local.mlflow_provider_token), 0, 8), 16)
  }
  assignments = [{
    project_id      = dokploy_project.mlflow.id
    environment_ids = [dokploy_project.mlflow.production_environment_id]
  }]
  verify_connection = true
}

resource "dokploy_compose" "mlflow" {
  name            = "mlflow"
  description     = "MLflow, at https://${local.mlflow_host}"
  environment_id  = dokploy_project.mlflow.production_environment_id
  compose_type    = "docker-compose"
  app_name_prefix = "mlflow"
  env             = local.mlflow_env

  # Compose interpolates `$`: ${VAR} is read from the env above, and $$ is a literal $ for the shell.
  raw = {
    compose_file = yamlencode({
      services = {
        postgres = {
          image   = local.mlflow_postgres_image
          restart = "unless-stopped"
          environment = {
            POSTGRES_USER             = "mlflow"
            POSTGRES_DB               = "mlflow"
            POSTGRES_HOST_AUTH_METHOD = "trust"
          }
          volumes  = ["mlflow-postgres-data:/var/lib/postgresql/data"]
          networks = { mlflow = { aliases = [local.mlflow_postgres_host] } }
          healthcheck = {
            test     = ["CMD", "pg_isready", "-U", "mlflow", "-d", "mlflow"]
            interval = "10s"
            timeout  = "5s"
            retries  = 5
          }
        }

        mlflow = {
          image   = local.mlflow_image
          restart = "unless-stopped"
          # The host is shared with every other app. Past this, the kernel kills a process in this container
          # instead of one anywhere on the host. Measured use: docs/mlflow.md, "Memory".
          mem_limit = "1536m"
          # Creates mlflow_auth if missing. `db upgrade` creates the tables in an empty database and
          # migrates an older one. Then the server starts with sign-in, which creates or migrates
          # mlflow_auth's tables, and `admin` if there are no users.
          command = ["sh", "-c", join(" && ", [
            "python /etc/mlflow/create_auth_db.py",
            "mlflow db upgrade \"$$MLFLOW_BACKEND_STORE_URI\"",
            "exec mlflow server --app-name basic-auth",
          ])]
          configs = [
            { source = "auth_ini", target = "/etc/mlflow/basic_auth.ini" },
            { source = "create_auth_db", target = "/etc/mlflow/create_auth_db.py" },
          ]
          environment = {
            MLFLOW_HOST                         = "0.0.0.0"
            MLFLOW_PORT                         = "5000"
            MLFLOW_BACKEND_STORE_URI            = "postgresql://mlflow@${local.mlflow_postgres_host}:5432/mlflow"
            MLFLOW_ARTIFACTS_DESTINATION        = "s3://$${S3_BUCKET}"
            MLFLOW_S3_ENDPOINT_URL              = "$${S3_ENDPOINT}"
            MLFLOW_BOTO_CLIENT_ADDRESSING_STYLE = "path"
            AWS_ACCESS_KEY_ID                   = "$${S3_ACCESS_KEY_ID}"
            AWS_SECRET_ACCESS_KEY               = "$${S3_SECRET_ACCESS_KEY}"
            AWS_DEFAULT_REGION                  = "$${S3_REGION}"
            MLFLOW_AUTH_CONFIG_PATH             = "/etc/mlflow/basic_auth.ini"
            MLFLOW_AUTH_ADMIN_PASSWORD          = "$${ADMIN_PASSWORD}"
            MLFLOW_FLASK_SERVER_SECRET_KEY      = "$${FLASK_SECRET_KEY}"
            # Without these, MLflow answers 403 to any Host but localhost, and to the UI's own POSTs.
            # localhost:5000 is for checks from inside the container.
            MLFLOW_SERVER_ALLOWED_HOSTS        = "${local.mlflow_host},localhost:5000"
            MLFLOW_SERVER_CORS_ALLOWED_ORIGINS = "https://${local.mlflow_host}"
            # Memory: every process holds about 200 MB, idle or not. By default MLflow runs 4 web workers and
            # 9 processes for server-side GenAI jobs (automatic scoring, prompt optimization, issue
            # detection), which no research project needs so far. Tracking doesn't use them. docs/mlflow.md.
            MLFLOW_WORKERS                     = "2"
            MLFLOW_SERVER_ENABLE_JOB_EXECUTION = "false"
          }
          depends_on = { postgres = { condition = "service_healthy" } }
          networks   = ["mlflow", "dokploy-network"]
          labels     = local.mlflow_labels
        }
      }

      networks = {
        mlflow            = {}
        "dokploy-network" = { external = true }
      }
      volumes = { "mlflow-postgres-data" = {} }
      configs = {
        auth_ini       = { content = local.mlflow_auth_ini }
        create_auth_db = { content = local.mlflow_create_auth_db }
      }
    })
  }

  depends_on = [dokploy_vault_provider.mlflow]

  # Dokploy deletes a compose's volumes with it, so replacing this loses the database (tested locally,
  # 2026-11-09). No prevent_destroy yet: if the first deploy fails, OpenTofu has to replace this, and
  # prevent_destroy would fail every plan of this root, OpenBao's included. Add it once MLflow runs,
  # before anyone logs to it.
}

# Like deployments' production databases: a pg_dump to the destination in core.tf, daily at 00:00 UTC,
# the last 30 kept. Each database has its own folder in kthais-database-backups/<app_name>_postgres/:
# Dokploy names dumps by time only and keeps the latest 30 entries of a folder, so two databases in one
# folder would overwrite and expire each other's dumps, and a folder inside another counts as a dump.
resource "dokploy_backup" "mlflow_postgres" {
  service_id            = dokploy_compose.mlflow.id
  service_type          = "compose"
  service_name          = "postgres"
  compose_database_type = "postgres"
  compose_database_user = "mlflow"
  database              = "mlflow"
  destination_id        = dokploy_destination.database_backups.id
  prefix                = "mlflow/"
  cron_expression       = "0 0 * * *"
  keep_latest_count     = 30
}

resource "dokploy_backup" "mlflow_auth_postgres" {
  service_id            = dokploy_compose.mlflow.id
  service_type          = "compose"
  service_name          = "postgres"
  compose_database_type = "postgres"
  compose_database_user = "mlflow"
  database              = "mlflow_auth"
  destination_id        = dokploy_destination.database_backups.id
  prefix                = "mlflow_auth/"
  cron_expression       = "0 0 * * *"
  keep_latest_count     = 30
}
