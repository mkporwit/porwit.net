locals {
  role_names = { for role in ["analyst", "writer"] : role => "${local.name}-${role}" }
  role_arns  = { for role, name in local.role_names : role => "arn:aws:iam::${var.account_id}:role/${name}" }

  trusted = {
    analyst = var.analyst_principal_arns
    writer  = [var.operator_principal_arn]
  }

  permissions = {
    writer = !var.writer_permissions ? null : {
      Version = "2012-10-17"
      Statement = [
        {
          Sid       = "CreateOwnObjects"
          Effect    = "Allow"
          Action    = "s3:PutObject"
          Resource  = [for key in local.writer_keys : "${local.bucket_arns.data}/${key}"]
          Condition = { Null = { "s3:if-none-match" = "false" } }
        },
        {
          Sid      = "ReadOwnObjects"
          Effect   = "Allow"
          Action   = "s3:GetObject"
          Resource = [for key in local.writer_keys : "${local.bucket_arns.data}/${key}"]
        },
        {
          Sid       = "ListOwnPrefixes"
          Effect    = "Allow"
          Action    = "s3:ListBucket"
          Resource  = local.bucket_arns.data
          Condition = { StringLike = { "s3:prefix" = local.writer_keys } }
        },
      ]
    }

    analyst = !var.analyst_permissions ? null : {
      Version = "2012-10-17"
      Statement = [
        {
          Sid      = "ReadProjectObjects"
          Effect   = "Allow"
          Action   = "s3:GetObject"
          Resource = [for key in local.analyst_keys : "${local.bucket_arns.data}/${key}"]
        },
        {
          Sid       = "ListProjectPrefixes"
          Effect    = "Allow"
          Action    = "s3:ListBucket"
          Resource  = local.bucket_arns.data
          Condition = { StringLike = { "s3:prefix" = local.analyst_keys } }
        },
        {
          Sid    = "ReadPilotCatalog"
          Effect = "Allow"
          Action = ["glue:GetDatabase", "glue:GetTable", "glue:GetTables"]
          Resource = concat(
            ["${local.glue_arn}:catalog", "${local.glue_arn}:database/${local.database}"],
            [for name in concat(local.table_names, keys(local.views)) : "${local.glue_arn}:table/${local.database}/${name}"],
          )
        },
        {
          Sid    = "QueryPilotWorkgroup"
          Effect = "Allow"
          Action = [
            "athena:StartQueryExecution",
            "athena:StopQueryExecution",
            "athena:GetQueryExecution",
            "athena:GetQueryResults",
            "athena:GetQueryResultsStream",
            "athena:GetWorkGroup",
          ]
          Resource = "arn:aws:athena:${local.region}:${var.account_id}:workgroup/${local.name}"
        },
      ]
    }
  }

  roles = { for role in keys(local.role_names) : role => {
    trust = {
      Version = "2012-10-17"
      Statement = [{
        Sid       = "ApprovedPrincipals"
        Effect    = "Allow"
        Principal = { AWS = local.trusted[role] }
        Action    = "sts:AssumeRole"
      }]
    }
    permissions = local.permissions[role]
    # Outlives the permissions, so that restoring them does not revive an older session.
    revocation = !contains(keys(var.revoke_before), role) ? null : {
      Version = "2012-10-17"
      Statement = [{
        Sid       = "DenyOlderSessions"
        Effect    = "Deny"
        Action    = "*"
        Resource  = "*"
        Condition = { DateLessThan = { "aws:TokenIssueTime" = var.revoke_before[role] } }
      }]
    }
  } }
  active_roles = { for name, role in local.roles : name => role if var.enable_roles }
}

resource "aws_iam_role" "pilot" {
  for_each = local.active_roles

  name                 = local.role_names[each.key]
  description          = "sf-analytics pilot ${each.key}"
  assume_role_policy   = jsonencode(each.value.trust)
  max_session_duration = 3600
  tags                 = local.tags

  lifecycle {
    precondition {
      condition = alltrue([
        for arn in local.trusted[each.key] : startswith(arn, "arn:aws:iam::${var.account_id}:") && !contains(values(local.role_arns), arn)
      ])
      error_message = "Trusted principals must belong to account_id and must not be a pilot role."
    }
  }
}

resource "aws_iam_role_policy" "permissions" {
  for_each = { for name, role in local.active_roles : name => role if role.permissions != null }

  name   = "permissions"
  role   = aws_iam_role.pilot[each.key].name
  policy = jsonencode(each.value.permissions)
}

resource "aws_iam_role_policy" "revocation" {
  for_each = { for name, role in local.active_roles : name => role if role.revocation != null }

  name   = "revoke-older-sessions"
  role   = aws_iam_role.pilot[each.key].name
  policy = jsonencode(each.value.revocation)
}
