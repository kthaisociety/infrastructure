# Stands in for infrastructure's terraform/glesys locally: only the outputs other roots read
# (terraform/openbao's snapshots.tf reads openbao_snapshots and storage.tf storage, terraform/dokploy's
# core.tf database_backups). Object storage is local-s3, the stand-in kthais-local runs on the server,
# so nothing local ever reaches GleSYS.
# The same state encryption as the infrastructure roots, with their passphrase, as they decrypt it with
# their own.

terraform {
  required_version = ">= 1.11"

  backend "local" {
    path = "/workspace/local/.state/tofu/glesys.tfstate"
  }

  encryption {
    key_provider "pbkdf2" "state" {
      passphrase = var.state_passphrase
    }
    method "aes_gcm" "state" {
      keys = key_provider.pbkdf2.state
    }
    state {
      method   = method.aes_gcm.state
      enforced = true
    }
    plan {
      method   = method.aes_gcm.state
      enforced = true
    }
  }
}

variable "state_passphrase" {
  type      = string
  sensitive = true
}

# The key of local-s3, where OpenBao's snapshots go locally (terraform/dokploy's snapshots.tf), to the
# bucket made below.
output "openbao_snapshots" {
  value = {
    access_key = local.s3_access_key
    secret_key = local.s3_secret_key
  }
  sensitive = true
}

# The key of local-s3, where Dokploy's database backups go locally.
output "database_backups" {
  value = {
    access_key = local.s3_access_key
    secret_key = local.s3_secret_key
  }
  sensitive = true
}

# Apps' storage (terraform/glesys/storage.tf): the same projects, keys and bucket names, but every bucket
# in local-s3, with its one key. So locally a key reaches every project's bucket, unlike on GleSYS. Not
# made with the MinIO provider as storage.tf's are: right after creating a bucket it deletes the bucket's
# tags and policy, and rclone's S3 server takes both for "delete the bucket" (tested 2026-10-29). A plain
# signed CreateBucket instead.
locals {
  # The copy of this repo the local pipeline applies (jobs/infrastructure.sh puts it next to this one).
  projects = yamldecode(file("${path.module}/../infrastructure/terraform/openbao/projects.yaml"))

  # terraform/glesys/storage.tf's local.storage, the same keys and bucket names: keep it in step.
  storage = merge([
    for p, cfg in local.projects : {
      for env in try(cfg.environments, ["staging", "production"]) : "${p}/${env}" => {
        buckets = try(cfg.storage.buckets, null) == null ? tomap({ S3_BUCKET = "kthais-${p}-${env}" }) : {
          for b in cfg.storage.buckets : "S3_BUCKET_${upper(replace(b, "-", "_"))}" => "kthais-${p}-${env}-${b}"
        }
      }
    } if try(cfg.storage, null) != null
  ]...)
  storage_buckets = merge([for k, s in local.storage : { for b in values(s.buckets) : b => k }]...)

  # Not apps' storage, made here the same way: terraform/dokploy's snapshots.tf's bucket. On GleSYS it's
  # made by hand, with Object Lock, which local-s3 doesn't have.
  buckets = merge(local.storage_buckets, { "kthais-openbao-snapshots" = "openbao-snapshots" })

  s3_access_key = trimspace(file("/workspace/local/.state/s3-access-key"))
  s3_secret_key = trimspace(file("/workspace/local/.state/s3-secret-key"))
}

resource "terraform_data" "bucket" {
  for_each = local.buckets
  input    = each.key

  # 200: created; 409: it's there already.
  provisioner "local-exec" {
    command = <<-EOT
      code=$(curl -sS -o /dev/null -w '%%{http_code}' --aws-sigv4 aws:amz:us-east-1:s3 \
        --user "$S3_KEY:$S3_SECRET" -X PUT "http://local-s3:9000/${self.input}")
      [ "$code" = 200 ] || [ "$code" = 409 ] || { echo "CreateBucket ${self.input}: HTTP $code" >&2; exit 1; }
    EOT
    environment = {
      S3_KEY    = local.s3_access_key
      S3_SECRET = local.s3_secret_key
    }
  }
}

output "storage" {
  value = {
    for k, s in local.storage : k => {
      access_key = local.s3_access_key
      secret_key = local.s3_secret_key
      endpoint   = "http://local-s3:9000"
      region     = "us-east-1"
      buckets    = { for name, b in s.buckets : name => terraform_data.bucket[b].output }
    }
  }
  sensitive = true
}
