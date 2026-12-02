# The DKIM CNAMEs to add to kthaisociety/dnscontrol (domains/kthais.com.js), per account.
output "dkim_records" {
  value = {
    staging = [
      for t in aws_sesv2_email_identity.staging.dkim_signing_attributes[0].tokens :
      { name = "${t}._domainkey", target = "${t}.dkim.amazonses.com." }
    ]
    production = [
      for t in aws_sesv2_email_identity.production.dkim_signing_attributes[0].tokens :
      { name = "${t}._domainkey", target = "${t}.dkim.amazonses.com." }
    ]
  }
}

output "app_users" {
  value = {
    for app in keys(local.apps) : app => {
      staging    = module.app_staging[app].user_arn
      production = module.app_production[app].user_arn
    }
  }
}
