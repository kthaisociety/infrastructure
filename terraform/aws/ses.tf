# Email through Amazon SES, as kthais.com, in eu-north-1.
#
# Production has production access (granted 2026-12-01), so it can mail anyone. Staging stays in the SES
# sandbox on purpose: there SES only delivers to verified addresses, so a staging app can never mail a
# real user, whatever data it holds. Those addresses are staging_recipients below; each gets a
# verification link from AWS once, which someone has to click.
#
# DKIM: each account signs with its own keys, so each has three CNAMEs in kthaisociety/dnscontrol
# (domains/kthais.com.js); staging's are in the dkim_records output. The MAIL FROM domain, ses.kthais.com,
# is shared: its MX and SPF are already there.

locals {
  ses_domain      = "kthais.com"
  mail_from       = "ses.kthais.com"
  dkim_key_length = "RSA_2048_BIT"

  staging_recipients = [
    "ops@kthais.com",
    "angelos.zacharioudakis@kthais.com",
  ]
}

# Production: made by hand on 2026-12-01 and imported.

import {
  provider = aws.production
  to       = aws_sesv2_email_identity.production
  id       = "kthais.com"
}

resource "aws_sesv2_email_identity" "production" {
  provider       = aws.production
  email_identity = local.ses_domain

  dkim_signing_attributes {
    next_signing_key_length = local.dkim_key_length
  }

  lifecycle {
    prevent_destroy = true
  }
}

import {
  provider = aws.production
  to       = aws_sesv2_email_identity_mail_from_attributes.production
  id       = "kthais.com"
}

resource "aws_sesv2_email_identity_mail_from_attributes" "production" {
  provider               = aws.production
  email_identity         = aws_sesv2_email_identity.production.email_identity
  mail_from_domain       = local.mail_from
  behavior_on_mx_failure = "USE_DEFAULT_VALUE"
}

# Staging.

resource "aws_sesv2_email_identity" "staging" {
  provider       = aws.staging
  email_identity = local.ses_domain

  dkim_signing_attributes {
    next_signing_key_length = local.dkim_key_length
  }
}

resource "aws_sesv2_email_identity_mail_from_attributes" "staging" {
  provider               = aws.staging
  email_identity         = aws_sesv2_email_identity.staging.email_identity
  mail_from_domain       = local.mail_from
  behavior_on_mx_failure = "USE_DEFAULT_VALUE"
}

resource "aws_sesv2_email_identity" "staging_recipient" {
  provider       = aws.staging
  for_each       = toset(local.staging_recipients)
  email_identity = each.key
}
