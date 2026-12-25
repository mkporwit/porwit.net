locals {
  buckets = {
    data = "${var.bucket_name_prefix}-data-${var.account_id}"
    logs = "${var.bucket_name_prefix}-logs-${var.account_id}"
  }
  bucket_arns = { for key, name in local.buckets : key => "arn:aws:s3:::${name}" }

  # Prefix => days. No rule may match receipts/, which outlive the events on purpose.
  expiry = {
    data = { for s in local.streams : "${s.prefix}/" => var.expiration_days }
    logs = { "AWSLogs/" = 90 }
  }

  tls_only = { for key, arn in local.bucket_arns : key => {
    Sid       = "DenyInsecureTransport"
    Effect    = "Deny"
    Principal = "*"
    Action    = "s3:*"
    Resource  = [arn, "${arn}/*"]
    Condition = { Bool = { "aws:SecureTransport" = "false" } }
  } }

  data_bucket_policy = {
    Version = "2012-10-17"
    Statement = [
      local.tls_only.data,
      {
        # "*" is the only value S3 accepts for this header. The calls that start a multipart upload and send its
        # parts never carry it, so this refuses multipart uploads too. The uploader makes single puts.
        Sid       = "DenyUnconditionalPut"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:PutObject"
        Resource  = [for key in local.writer_keys : "${local.bucket_arns.data}/${key}"]
        Condition = { Null = { "s3:if-none-match" = "true" } }
      },
    ]
  }

  log_bucket_policy = {
    Version = "2012-10-17"
    Statement = [
      local.tls_only.logs,
      {
        # By ARN and not as a principal, so the bucket can exist before the roles do.
        Sid       = "DenyPilotRoles"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource  = [local.bucket_arns.logs, "${local.bucket_arns.logs}/*"]
        Condition = { ArnEquals = { "aws:PrincipalArn" = values(local.role_arns) } }
      },
      {
        Sid       = "DenyOtherLogWriters"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:PutObject"
        Resource  = "${local.bucket_arns.logs}/*"
        Condition = { StringNotEquals = { "aws:SourceArn" = local.trail_arn } }
      },
      {
        Sid       = "CloudTrailAclCheck"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:GetBucketAcl"
        Resource  = local.bucket_arns.logs
        Condition = { StringEquals = { "aws:SourceArn" = local.trail_arn } }
      },
      {
        Sid       = "CloudTrailWrite"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:PutObject"
        Resource  = "${local.bucket_arns.logs}/AWSLogs/${var.account_id}/*"
        Condition = { StringEquals = {
          "aws:SourceArn" = local.trail_arn
          "s3:x-amz-acl"  = "bucket-owner-full-control"
        } }
      },
    ]
  }

  bucket_policies = {
    data = jsonencode(local.data_bucket_policy)
    logs = jsonencode(local.log_bucket_policy)
  }
}

resource "aws_s3_bucket" "pilot" {
  for_each = local.buckets

  bucket        = each.value
  force_destroy = false
  tags          = local.tags
}

resource "aws_s3_bucket_public_access_block" "pilot" {
  for_each = local.buckets

  bucket                  = aws_s3_bucket.pilot[each.key].bucket
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "pilot" {
  for_each = local.buckets

  bucket = aws_s3_bucket.pilot[each.key].bucket

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Off, so that an empty listing means the objects are gone.
resource "aws_s3_bucket_versioning" "pilot" {
  for_each = local.buckets

  bucket = aws_s3_bucket.pilot[each.key].bucket

  versioning_configuration {
    status = "Disabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "pilot" {
  for_each = local.buckets

  bucket = aws_s3_bucket.pilot[each.key].bucket

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_policy" "pilot" {
  for_each = local.buckets

  bucket = aws_s3_bucket.pilot[each.key].bucket
  policy = local.bucket_policies[each.key]

  depends_on = [aws_s3_bucket_public_access_block.pilot]
}

resource "aws_s3_bucket_lifecycle_configuration" "pilot" {
  for_each = var.enable_lifecycle ? local.buckets : {}

  bucket = aws_s3_bucket.pilot[each.key].bucket

  dynamic "rule" {
    for_each = local.expiry[each.key]

    content {
      id     = "expire-${replace(trimsuffix(rule.key, "/"), "/", "-")}"
      status = "Enabled"

      filter {
        prefix = rule.key
      }

      expiration {
        days = rule.value
      }
    }
  }

  depends_on = [aws_s3_bucket_versioning.pilot]
}
