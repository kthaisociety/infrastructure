# Local only (kthais-local): this root, pointed at the local server instead of production. Copied into a
# fresh copy of the repo for every run, never into the repo itself. OpenTofu merges it over the root.

terraform {
  backend "local" {
    path = "/workspace/local/.state/tofu/infrastructure-dokploy.tfstate"
  }
}

provider "dokploy" {
  endpoint = "http://dokploy:3000"
}

# bao.kthais.com's stand-in. Browsers resolve *.localhost to this machine: https://bao.localhost:8443
# (Traefik's default certificate, as Let's Encrypt can't issue one here).
locals {
  openbao_host = "bao.localhost"
}

# The database-backups destination, at the object storage stand-in (local-s3, run by kthais-local), with
# the key from mock/glesys.
locals {
  database_backups_endpoint = "http://local-s3:9000"
}

# terraform/glesys's state: the stand-in in local/mock/glesys.
data "terraform_remote_state" "glesys" {
  backend = "local"
  config = {
    path = "/workspace/local/.state/tofu/glesys.tfstate"
  }
}

# terraform/openbao's state, for the infrastructure project's provider token (snapshots.tf).
data "terraform_remote_state" "openbao" {
  backend = "local"
  config = {
    path = "/workspace/local/.state/tofu/infrastructure-openbao.tfstate"
  }
  defaults = {
    dokploy_providers = {}
  }
}

# OpenBao's snapshots go to local-s3, to the bucket mock/glesys makes there.
locals {
  openbao_snapshots_endpoint = "http://local-s3:9000"
}
