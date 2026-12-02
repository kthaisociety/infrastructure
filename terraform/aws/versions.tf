terraform {
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Same bucket, credential and encryption as terraform/glesys (see its versions.tf). The credential
  # comes in through -backend-config, not the AWS_* variables the other roots use: the AWS provider
  # reads those too, and would sign in to AWS with the GleSYS key (docs/aws.md, "How CI signs in").
  backend "s3" {
    bucket    = "kthais-tfstate"
    key       = "aws/terraform.tfstate"
    endpoints = { s3 = "https://objects.dc-sto1.glesys.net" }
    region    = "us-east-1" # placeholder; GleSYS ignores it, but request signing needs one

    use_path_style              = true
    skip_credentials_validation = true
    skip_region_validation      = true
    skip_requesting_account_id  = true
    skip_metadata_api_check     = true
    skip_s3_checksum            = true

    use_lockfile = false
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

locals {
  region = "eu-north-1"

  # The organization's three accounts (organization.tf). IDs aren't secret.
  accounts = {
    management = "163596510599"
    staging    = "343772187025"
    production = "769558552376"
  }

  # The role CI uses in each member account. Plans: tofu-plan, read-only, made by hand. Applies: the
  # admin role AWS Organizations puts in every account it creates.
  member_role = var.ci == "apply" ? "OrganizationAccountAccessRole" : "tofu-plan"
}

# CI signs in with its GitHub Actions OIDC token as tofu-plan or tofu-apply in the management account,
# both made by hand (docs/aws.md). There are no keys.
provider "aws" {
  region = local.region

  assume_role_with_web_identity {
    role_arn           = "arn:aws:iam::${local.accounts.management}:role/tofu-${var.ci}"
    web_identity_token = var.aws_jwt
    session_name       = "github-actions"
  }
}

provider "aws" {
  alias  = "staging"
  region = local.region

  assume_role_with_web_identity {
    role_arn           = "arn:aws:iam::${local.accounts.management}:role/tofu-${var.ci}"
    web_identity_token = var.aws_jwt
    session_name       = "github-actions"
  }
  assume_role {
    role_arn     = "arn:aws:iam::${local.accounts.staging}:role/${local.member_role}"
    session_name = "github-actions"
  }
}

provider "aws" {
  alias  = "production"
  region = local.region

  assume_role_with_web_identity {
    role_arn           = "arn:aws:iam::${local.accounts.management}:role/tofu-${var.ci}"
    web_identity_token = var.aws_jwt
    session_name       = "github-actions"
  }
  assume_role {
    role_arn     = "arn:aws:iam::${local.accounts.production}:role/${local.member_role}"
    session_name = "github-actions"
  }
}
