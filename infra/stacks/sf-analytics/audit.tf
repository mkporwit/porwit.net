locals {
  trail_arn = "arn:aws:cloudtrail:${local.region}:${var.account_id}:trail/${local.name}"
}

# Object reads and writes in the pilot data bucket, and nothing else. The provider starts a new trail before it
# installs the selector, and a new trail records management events. So the trail is created stopped.
resource "aws_cloudtrail" "pilot" {
  name                          = local.name
  enable_logging                = var.trail_logging
  s3_bucket_name                = aws_s3_bucket.pilot["logs"].bucket
  is_multi_region_trail         = false
  include_global_service_events = false
  tags                          = local.tags

  advanced_event_selector {
    name = "pilot data objects"

    field_selector {
      field  = "eventCategory"
      equals = ["Data"]
    }
    field_selector {
      field  = "resources.type"
      equals = ["AWS::S3::Object"]
    }
    field_selector {
      field       = "resources.ARN"
      starts_with = ["${local.bucket_arns.data}/"]
    }
  }

  depends_on = [aws_s3_bucket_policy.pilot]
}

check "audit_trail" {
  assert {
    condition     = var.trail_logging
    error_message = "The audit trail is off. Uploads must not start until trail_logging is true."
  }
}

# Reports late and stops nothing. The tag must already be an active cost allocation tag; see the README.
resource "aws_budgets_budget" "pilot" {
  name         = local.name
  budget_type  = "COST"
  limit_amount = "10"
  limit_unit   = "USD"
  time_unit    = "MONTHLY"
  tags         = local.tags

  cost_filter {
    name   = "TagKeyValue"
    values = [format("user:Pilot$%s", local.tags.Pilot)]
  }

  notification {
    notification_type          = "ACTUAL"
    comparison_operator        = "GREATER_THAN"
    threshold                  = 5
    threshold_type             = "ABSOLUTE_VALUE"
    subscriber_email_addresses = var.budget_alert_emails
  }
}
