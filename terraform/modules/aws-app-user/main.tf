# One app's IAM user in one account, and what it may do there: send email through SES as its sender
# address, and nothing else. Used by terraform/aws/apps.tf. Its access key is made by hand
# (docs/aws.md, "Adding an app").

terraform {
  required_providers {
    aws = {
      source = "hashicorp/aws"
    }
  }
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

resource "aws_iam_user" "this" {
  name = var.name
  path = "/apps/"
  tags = { app = var.name }
}

data "aws_iam_policy_document" "ses_send" {
  statement {
    sid = "SendAsItsSender"
    # SendRawEmail is what SES's SMTP interface uses; SendEmail is the API's.
    actions = ["ses:SendRawEmail", "ses:SendEmail"]
    # Every identity in the account: in the SES sandbox (staging), SES also checks the permission
    # against each recipient's identity, not only the sender's domain.
    resources = ["arn:aws:ses:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:identity/*"]

    condition {
      test     = "StringEquals"
      variable = "ses:FromAddress"
      values   = [var.sender]
    }
  }
}

resource "aws_iam_user_policy" "ses_send" {
  name   = "ses-send"
  user   = aws_iam_user.this.name
  policy = data.aws_iam_policy_document.ses_send.json
}
