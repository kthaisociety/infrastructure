# The organization's monthly spend, on the KTHAIS card. AWS has no hard limit: a budget only alerts. Hard
# limits and organization policies are IT-40. Today almost nothing here costs money (SES is about $0.10
# per 1,000 emails), so any real spend is a surprise worth an email to ops.

resource "aws_budgets_budget" "monthly" {
  name         = "kthais-monthly"
  budget_type  = "COST"
  limit_amount = "10"
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  dynamic "notification" {
    for_each = [
      { type = "ACTUAL", threshold = 50 },
      { type = "ACTUAL", threshold = 100 },
      { type = "FORECASTED", threshold = 100 },
    ]
    content {
      comparison_operator        = "GREATER_THAN"
      notification_type          = notification.value.type
      threshold                  = notification.value.threshold
      threshold_type             = "PERCENTAGE"
      subscriber_email_addresses = ["ops@kthais.com"]
    }
  }
}
