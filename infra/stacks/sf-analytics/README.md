# sf-analytics pilot stack

AWS side of the `sf-history` pilot: one private bucket for `v3` events and `v1` receipts, a writer role, an analyst role, an Athena query layer, an audit trail and a budget alert. It implements `docs/pilot-decision.md` in `sf-history` at `d97e0cfe5345`, called "the packet" below.

**Nothing here has been applied, and gate `G1` is undecided.** Do not run `tofu apply` before the operator has recorded a decision in the packet's G1 form. No deploy script calls this stack, and none should.

## Offline checks

They need no AWS credentials and make no AWS call. `init` downloads the provider from the OpenTofu registry. The tests need OpenTofu 1.8 or later; CI uses 1.13.13.

```bash
tofu init -backend=false
tofu fmt -check -recursive
tofu validate
tofu test
```

## Inputs

Required, with no defaults because this repository is public: `account_id`, `project_id`, `writer_id`, `operator_principal_arn`, `analyst_principal_arns` and `budget_alert_emails`. Keep their values in `terraform.tfvars`, which git ignores. `variables.tf` describes the rest.

Several inputs match separate lines of the G1 form. If a line is not ticked, switch its input off:

| G1 line | Input |
| --- | --- |
| Create the roles (OPS-4) | `enable_roles = false` if not ticked |
| Set lifecycle rules (OPS-3) | `enable_lifecycle = false` if not ticked. Uploads must then not start, because nothing would expire. |
| Synthetic lineage (WRITE-6 and READ-5) | `enable_lineage = true` only if ticked |
| Short-lived expiry test (OPS-3) | `expiration_days = 1` during the test, then back to 90 |

The audit trail takes two applies. The provider starts a new trail before it installs the selector, and a new trail records all management events in the region. If the selector call then failed, that would continue. So:

1. Apply with `trail_logging = false`, the default. The trail exists with its selector and records nothing. The plan warns that the trail is off.
2. Run `aws cloudtrail get-event-selectors --trail-name sf-analytics-pilot`. It must show one advanced selector, for object events of the data bucket only.
3. Set `trail_logging = true` and apply. The only change to the trail is that it starts. Uploads must not start before this.

Setting it back to false stops the trail, which needs `cloudtrail:StopLogging` from OPS-9.

`enable_lineage = false` after lineage was on removes the lineage expiry rule, so objects still under `v1/lineage/` would stay forever. Wait until that prefix is empty before switching it off. The change also deletes the lineage table and view, which needs `glue:DeleteTable` from OPS-9.

## Query layer

`contract/` holds unchanged copies of `fixtures/v3/manifest.json` and `sql/v3/views.sql`. The stack refuses to plan if either differs from its pinned digest in `analytics.tf`. To adopt a new contract, replace the file and its digest together.

Tables, columns and views come from those files. No model or provider name appears in the stack, so a newly qualified model in the `sf-history` catalog needs no change here (`C30`).

**READ-2 and Athena.** Athena lists and reads S3 with the caller's permissions. The analyst may only list and read `v3/events/<project>/` (and `v1/lineage/<project>/` with lineage on), so each table's location is the project's own prefix. A table on the shared `v3/events/` would fail with an access error. A second project therefore needs its own tables.

The workgroup keeps results in Athena's managed storage for 24 hours, so there is no results bucket and the analyst has no S3 write permission. A query that scans more than 1 GiB is cancelled.

## Outputs for the host

The `destination` in the host's registration takes exactly these fields. It refuses any other, so role ARNs and prefixes do not go there.

| Registration field | Value |
| --- | --- |
| `backend` | `s3` |
| `account_id` and `bucket_owner` | output `account_id`, in both |
| `region` | output `region` |
| `bucket` | output `data_bucket_name` |
| `profile` | the AWS CLI profile that assumes output `writer_role_arn`; never `default` |

The registration's `project_id` and `writer_id` have to be the same as this stack's inputs. The host derives its object keys from them, so compare those keys with `writer_prefixes` before the first upload. `analyst_role_arn` goes into the reader's own AWS profile.

Two fingerprints pin what the host was tested against:

- `schema_fingerprint` equals `manifest_digest()` in `sf-history`.
- `policy_fingerprint` is the SHA-256 of the sorted, compact JSON of both bucket policies, the expiry rules, the workgroup limits, and each role's trust, permissions and session deny. Any change to one of them changes it, including a revocation. Budget and email addresses are not part of it.

## Revocation

The packet's Revocation section has the full steps. The order of the AWS part depends on the case:

- **Routine:** first revoke the registration on the host and reconcile the open batches with `sf-history verify`, which still needs the writer role. Then remove the writer here. Remove the analyst only if reading should end too.
- **Urgent:** first remove the writer and the analyst here. Then revoke the registration on the host.

