# OpenBao's snapshots (docs/openbao-snapshots.md): every 6 hours a Raft snapshot, uploaded to the
# kthais-openbao-snapshots bucket on GleSYS and kept 30 days. Without them, OpenBao's data exists only on
# this host.
#
# Its own compose, not a service in OpenBao's: its env is references to secret/infrastructure/production
# (terraform/openbao/snapshots.tf: a token that can only take snapshots, and the bucket's credential), and
# those resolve only once OpenBao is initialized and terraform/openbao has applied. Kept apart, OpenBao
# itself deploys with nothing to resolve, which bootstrap and disaster recovery need.

# terraform/openbao's state: the infrastructure project's provider token. Same bucket and passphrase.
data "terraform_remote_state" "openbao" {
  count   = var.openbao_initialized && var.openbao_configured ? 1 : 0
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
  # Before terraform/openbao makes the infrastructure project's token.
  defaults = {
    dokploy_providers = {}
  }
}

locals {
  infrastructure_provider = try(data.terraform_remote_state.openbao[0].outputs.dokploy_providers["infrastructure-production"], null)

  # Only once OpenBao is initialized and terraform/openbao has made the provider's token: before that
  # (bootstrap, disaster recovery) there's nothing for the provider or the references to reach.
  openbao_snapshots = var.openbao_initialized && nonsensitive(local.infrastructure_provider != null)

  openbao_snapshots_endpoint = "https://objects.dc-sto1.glesys.net"
  # Made by hand, with Object Lock (docs/openbao-snapshots.md): buckets aren't in the GleSYS API.
  openbao_snapshots_bucket = "kthais-openbao-snapshots"

  rclone_image = "rclone/rclone:1.76.1"
}

# Lets the infrastructure project resolve ${{vault.infrastructure-production.…}} references, with a token
# that reads only secret/infrastructure/production. The same shape as deployments' providers.
resource "dokploy_vault_provider" "infrastructure" {
  count = local.openbao_snapshots ? 1 : 0
  name  = local.infrastructure_provider.name

  hashicorp = {
    url      = "http://openbao:8200"
    mount    = "secret"
    token_wo = local.infrastructure_provider.token
    # A re-minted token reaches Dokploy without anyone bumping a number.
    token_wo_version = parseint(substr(sha256(local.infrastructure_provider.token), 0, 8), 16)
  }
  assignments = [{
    project_id      = dokploy_project.infrastructure.id
    environment_ids = [dokploy_project.infrastructure.production_environment_id]
  }]
  # Fails the apply if Dokploy's server can't reach OpenBao with the token, or the token is wrong.
  verify_connection = true
}

resource "dokploy_compose" "openbao_snapshots" {
  count           = local.openbao_snapshots ? 1 : 0
  name            = "openbao-snapshots"
  description     = "OpenBao's Raft snapshots, every 6 hours, to GleSYS (docs/openbao-snapshots.md)"
  environment_id  = dokploy_project.infrastructure.production_environment_id
  compose_type    = "docker-compose"
  app_name_prefix = "openbao-snapshots"

  # References only; Dokploy resolves them at deploy time into the compose's .env, which Compose
  # interpolates below as ${SNAPSHOT_TOKEN} etc.
  env = join("\n", [
    for k in ["SNAPSHOT_TOKEN", "S3_ACCESS_KEY", "S3_SECRET_KEY"] :
    "${k}=$${{vault.${local.infrastructure_provider.name}.${local.infrastructure_provider.path}:${k}}}"
  ])

  # Compose interpolates `$`: `$${X}` here is `${X}` in the file, from .env; `$$X` is `$$X` in the file,
  # which Compose turns into the shell's own `$X`.
  raw = {
    compose_file = yamlencode({
      services = {
        # Takes a snapshot at start and every 6 hours after. Restarting the service takes one now.
        # Written as .part and renamed when complete, so a failed snapshot is never uploaded.
        snapshot = {
          image = local.openbao_image
          # The image's user (openbao, uid 100) can't write to a new volume, which is root's. Only the CLI
          # runs here, with a token that can do nothing but take snapshots.
          user       = "0:0"
          entrypoint = ["/bin/sh", "-c"]
          command = [<<-EOT
            set -u
            while true; do
              f=/snapshots/openbao-$$(date -u +%Y%m%dT%H%M%SZ).snap
              if bao operator raft snapshot save "$$f.part"; then
                mv "$$f.part" "$$f" && echo "snapshot: $$f"
              else
                rm -f "$$f.part"
                echo "snapshot FAILED" >&2
              fi
              sleep 21600
            done
          EOT
          ]
          restart = "unless-stopped"
          environment = {
            BAO_ADDR  = "http://openbao:8200"
            BAO_TOKEN = "$${SNAPSHOT_TOKEN}"
          }
          volumes  = ["snapshots:/snapshots"]
          networks = ["dokploy-network"]
          labels   = ["traefik.enable=false"]
        }
        # Moves complete snapshots to the bucket every 5 minutes, and deletes those older than 30 days.
        # Object Lock keeps each one 14 days regardless; the bucket's lifecycle rule removes what's
        # deleted once its lock has run out.
        upload = {
          image      = local.rclone_image
          entrypoint = ["/bin/sh", "-c"]
          command = [<<-EOT
            set -u
            while true; do
              rclone move /snapshots "glesys:$$BUCKET" --include '*.snap' || echo "upload FAILED" >&2
              rclone delete --min-age 30d "glesys:$$BUCKET" --include '*.snap' || echo "cleanup FAILED" >&2
              sleep 300
            done
          EOT
          ]
          restart = "unless-stopped"
          environment = {
            BUCKET                             = local.openbao_snapshots_bucket
            RCLONE_CONFIG_GLESYS_TYPE          = "s3"
            RCLONE_CONFIG_GLESYS_PROVIDER      = "Other"
            RCLONE_CONFIG_GLESYS_ENDPOINT      = local.openbao_snapshots_endpoint
            RCLONE_CONFIG_GLESYS_REGION        = "us-east-1" # placeholder; GleSYS ignores it
            RCLONE_CONFIG_GLESYS_ACCESS_KEY_ID = "$${S3_ACCESS_KEY}"
            # Compose's .env holds it; never on a command line.
            RCLONE_CONFIG_GLESYS_SECRET_ACCESS_KEY = "$${S3_SECRET_KEY}"
            # The bucket is made by hand, with Object Lock; never create one.
            RCLONE_CONFIG_GLESYS_NO_CHECK_BUCKET = "true"
          }
          volumes  = ["snapshots:/snapshots"]
          networks = ["dokploy-network"]
          labels   = ["traefik.enable=false"]
        }
      }
      networks = { dokploy-network = { external = true } }
      volumes  = { snapshots = {} }
    })
  }

  depends_on = [dokploy_vault_provider.infrastructure]
}
