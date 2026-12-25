# Default mode: v3 events and receipts, no lineage. The provider is mocked, so nothing here calls AWS.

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

run "storage" {
  command = plan

  assert {
    condition = { for key, b in aws_s3_bucket.pilot : key => b.bucket } == {
      data = "sf-analytics-pilot-data-123456789012"
      logs = "sf-analytics-pilot-logs-123456789012"
    }
    error_message = "The stack has exactly a data and a log bucket, named after the account."
  }
  assert {
    condition = alltrue([for key in ["data", "logs"] : (
      aws_s3_bucket_public_access_block.pilot[key].block_public_acls &&
      aws_s3_bucket_public_access_block.pilot[key].block_public_policy &&
      aws_s3_bucket_public_access_block.pilot[key].ignore_public_acls &&
      aws_s3_bucket_public_access_block.pilot[key].restrict_public_buckets &&
      aws_s3_bucket_ownership_controls.pilot[key].rule[0].object_ownership == "BucketOwnerEnforced" &&
      aws_s3_bucket_versioning.pilot[key].versioning_configuration[0].status == "Disabled" &&
      one(one(aws_s3_bucket_server_side_encryption_configuration.pilot[key].rule).apply_server_side_encryption_by_default).sse_algorithm == "AES256" &&
      !aws_s3_bucket.pilot[key].force_destroy
    )])
    error_message = "Both buckets are private, owner-enforced, unversioned, SSE-S3 and not force-destroyable."
  }
  assert {
    condition = alltrue([for key in ["data", "logs"] : contains([
      for s in jsondecode(aws_s3_bucket_policy.pilot[key].policy).Statement : jsonencode(s)
      ], jsonencode({
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource = [
          "arn:aws:s3:::sf-analytics-pilot-${key}-123456789012",
          "arn:aws:s3:::sf-analytics-pilot-${key}-123456789012/*",
        ]
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }))])
    error_message = "Both buckets refuse requests without TLS."
  }
  assert {
    condition = jsonencode([
      for s in jsondecode(aws_s3_bucket_policy.pilot["data"].policy).Statement : s if s.Sid != "DenyInsecureTransport"
      ]) == jsonencode([{
        Sid       = "DenyUnconditionalPut"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:PutObject"
        Resource = [
          "arn:aws:s3:::sf-analytics-pilot-data-123456789012/v3/events/proj-a/writer-1/*",
          "arn:aws:s3:::sf-analytics-pilot-data-123456789012/receipts/v1/proj-a/writer-1/*",
        ]
        Condition = { Null = { "s3:if-none-match" = "true" } }
    }])
    error_message = "The data bucket refuses a put without If-None-Match under events and receipts, and allows nobody anything."
  }
}

run "expiry" {
  command = plan

  assert {
    condition = {
      for key, c in aws_s3_bucket_lifecycle_configuration.pilot : key => {
        for r in c.rule : r.filter[0].prefix => "${r.status} ${r.expiration[0].days}"
      }
      } == {
      data = { "v3/events/" = "Enabled 90" }
      logs = { "AWSLogs/" = "Enabled 90" }
    }
    error_message = "Events and audit logs expire after 90 days. No rule matches receipts/."
  }
}

run "short_expiry" {
  command = plan
  variables {
    expiration_days = 1
  }

  assert {
    condition     = aws_s3_bucket_lifecycle_configuration.pilot["data"].rule[0].expiration[0].days == 1
    error_message = "The expiry test can shorten the window."
  }
  assert {
    condition     = aws_s3_bucket_lifecycle_configuration.pilot["logs"].rule[0].expiration[0].days == 90
    error_message = "Shortening the data window leaves the audit logs alone."
  }
}