A revoked registration cannot be reactivated. To remove a role's access, set both of its inputs in one apply:

```hcl
writer_permissions = false
revoke_before      = { writer = "2026-12-31T00:00:00Z" } # the current UTC time
```

The first removes the role's permissions. The second refuses every session issued before that time. Both are needed: without the first, a new session gets access again. For the analyst use `analyst_permissions` and `revoke_before.analyst`. IAM changes take a short time to spread, so confirm the result: a writer put is refused, and an analyst read is refused if you removed the analyst.

Keep the cutoff if a role's permissions are ever restored for a new registration. Removing it would revive older sessions that have not expired.

## Budget

The budget is US$10 a month. It sends an alert once actual cost is above US$5. It counts only cost that carries the tag `Pilot = sf-analytics`.

- **Before applying**, someone with access to the account's billing checks that `Pilot` is an active cost allocation tag. The check is `ce:ListCostAllocationTags`, or the Cost allocation tags page in Billing. While the tag is inactive the budget reads zero and never alerts. Neither the check nor the activation is part of OPS-7. Activation changes the account and needs its own authorization.
- **At US$5**, review usage: which uploads and queries caused the cost, and whether it will reach the cap.
- **Audit share:** in Cost Explorer, filter on the tag and the CloudTrail service. The packet allows US$2 a month.
- **At US$2 of audit cost or US$10 in total**, stop uploads and queries until a new amount is approved. The alert arrives late and stops nothing by itself.

## Operator actions

These are the exact actions behind the packet's OPS rows. `<state>` is `jobtracker-tfstate-569397624996`, `<data>` and `<logs>` are the two pilot buckets, `<a>` is the account ID, and every pilot name is `sf-analytics-pilot` unless shown. The lists come from the resources in this stack and the API calls their provider makes. They have not been tried against AWS. `I2` has to confirm them. If the provider asks for another action, add that action here after review, not a wildcard.

**OPS-1, state.**

- `s3:ListBucket` on `<state>`, with `s3:prefix` equal to `sf-analytics/terraform.tfstate`
- `s3:GetObject`, `s3:PutObject` on `<state>/sf-analytics/terraform.tfstate`
- `dynamodb:GetItem`, `dynamodb:PutItem`, `dynamodb:DeleteItem` on table `jobtracker-tflock`, with `dynamodb:LeadingKeys` limited to `<state>/sf-analytics/terraform.tfstate` and the same key ending in `-md5`
- First use is a check for `I2`: while the state object does not exist yet, S3 may answer the backend with 403 instead of 404, because the operator may not list the whole bucket.

**OPS-2, data bucket.** On `<data>` only:

- Configure: `s3:CreateBucket`, `s3:PutBucketTagging`, `s3:PutBucketPublicAccessBlock`, `s3:PutBucketOwnershipControls`, `s3:PutEncryptionConfiguration`, `s3:PutBucketPolicy`
- Read the configuration: `s3:GetBucketLocation`, `s3:GetBucketTagging`, `s3:GetBucketPublicAccessBlock`, `s3:GetBucketOwnershipControls`, `s3:GetEncryptionConfiguration`, `s3:GetBucketPolicy`, `s3:GetBucketVersioning`, `s3:GetLifecycleConfiguration`, `s3:GetBucketAcl`, `s3:GetBucketCORS`, `s3:GetBucketWebsite`, `s3:GetBucketLogging`, `s3:GetBucketRequestPayment`, `s3:GetBucketObjectLockConfiguration`, `s3:GetAccelerateConfiguration`, `s3:GetReplicationConfiguration`
- Read the content: `s3:ListBucket`, and `s3:GetObject` on `<data>/*`
- Left out on purpose: `s3:PutBucketVersioning`, because versioning has to stay off, and `s3:PutLifecycleConfiguration`, which is OPS-3

**OPS-3, expiry (separate authorization).** `s3:PutLifecycleConfiguration`, `s3:GetLifecycleConfiguration` on `<data>` and `<logs>`. IAM cannot check which prefix a rule matches, so read the plan: no rule may match `receipts/`.

**OPS-4, roles.** On `arn:aws:iam::<a>:role/sf-analytics-pilot-writer` and `-analyst` only:

- `iam:CreateRole`, `iam:GetRole`, `iam:UpdateRole`, `iam:UpdateRoleDescription`, `iam:UpdateAssumeRolePolicy`, `iam:TagRole`, `iam:UntagRole`, `iam:ListRoleTags`
- `iam:PutRolePolicy`, `iam:GetRolePolicy`, `iam:DeleteRolePolicy`, `iam:ListRolePolicies`, `iam:ListAttachedRolePolicies`

