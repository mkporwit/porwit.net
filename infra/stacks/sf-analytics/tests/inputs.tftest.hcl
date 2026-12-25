# Inputs that would widen a policy or reach another account are refused.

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

run "wildcard_operator" {
  command = plan
  variables {
    operator_principal_arn = "arn:aws:iam::123456789012:user/*"
  }
  expect_failures = [var.operator_principal_arn]
}

run "account_root_reader" {
  command = plan
  variables {
    analyst_principal_arns = ["arn:aws:iam::123456789012:root"]
  }
  expect_failures = [var.analyst_principal_arns]
}

run "session_reader" {
  command = plan
  variables {
    analyst_principal_arns = ["arn:aws:sts::123456789012:assumed-role/reader/session"]
  }
  expect_failures = [var.analyst_principal_arns]
}

run "no_reader" {
  command = plan
  variables {
    analyst_principal_arns = []
  }
  expect_failures = [var.analyst_principal_arns]
}

run "operator_in_another_account" {
  command = plan
  variables {
    operator_principal_arn = "arn:aws:iam::210987654321:user/operator"
  }
  expect_failures = [aws_iam_role.pilot["writer"]]
}

run "writer_role_as_reader" {
  command = plan
  variables {
    analyst_principal_arns = ["arn:aws:iam::123456789012:role/sf-analytics-pilot-writer"]
  }
  expect_failures = [aws_iam_role.pilot["analyst"]]
}

run "ids_that_reach_further" {
  command = plan
  variables {
    account_id = "porwit"
    project_id = "*"
    writer_id  = "writer-1/../writer-2"
  }
  expect_failures = [var.account_id, var.project_id, var.writer_id]
}

run "expiry_beyond_the_packet" {
  command = plan
  variables {
    expiration_days = 91
  }
  expect_failures = [var.expiration_days]
}

run "expiry_of_zero" {
  command = plan
  variables {
    expiration_days = 0
  }
  expect_failures = [var.expiration_days]
}

run "local_time_cutoff" {
  command = plan
  variables {
    revoke_before = { writer = "2026-12-31T00:00:00-08:00" }
  }
  expect_failures = [var.revoke_before]
}

run "misspelled_role_in_revocation" {
  command = plan
  variables {
    revoke_before = { writre = "2026-12-31T00:00:00Z" }
  }
  expect_failures = [var.revoke_before]
}

run "principals_without_a_name" {
  command = plan
  variables {
    operator_principal_arn = "arn:aws:iam::123456789012:user//"
    analyst_principal_arns = ["arn:aws:iam::123456789012:role/team/"]
  }
  expect_failures = [var.operator_principal_arn, var.analyst_principal_arns]
}

run "reserved_bucket_prefix" {
  command = plan
  variables {
    bucket_name_prefix = "xn--pilot"
  }
  expect_failures = [var.bucket_name_prefix]
}

# Reserved only once -data-<account> follows.
run "reserved_bucket_name" {
  command = plan
  variables {
    bucket_name_prefix = "sthree"
  }
  expect_failures = [var.bucket_name_prefix]
}

run "nobody_to_alert" {
  command = plan
  variables {
    budget_alert_emails = []
  }
  expect_failures = [var.budget_alert_emails]
}