run "roles" {
  command = plan

  assert {
    condition = { for name, r in aws_iam_role.pilot : name => jsonencode(jsondecode(r.assume_role_policy).Statement) } == {
      for name, arn in {
        writer  = "arn:aws:iam::123456789012:user/operator"
        analyst = "arn:aws:iam::123456789012:role/team/reader"
        } : name => jsonencode([{
          Sid       = "ApprovedPrincipals"
          Effect    = "Allow"
          Principal = { AWS = [arn] }
          Action    = "sts:AssumeRole"
      }])
    }
    error_message = "Only the operator assumes the writer role and only listed readers assume the analyst role."
  }
  assert {
    condition = jsonencode(jsondecode(aws_iam_role_policy.permissions["writer"].policy).Statement) == jsonencode([
      {
        Sid    = "CreateOwnObjects"
        Effect = "Allow"
        Action = "s3:PutObject"
        Resource = [
          "arn:aws:s3:::sf-analytics-pilot-data-123456789012/v3/events/proj-a/writer-1/*",
          "arn:aws:s3:::sf-analytics-pilot-data-123456789012/receipts/v1/proj-a/writer-1/*",
        ]
        Condition = { Null = { "s3:if-none-match" = "false" } }
      },
      {
        Sid    = "ReadOwnObjects"
        Effect = "Allow"
        Action = "s3:GetObject"
        Resource = [
          "arn:aws:s3:::sf-analytics-pilot-data-123456789012/v3/events/proj-a/writer-1/*",
          "arn:aws:s3:::sf-analytics-pilot-data-123456789012/receipts/v1/proj-a/writer-1/*",
        ]
      },
      {
        Sid       = "ListOwnPrefixes"
        Effect    = "Allow"
        Action    = "s3:ListBucket"
        Resource  = "arn:aws:s3:::sf-analytics-pilot-data-123456789012"
        Condition = { StringLike = { "s3:prefix" = ["v3/events/proj-a/writer-1/*", "receipts/v1/proj-a/writer-1/*"] } }
      },
    ])
    error_message = "The writer creates, reads and lists its own events and receipts, and nothing else."
  }
  assert {
    condition = jsonencode(jsondecode(aws_iam_role_policy.permissions["analyst"].policy).Statement) == jsonencode([
      {
        Sid      = "ReadProjectObjects"
        Effect   = "Allow"
        Action   = "s3:GetObject"
        Resource = ["arn:aws:s3:::sf-analytics-pilot-data-123456789012/v3/events/proj-a/*"]
      },
      {
        Sid       = "ListProjectPrefixes"
        Effect    = "Allow"
        Action    = "s3:ListBucket"
        Resource  = "arn:aws:s3:::sf-analytics-pilot-data-123456789012"
        Condition = { StringLike = { "s3:prefix" = ["v3/events/proj-a/*"] } }
      },
      {
        Sid    = "ReadPilotCatalog"
        Effect = "Allow"
        Action = ["glue:GetDatabase", "glue:GetTable", "glue:GetTables"]
        Resource = [
          "arn:aws:glue:us-west-2:123456789012:catalog",
          "arn:aws:glue:us-west-2:123456789012:database/sf_analytics_pilot",
          "arn:aws:glue:us-west-2:123456789012:table/sf_analytics_pilot/sf_events_v3",
          "arn:aws:glue:us-west-2:123456789012:table/sf_analytics_pilot/sf_observations_v3",
          "arn:aws:glue:us-west-2:123456789012:table/sf_analytics_pilot/sf_review_models_v3",
        ]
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
        Resource = "arn:aws:athena:us-west-2:123456789012:workgroup/sf-analytics-pilot"
      },
    ])
    error_message = "The analyst reads one project's events, the pilot catalog and the pilot workgroup, and nothing else."
  }
  assert {
    condition = (
      { for name, r in aws_iam_role.pilot : name => r.name } == { writer = "sf-analytics-pilot-writer", analyst = "sf-analytics-pilot-analyst" } &&
      { for name, p in aws_iam_role_policy.permissions : name => p.role } == { writer = "sf-analytics-pilot-writer", analyst = "sf-analytics-pilot-analyst" }
    )
    error_message = "Each permission policy is attached to its own role."
  }
  assert {
    condition     = length(aws_iam_role_policy.revocation) == 0
    error_message = "No session is refused until revoke_before is set."
  }
}

