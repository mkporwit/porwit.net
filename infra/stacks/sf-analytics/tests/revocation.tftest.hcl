# Revocation is two switches per role: remove its permissions, and refuse its older sessions.

mock_provider "aws" {}

variables {
  account_id             = "123456789012"
  project_id             = "proj-a"
  writer_id              = "writer-1"
  operator_principal_arn = "arn:aws:iam::123456789012:user/operator"
  analyst_principal_arns = ["arn:aws:iam::123456789012:role/team/reader"]
  budget_alert_emails    = ["pilot@example.com"]
  trail_logging          = true
}

run "writer_only" {
  command = plan
  variables {
    writer_permissions = false
    revoke_before      = { writer = "2026-12-31T00:00:00Z" }
  }

  assert {
    condition     = keys(aws_iam_role_policy.permissions) == ["analyst"] && keys(aws_iam_role.pilot) == ["analyst", "writer"]
    error_message = "The writer loses its permissions, keeps its role, and the analyst is untouched."
  }
  assert {
    condition = { for name, p in aws_iam_role_policy.revocation : name => jsonencode(jsondecode(p.policy).Statement) } == {
      writer = jsonencode([{
        Sid       = "DenyOlderSessions"
        Effect    = "Deny"
        Action    = "*"
        Resource  = "*"
        Condition = { DateLessThan = { "aws:TokenIssueTime" = "2026-12-31T00:00:00Z" } }
      }])
    }
    error_message = "Only the writer's older sessions are refused, for every action."
  }
  assert {
    condition = (
      [for p in aws_iam_role_policy.revocation : p.role] == ["sf-analytics-pilot-writer"] &&
      [for p in aws_iam_role_policy.permissions : p.role] == ["sf-analytics-pilot-analyst"]
    )
    error_message = "The deny is attached to the writer, and the remaining permissions to the analyst."
  }
}

run "analyst_only" {
  command = plan
  variables {
    analyst_permissions = false
    revoke_before       = { analyst = "2026-12-31T00:00:00Z" }
  }

  assert {
    condition     = keys(aws_iam_role_policy.permissions) == ["writer"] && keys(aws_iam_role_policy.revocation) == ["analyst"]
    error_message = "The analyst can be revoked without the writer."
  }
  assert {
    condition = (
      [for p in aws_iam_role_policy.revocation : p.role] == ["sf-analytics-pilot-analyst"] &&
      [for p in aws_iam_role_policy.permissions : p.role] == ["sf-analytics-pilot-writer"]
    )
    error_message = "The deny is attached to the analyst, and the remaining permissions to the writer."
  }
}

run "sessions_without_permissions_change" {
  command = plan
  variables {
    revoke_before = { writer = "2026-12-31T00:00:00Z", analyst = "2026-12-30T12:00:00Z" }
  }

  assert {
    condition = { for name, p in aws_iam_role_policy.revocation : name => jsondecode(p.policy).Statement[0].Condition.DateLessThan["aws:TokenIssueTime"] } == {
      writer  = "2026-12-31T00:00:00Z"
      analyst = "2026-12-30T12:00:00Z"
    }
    error_message = "Each role has its own cutoff."
  }
  assert {
    condition     = keys(aws_iam_role_policy.permissions) == ["analyst", "writer"]
    error_message = "The cutoff and the permissions change separately."
  }
}

run "permissions_without_cutoff" {
  command = plan
  variables {
    writer_permissions  = false
    analyst_permissions = false
  }

  assert {
    condition     = length(aws_iam_role_policy.permissions) == 0 && length(aws_iam_role_policy.revocation) == 0 && length(aws_iam_role.pilot) == 2
    error_message = "Permissions can be removed on their own."
  }
}
