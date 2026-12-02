# The organization and its two member accounts. The management account, and in it the GitHub sign-in and
# the tofu-plan/tofu-apply roles, are made by hand: OpenTofu signs in through them (docs/aws.md).
# Everything here was made by hand first and imported.
#
# prevent_destroy throughout: deleting the organization or closing an account isn't something a PR
# should be able to do.

import {
  to = aws_organizations_organization.this
  id = "o-u9x87jereh"
}

resource "aws_organizations_organization" "this" {
  feature_set = "ALL"
  # IAM: centralized root access, so member accounts have no root login. SSO: IAM Identity Center.
  aws_service_access_principals = ["iam.amazonaws.com", "sso.amazonaws.com"]
  enabled_policy_types          = ["SERVICE_CONTROL_POLICY"]

  lifecycle {
    prevent_destroy = true
  }
}

locals {
  # Root emails are plus-addresses of the ops group: every account needs its own, and the group gets
  # them all. Members have no root login (centralized root access); the address only matters if one is
  # ever turned back on.
  member_accounts = {
    staging    = "ops+aws-staging@kthais.com"
    production = "ops+aws-production@kthais.com"
  }
}

import {
  for_each = local.member_accounts
  to       = aws_organizations_account.member[each.key]
  id       = local.accounts[each.key]
}

resource "aws_organizations_account" "member" {
  for_each = local.member_accounts

  name              = "kthais-${each.key}"
  email             = each.value
  close_on_deletion = false
  tags              = { environment = each.key }

  lifecycle {
    prevent_destroy = true
    # Only used when an account is created; AWS doesn't return them, so an import can't read them.
    ignore_changes = [role_name, iam_user_access_to_billing]
  }
}