run "query_layer" {
  command = plan

  assert {
    condition = { for t in aws_glue_catalog_table.stream : t.name => [t.table_type, t.storage_descriptor[0].location] } == {
      sf_events_v3 = ["EXTERNAL_TABLE", "s3://sf-analytics-pilot-data-123456789012/v3/events/proj-a/"]
    }
    error_message = "The only table is sf_events_v3, on the project's own prefix, which READ-2 can list."
  }
  assert {
    condition = [for c in aws_glue_catalog_table.stream["events-v3"].storage_descriptor[0].columns : [c.name, c.type]] == [
      for c in jsondecode(file("contract/manifest.json")).streams["events-v3"].columns : [c.name, c.type]
    ]
    error_message = "The table has the manifest's columns in the manifest's order."
  }
  assert {
    condition     = keys(aws_glue_catalog_table.view) == ["sf_observations_v3", "sf_review_models_v3"]
    error_message = "Metrics-only mode has the two v3 views and no lineage view."
  }
  assert {
    condition = alltrue([for name, v in aws_glue_catalog_table.view : strcontains(
      file("contract/views.sql"),
      "CREATE VIEW ${name} AS\n${jsondecode(base64decode(regex("^/\\* Presto View: (\\S+) \\*/$", v.view_original_text)[0])).originalSql};",
    )])
    error_message = "Each view is the vendored SQL, unchanged."
  }
  assert {
    # The declared columns have to follow the SELECT list, which ends in the two aggregates.
    condition = [for c in aws_glue_catalog_table.view["sf_review_models_v3"].storage_descriptor[0].columns : c.name] == concat(
      [for name in split(",", regex("(?s)CREATE VIEW sf_review_models_v3 AS\nSELECT (.*?), count", file("contract/views.sql"))[0]) : trimspace(name)],
      ["reviews", "repairs"],
    )
    error_message = "The review view declares the columns that its SQL selects."
  }
  assert {
    condition = (
      aws_athena_workgroup.pilot.configuration[0].enforce_workgroup_configuration &&
      aws_athena_workgroup.pilot.configuration[0].bytes_scanned_cutoff_per_query == 1073741824 &&
      aws_athena_workgroup.pilot.configuration[0].managed_query_results_configuration[0].enabled &&
      length(aws_athena_workgroup.pilot.configuration[0].result_configuration) == 0
    )
    error_message = "The workgroup enforces managed results without a results bucket and a 1 GiB scan limit."
  }
}

run "audit_and_budget" {
  command = plan

  assert {
    condition = jsonencode([
      for s in jsondecode(aws_s3_bucket_policy.pilot["logs"].policy).Statement : s if s.Sid != "DenyInsecureTransport"
      ]) == jsonencode([
      {
        Sid       = "DenyPilotRoles"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource = [
          "arn:aws:s3:::sf-analytics-pilot-logs-123456789012",
          "arn:aws:s3:::sf-analytics-pilot-logs-123456789012/*",
        ]
        Condition = { ArnEquals = { "aws:PrincipalArn" = [
          "arn:aws:iam::123456789012:role/sf-analytics-pilot-analyst",
          "arn:aws:iam::123456789012:role/sf-analytics-pilot-writer",
        ] } }
      },
      {
        Sid       = "DenyOtherLogWriters"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:PutObject"
        Resource  = "arn:aws:s3:::sf-analytics-pilot-logs-123456789012/*"
        Condition = { StringNotEquals = { "aws:SourceArn" = "arn:aws:cloudtrail:us-west-2:123456789012:trail/sf-analytics-pilot" } }
      },
      {
        Sid       = "CloudTrailAclCheck"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:GetBucketAcl"
        Resource  = "arn:aws:s3:::sf-analytics-pilot-logs-123456789012"
        Condition = { StringEquals = { "aws:SourceArn" = "arn:aws:cloudtrail:us-west-2:123456789012:trail/sf-analytics-pilot" } }
      },
      {
        Sid       = "CloudTrailWrite"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:PutObject"
        Resource  = "arn:aws:s3:::sf-analytics-pilot-logs-123456789012/AWSLogs/123456789012/*"
        Condition = { StringEquals = {
          "aws:SourceArn" = "arn:aws:cloudtrail:us-west-2:123456789012:trail/sf-analytics-pilot"
          "s3:x-amz-acl"  = "bucket-owner-full-control"
        } }
      },
    ])
    error_message = "Only the pilot trail writes audit logs, and neither pilot role reaches them."
  }
  assert {
    condition = (
      aws_cloudtrail.pilot.name == "sf-analytics-pilot" &&
      aws_cloudtrail.pilot.s3_bucket_name == "sf-analytics-pilot-logs-123456789012" &&
      jsonencode({ for f in one(aws_cloudtrail.pilot.advanced_event_selector).field_selector : f.field => {
        for operator in ["equals", "starts_with", "ends_with", "not_equals", "not_starts_with", "not_ends_with"] :
        operator => f[operator] if length(coalesce(f[operator], [])) > 0
        } }) == jsonencode({
        "eventCategory"  = { equals = ["Data"] }
        "resources.type" = { equals = ["AWS::S3::Object"] }
        "resources.ARN"  = { starts_with = ["arn:aws:s3:::sf-analytics-pilot-data-123456789012/"] }
      })
    )
    error_message = "The trail records object events of the data bucket only."
  }
  assert {
    condition = (
      aws_budgets_budget.pilot.limit_amount == "10" &&
      aws_budgets_budget.pilot.limit_unit == "USD" &&
      aws_budgets_budget.pilot.time_unit == "MONTHLY" &&
      one(aws_budgets_budget.pilot.cost_filter).values == tolist(["user:Pilot$sf-analytics"]) &&
      one(aws_budgets_budget.pilot.notification).threshold == 5 &&
      one(aws_budgets_budget.pilot.notification).threshold_type == "ABSOLUTE_VALUE" &&
      one(aws_budgets_budget.pilot.notification).notification_type == "ACTUAL"
    )
    error_message = "The budget is US$10 a month for the pilot tag, with an alert at US$5 actual."
  }
  assert {
    condition = alltrue([for tags in concat(
      [for b in aws_s3_bucket.pilot : b.tags],
      [for r in aws_iam_role.pilot : r.tags],
      [aws_glue_catalog_database.pilot.tags, aws_athena_workgroup.pilot.tags, aws_cloudtrail.pilot.tags, aws_budgets_budget.pilot.tags],
    ) : tags == tomap({ Pilot = "sf-analytics", ManagedBy = "opentofu" })])
    error_message = "Every taggable resource carries the pilot tags."
  }
}

