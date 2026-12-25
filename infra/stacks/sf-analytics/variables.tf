variable "account_id" {
  description = "12-digit ID of the only AWS account this stack may be applied to"
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "Use the 12-digit account ID."
  }
}

variable "project_id" {
  description = "Opaque ID of the registered project"
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9_-]{1,80}$", var.project_id))
    error_message = "Use 1 to 80 of a-z, 0-9, _ and -."
  }
}

variable "writer_id" {
  description = "Opaque ID of the registered writer"
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9_-]{1,80}$", var.writer_id))
    error_message = "Use 1 to 80 of a-z, 0-9, _ and -."
  }
}

variable "operator_principal_arn" {
  description = "IAM user or role that may assume the writer role"
  type        = string

  validation {
    condition     = can(regex("^arn:aws:iam::[0-9]{12}:(user|role)/([A-Za-z0-9+=,.@_-]+/)*[A-Za-z0-9+=,.@_-]{1,64}$", var.operator_principal_arn))
    error_message = "Name one IAM user or role by its exact ARN. No wildcard, account root or session."
  }
}

variable "analyst_principal_arns" {
  description = "IAM users or roles that may assume the analyst role, one per approved reader"
  type        = set(string)

  validation {
    condition = length(var.analyst_principal_arns) > 0 && alltrue([
      for arn in var.analyst_principal_arns : can(regex("^arn:aws:iam::[0-9]{12}:(user|role)/([A-Za-z0-9+=,.@_-]+/)*[A-Za-z0-9+=,.@_-]{1,64}$", arn))
    ])
    error_message = "Name at least one IAM user or role by its exact ARN. No wildcard, account root or session."
  }
}

variable "budget_alert_emails" {
  description = "Addresses that receive the budget alert"
  type        = set(string)

  validation {
    condition     = length(var.budget_alert_emails) > 0 && alltrue([for e in var.budget_alert_emails : can(regex("^[^@\\s]+@[^@\\s]+$", e))])
    error_message = "Give at least one email address."
  }
}

variable "bucket_name_prefix" {
  description = "Start of both bucket names; -data-<account> and -logs-<account> follow"
  type        = string
  default     = "sf-analytics-pilot"

  validation {
    condition = (
      can(regex("^[a-z0-9][a-z0-9-]{1,43}[a-z0-9]$", var.bucket_name_prefix)) &&
      !can(regex("^(xn--|sthree-|amzn-s3-demo-)", "${var.bucket_name_prefix}-"))
    )
    error_message = "Use 3 to 45 of a-z, 0-9 and -, starting and ending with a letter or digit, and no prefix that S3 reserves."
  }
}

variable "expiration_days" {
  description = "Days until events, and lineage when enabled, expire. Lower it only for the short-lived expiry test."
  type        = number
  default     = 90

  validation {
    condition     = var.expiration_days >= 1 && var.expiration_days <= 90 && floor(var.expiration_days) == var.expiration_days
    error_message = "Use a whole number of days from 1 to 90."
  }
}

variable "enable_roles" {
  description = "Create the writer and analyst roles (OPS-4)"
  type        = bool
  default     = true
}

variable "enable_lifecycle" {
  description = "Set the expiry rules on both buckets (OPS-3). Uploads must not start without them."
  type        = bool
  default     = true
}

variable "enable_lineage" {
  description = "Add the separately authorized v1 lineage stream (WRITE-6 and READ-5)"
  type        = bool
  default     = false
}

variable "trail_logging" {
  description = "Record object events. Leave false for the apply that creates the trail, then set true; see the README."
  type        = bool
  default     = false
  nullable    = false
}

variable "writer_permissions" {
  description = "Keep the writer role's permissions. False removes them and leaves the role, its trust and its session deny."
  type        = bool
  default     = true
}

variable "analyst_permissions" {
  description = "Keep the analyst role's permissions. False removes them and leaves the role, its trust and its session deny."
  type        = bool
  default     = true
}

variable "revoke_before" {
  description = "Per role (writer, analyst), refuse every session issued before this UTC time, such as 2026-12-31T00:00:00Z"
  type        = map(string) # not an object, which would silently drop a misspelled role
  default     = {}

  validation {
    condition     = length(setsubtract(keys(var.revoke_before), ["analyst", "writer"])) == 0
    error_message = "The only roles are writer and analyst."
  }
  validation {
    condition = alltrue([
      for t in values(var.revoke_before) : can(regex("^[0-9-]{10}T[0-9:]{8}Z$", t)) && can(formatdate("YYYY", t))
    ])
    error_message = "Use a UTC time such as 2026-12-31T00:00:00Z."
  }
}
