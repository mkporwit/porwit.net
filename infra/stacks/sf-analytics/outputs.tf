output "account_id" {
  description = "Account of the pilot, and the expected owner of both buckets"
  value       = var.account_id
}

output "region" {
  description = "Region of every regional resource"
  value       = local.region
}

output "data_bucket_name" {
  description = "Bucket for events, receipts and optional lineage"
  value       = aws_s3_bucket.pilot["data"].bucket
}

output "log_bucket_name" {
  description = "Bucket for the pilot trail's logs"
  value       = aws_s3_bucket.pilot["logs"].bucket
}

output "writer_role_arn" {
  description = "Role the uploader assumes; null while roles are off"
  value       = var.enable_roles ? local.role_arns.writer : null
}

output "analyst_role_arn" {
  description = "Role an approved reader assumes; null while roles are off"
  value       = var.enable_roles ? local.role_arns.analyst : null
}

output "writer_prefixes" {
  description = "Prefixes in the data bucket that this writer may create, read and list"
  value       = [for key in local.writer_keys : trimsuffix(key, "*")]
}

output "analyst_prefixes" {
  description = "Prefixes in the data bucket that the analyst may read and list"
  value       = [for key in local.analyst_keys : trimsuffix(key, "*")]
}

output "glue_database" {
  description = "Glue database"
  value       = aws_glue_catalog_database.pilot.name
}

output "glue_tables" {
  description = "Tables and views in the Glue database"
  value       = concat(local.table_names, keys(local.views))
}

output "athena_workgroup" {
  description = "Athena workgroup"
  value       = aws_athena_workgroup.pilot.name
}

output "trail_arn" {
  description = "CloudTrail trail for the data bucket's object events"
  value       = local.trail_arn
}

output "schema_fingerprint" {
  description = "Digest of the vendored column contract, the same as sf-history's manifest_digest()"
  value       = local.schema_fingerprint
}

output "policy_fingerprint" {
  description = "SHA-256 of the sorted, compact JSON of every access, expiry and query limit in force"
  value = sha256(jsonencode({
    data_bucket_policy = local.data_bucket_policy
    log_bucket_policy  = local.log_bucket_policy
    lifecycle          = var.enable_lifecycle ? local.expiry : null
    workgroup          = local.workgroup
    roles = { for name, role in local.active_roles : name => {
      trust       = role.trust
      permissions = role.permissions
      revocation  = role.revocation
    } }
  }))
}