# The first apply: the trail and its selector exist before anything is recorded, and the plan warns that it is off.
run "trail_is_created_stopped" {
  command = plan
  variables {
    trail_logging = null # the default
  }
  expect_failures = [check.audit_trail]

  assert {
    condition     = !aws_cloudtrail.pilot.enable_logging && length(aws_cloudtrail.pilot.advanced_event_selector) == 1
    error_message = "A new trail must not record before its selector is installed."
  }
}

run "trail_is_started" {
  command = plan

  assert {
    condition     = aws_cloudtrail.pilot.enable_logging
    error_message = "trail_logging starts the trail."
  }
}

run "outputs" {
  command = plan

  assert {
    condition = (
      output.account_id == "123456789012" &&
      output.region == "us-west-2" &&
      output.data_bucket_name == "sf-analytics-pilot-data-123456789012" &&
      output.log_bucket_name == "sf-analytics-pilot-logs-123456789012" &&
      output.writer_role_arn == "arn:aws:iam::123456789012:role/sf-analytics-pilot-writer" &&
      output.analyst_role_arn == "arn:aws:iam::123456789012:role/sf-analytics-pilot-analyst" &&
      output.writer_prefixes == ["v3/events/proj-a/writer-1/", "receipts/v1/proj-a/writer-1/"] &&
      output.analyst_prefixes == ["v3/events/proj-a/"] &&
      output.glue_database == "sf_analytics_pilot" &&
      output.glue_tables == ["sf_events_v3", "sf_observations_v3", "sf_review_models_v3"] &&
      output.athena_workgroup == "sf-analytics-pilot" &&
      output.trail_arn == "arn:aws:cloudtrail:us-west-2:123456789012:trail/sf-analytics-pilot"
    )
    error_message = "The outputs name what the host registers."
  }
  assert {
    condition     = output.schema_fingerprint == "cb326f0be9405cea5a4f7295f49634617bc5dafd5defc853d9b0dcca1bcbf127"
    error_message = "The schema fingerprint is sf-history's manifest_digest()."
  }
  assert {
    # Computed outside this stack from the policies as the pilot packet states them.
    condition     = output.policy_fingerprint == "292ae916deae98b73f65f1bde9267705446a2353b660aba5396d22158f1617cf"
    error_message = "The policy changed. Review the change, then update this digest."
  }
}

run "without_roles_and_expiry" {
  command = plan
  variables {
    enable_roles     = false
    enable_lifecycle = false
  }

  assert {
    condition = (
      length(aws_iam_role.pilot) + length(aws_iam_role_policy.permissions) + length(aws_iam_role_policy.revocation) == 0 &&
      length(aws_s3_bucket_lifecycle_configuration.pilot) == 0 &&
      output.writer_role_arn == null && output.analyst_role_arn == null
    )
    error_message = "Roles and expiry rules are separate authorizations and can be left out."
  }
}

# C30: the reviewed catalog decides which models exist. This stack takes no model or provider as input, and the only
# values its SQL compares are the two below, so a newly qualified model changes no table, view, grant or plan.
run "model_neutral" {
  command = plan

  assert {
    condition = toset(flatten([
      for v in aws_glue_catalog_table.view :
      regexall("'[^']*'", jsondecode(base64decode(regex("Presto View: (\\S+)", v.view_original_text)[0])).originalSql)
    ])) == toset(["'review'", "'repair'"])
    error_message = "A view compares a value other than the event kind and the verdict."
  }
}
