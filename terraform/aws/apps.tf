# Every app that uses AWS has its own IAM user in staging and in production: its AWS identity. Today
# that's sending email through SES. If an app later needs more of AWS, its user gets more permissions;
# it keeps its key.
#
# OpenTofu makes the user and its permissions, not its access key: someone creates that in the console
# and puts it in OpenBao at secret/<app>/<env>, next to the app's other secrets (docs/aws.md, "Adding an
# app"). So the key is never in this state.
#
# Adding an app is one line below. sender: the address it sends as, and the only one it may send as.

locals {
  apps = {
    lucid                = { sender = "lucid@kthais.com" }
    kth-course-community = { sender = "coursecommunity@kthais.com" }
  }
}

module "app_staging" {
  source    = "../modules/aws-app-user"
  for_each  = local.apps
  providers = { aws = aws.staging }

  name   = each.key
  sender = each.value.sender
}

module "app_production" {
  source    = "../modules/aws-app-user"
  for_each  = local.apps
  providers = { aws = aws.production }

  name   = each.key
  sender = each.value.sender
}
