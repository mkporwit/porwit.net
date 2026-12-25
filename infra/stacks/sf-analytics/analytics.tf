locals {
  # From sf-history at d97e0cfe5345: manifest_digest() of the column contract, and the SHA-256 of views.sql.
  # Update a pin only together with its file in contract/.
  manifest_sha256 = "cb326f0be9405cea5a4f7295f49634617bc5dafd5defc853d9b0dcca1bcbf127"
  views_sha256    = "0e47ee43109e5d81a1512f7f93b677ce258a74946042c86e3bb1bb84d2933cbf"

  # sf-history hashes the sorted, compact JSON of the manifest without its own digest; jsonencode writes the same bytes.
  schema_fingerprint = sha256(jsonencode({ for key, value in local.manifest : key => value if key != "sha256" }))

  database    = "sf_analytics_pilot"
  glue_arn    = "arn:aws:glue:${local.region}:${var.account_id}"
  table_names = [for s in local.streams : s.table]

  views_sql = file("${path.module}/contract/views.sql")
  view_sql  = { for match in regexall("CREATE VIEW (\\w+) AS\\n([^;]*);", local.views_sql) : match[0] => match[1] }

  events_columns  = local.manifest.streams["events-v3"].columns
  lineage_columns = local.manifest.streams["lineage-v1"].columns
  review_columns = [
    "project_id", "review_scope", "implementation_host", "implementation_provider", "implementation_model",
    "implementation_evidence", "reviewer_host", "reviewer_provider", "reviewer_model", "reviewer_evidence",
    "reviewer_policy", "reviewer_isolation", "reviewer_fallback",
  ]
  event_types = { for c in local.events_columns : c.name => c.type }

  # Glue has to be told the columns that each view returns. The SQL itself is the vendored text.
  view_columns = {
    sf_observations_v3 = concat(local.events_columns, [{ name = "variants", type = "bigint" }])
    sf_review_models_v3 = concat(
      [for name in local.review_columns : { name = name, type = local.event_types[name] }],
      [{ name = "reviews", type = "bigint" }, { name = "repairs", type = "bigint" }],
    )
    sf_links_v1 = concat(local.lineage_columns, [{ name = "variants", type = "bigint" }])
  }
  views = { for name, columns in local.view_columns : name => { sql = local.view_sql[name], columns = columns }
  if name != "sf_links_v1" || var.enable_lineage }

  # Glue uses Hive type names and the view text uses Trino's.
  trino_types = { string = "varchar", int = "integer", bigint = "bigint", boolean = "boolean" }
  view_text = { for name, view in local.views : name => base64encode(jsonencode({
    originalSql = view.sql
    catalog     = "awsdatacatalog"
    schema      = local.database
    columns     = [for c in view.columns : { name = c.name, type = local.trino_types[c.type] }]
  })) }

  workgroup = {
    enforced             = true
    managed_results      = true
    bytes_scanned_cutoff = 1073741824 # 1 GiB
  }
}

resource "aws_glue_catalog_database" "pilot" {
  name = local.database
  tags = local.tags

  lifecycle {
    precondition {
      condition     = local.schema_fingerprint == local.manifest_sha256 && local.manifest.sha256 == local.manifest_sha256
      error_message = "contract/manifest.json is not the pinned sf-history manifest."
    }
    precondition {
      condition     = sha256(local.views_sql) == local.views_sha256
      error_message = "contract/views.sql is not the pinned sf-history file."
    }
  }
}

resource "aws_glue_catalog_table" "stream" {
  for_each = local.streams

  database_name = aws_glue_catalog_database.pilot.name
  name          = each.value.table
  table_type    = "EXTERNAL_TABLE"

  parameters = {
    EXTERNAL       = "TRUE"
    classification = "json"
  }

  storage_descriptor {
    # The project's own prefix: Athena lists and reads with the analyst's permissions, which stop there (READ-2).
    location      = "s3://${aws_s3_bucket.pilot["data"].bucket}/${each.value.prefix}/${var.project_id}/"
    input_format  = "org.apache.hadoop.mapred.TextInputFormat"
    output_format = "org.apache.hadoop.hive.ql.io.HiveIgnoreKeyTextOutputFormat"

    ser_de_info {
      serialization_library = "org.apache.hive.hcatalog.data.JsonSerDe"
    }

    dynamic "columns" {
      for_each = each.value.columns

      content {
        name = columns.value.name
        type = columns.value.type
      }
    }
  }
}

resource "aws_glue_catalog_table" "view" {
  for_each = local.views

  database_name = aws_glue_catalog_database.pilot.name
  name          = each.key
  table_type    = "VIRTUAL_VIEW"

  # The form in which Athena itself stores a view.
  parameters         = { presto_view = "true", comment = "Presto View" }
  view_original_text = "/* Presto View: ${local.view_text[each.key]} */"
  view_expanded_text = "/* Presto View */"

  storage_descriptor {
    dynamic "columns" {
      for_each = each.value.columns

      content {
        name = columns.value.name
        type = columns.value.type
      }
    }
  }

  depends_on = [aws_glue_catalog_table.stream]
}

resource "aws_athena_workgroup" "pilot" {
  name          = local.name
  description   = "sf-analytics pilot queries"
  force_destroy = false
  tags          = local.tags

  configuration {
    enforce_workgroup_configuration = local.workgroup.enforced
    bytes_scanned_cutoff_per_query  = local.workgroup.bytes_scanned_cutoff

    # Athena keeps managed results for 24 hours. No results bucket exists.
    managed_query_results_configuration {
      enabled = local.workgroup.managed_results
    }
  }
}