`iam:DeleteRolePolicy` is what removes a role's permissions in a revocation. IAM cannot limit what a new policy grants, so compare the plan with the WRITE and READ rows.

**OPS-5, query layer.**

- `glue:CreateDatabase`, `glue:UpdateDatabase`, `glue:GetDatabase`, `glue:CreateTable`, `glue:UpdateTable`, `glue:GetTable`, `glue:GetPartitionIndexes`, `glue:GetTags`, `glue:TagResource`, `glue:UntagResource` on the account's catalog, `database/sf_analytics_pilot`, and in `table/sf_analytics_pilot/` the names in output `glue_tables`
- `athena:CreateWorkGroup`, `athena:UpdateWorkGroup`, `athena:GetWorkGroup`, `athena:TagResource`, `athena:UntagResource`, `athena:ListTagsForResource` on `workgroup/sf-analytics-pilot`

**OPS-6, audit.**

- `cloudtrail:CreateTrail`, `cloudtrail:UpdateTrail`, `cloudtrail:StartLogging`, `cloudtrail:PutEventSelectors`, `cloudtrail:GetTrailStatus`, `cloudtrail:GetEventSelectors`, `cloudtrail:GetInsightSelectors`, `cloudtrail:ListTags`, `cloudtrail:AddTags`, `cloudtrail:RemoveTags` on `trail/sf-analytics-pilot`
- `cloudtrail:DescribeTrails`, which has no resource-level control
- The OPS-2 configure and read lists on `<logs>`, and `s3:GetObject` on `<logs>/*`
- Left out on purpose: `cloudtrail:StopLogging` and `cloudtrail:DeleteTrail`, which are OPS-9

**OPS-7, budget.**

- `budgets:ViewBudget`, `budgets:ModifyBudget`, `budgets:TagResource`, `budgets:UntagResource`, `budgets:ListTagsForResource` on `arn:aws:budgets::<a>:budget/sf-analytics-pilot`
- `ce:GetCostAndUsage`, which has no resource-level control

**OPS-8, lookup.** Metadata only, no object content and no cost data:

- `tag:GetResources` with the filter `Pilot=sf-analytics`. It has no resource-level control and does not return IAM roles.
- By name, for each resource in the state: `s3:ListBucket` (does the bucket exist, and is it empty) and `s3:GetBucketTagging` on both buckets, `iam:GetRole`, `glue:GetDatabase`, `glue:GetTable`, `athena:GetWorkGroup`, `cloudtrail:DescribeTrails`, `budgets:ViewBudget`

**OPS-9, disposal (separate authorization).** Only the resources in this stack's state, in the packet's disposal order. `tofu destroy` also needs the configuration reads from OPS-2 to OPS-7.

- Content: `s3:ListBucket` on `<data>` and `<logs>`, `s3:DeleteObject` on `<data>/*` and `<logs>/*`
- Trail: `cloudtrail:StopLogging`, `cloudtrail:DeleteTrail` on `trail/sf-analytics-pilot`
- Buckets: `s3:DeleteBucket`, `s3:DeleteBucketPolicy`, `s3:PutBucketPublicAccessBlock`, `s3:PutBucketOwnershipControls`, `s3:PutEncryptionConfiguration`, `s3:PutLifecycleConfiguration` on `<data>` and `<logs>`. S3 has no separate permission for deleting the last four settings.
- Roles: `iam:DeleteRolePolicy`, `iam:ListInstanceProfilesForRole`, `iam:DeleteRole` on the two pilot roles
- Query layer: `glue:DeleteTable`, `glue:DeleteDatabase` on the OPS-5 resources, `athena:DeleteWorkGroup` on `workgroup/sf-analytics-pilot`
- Budget: `budgets:ModifyBudget` on `budget/sf-analytics-pilot`

Neither bucket has `force_destroy`, so deleting them fails until the operator has emptied both. The workgroup refuses deletion while it holds query history. At the packet's step 6, after both buckets are empty, delete it with `aws athena delete-work-group --work-group sf-analytics-pilot --recursive-delete-option`, then destroy the rest from the state.

## Not proven yet

The checks read the configuration and a mocked plan. These need the live sandbox (`I2` and `T1`, after `G1`):

- IAM and bucket policy decisions, above all the refusals
- Athena reading the tables and the Glue views. The analyst has exactly the packet's Glue actions. If Athena also asks for the `default` database or for `glue:GetPartitions`, that is a change to READ-3 and needs approval.
- CloudTrail delivery to the log bucket
- Real expiry, and `receipts/` surviving it
- Actual cost
