# The separately authorized v1 lineage stream (WRITE-6 and READ-5).

mock_provider "aws" {}

variables {
  account_id             = "123456789012"
  project_id             = "proj-a"
  writer_id              = "writer-1"
  operator_principal_arn = "arn:aws:iam::123456789012:user/operator"
  analyst_principal_arns = ["arn:aws:iam::123456789012:role/team/reader"]
  budget_alert_emails    = ["pilot@example.com"]
  trail_logging          = true
  enable_lineage         = true
}

run "lineage" {
  command = plan

  assert {
    condition = {
      for s in jsondecode(aws_iam_role_policy.permissions["writer"].policy).Statement :
      s.Sid => s.Sid == "ListOwnPrefixes" ? s.Condition.StringLike["s3:prefix"] : [
        for arn in s.Resource : trimprefix(arn, "arn:aws:s3:::sf-analytics-pilot-data-123456789012/")
      ]
      } == {
      for sid in ["CreateOwnObjects", "ListOwnPrefixes", "ReadOwnObjects"] :
      sid => ["v3/events/proj-a/writer-1/*", "v1/lineage/proj-a/writer-1/*", "receipts/v1/proj-a/writer-1/*"]
    }
    error_message = "The writer also creates, reads and lists its own lineage."
  }
  assert {
    condition = [
      for s in jsondecode(aws_s3_bucket_policy.pilot["data"].policy).Statement : s.Resource if s.Sid == "DenyUnconditionalPut"
      ][0] == [
      "arn:aws:s3:::sf-analytics-pilot-data-123456789012/v3/events/proj-a/writer-1/*",
      "arn:aws:s3:::sf-analytics-pilot-data-123456789012/v1/lineage/proj-a/writer-1/*",
      "arn:aws:s3:::sf-analytics-pilot-data-123456789012/receipts/v1/proj-a/writer-1/*",
    ]
    error_message = "Lineage objects are create-only too."
  }
  assert {
    condition = (
      output.analyst_prefixes == ["v3/events/proj-a/", "v1/lineage/proj-a/"] &&
      jsondecode(aws_iam_role_policy.permissions["analyst"].policy).Statement[0].Resource == [
        "arn:aws:s3:::sf-analytics-pilot-data-123456789012/v3/events/proj-a/*",
        "arn:aws:s3:::sf-analytics-pilot-data-123456789012/v1/lineage/proj-a/*",
      ] &&
      jsondecode(aws_iam_role_policy.permissions["analyst"].policy).Statement[1].Condition.StringLike["s3:prefix"] == [
        "v3/events/proj-a/*", "v1/lineage/proj-a/*",
      ]
    )
    error_message = "The analyst reads the project's lineage and still no receipts."
  }
  assert {
    condition = { for r in aws_s3_bucket_lifecycle_configuration.pilot["data"].rule : r.filter[0].prefix => r.expiration[0].days } == {
      "v3/events/"  = 90
      "v1/lineage/" = 90
    }
    error_message = "Lineage expires like events, and receipts still do not."
  }
  assert {
    condition = { for t in aws_glue_catalog_table.stream : t.name => t.storage_descriptor[0].location } == {
      sf_events_v3  = "s3://sf-analytics-pilot-data-123456789012/v3/events/proj-a/"
      sf_lineage_v1 = "s3://sf-analytics-pilot-data-123456789012/v1/lineage/proj-a/"
    }
    error_message = "Each table points at the project's own prefix."
  }
  assert {
    condition = (
      keys(aws_glue_catalog_table.view) == ["sf_links_v1", "sf_observations_v3", "sf_review_models_v3"] &&
      output.glue_tables == ["sf_events_v3", "sf_lineage_v1", "sf_links_v1", "sf_observations_v3", "sf_review_models_v3"]
    )
    error_message = "Lineage adds its table and its view."
  }
  assert {
    condition = [
      for arn in jsondecode(aws_iam_role_policy.permissions["analyst"].policy).Statement[2].Resource : split("/", arn)[2] if strcontains(arn, ":table/")
    ] == output.glue_tables
    error_message = "The analyst's catalog grant names exactly the existing tables and views."
  }
}
