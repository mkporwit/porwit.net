-- Views over the events v3 and lineage v1 tables. DuckDB, Athena and Trino run this same text.
-- They only read. Whether a row, model or provider is approved was checked before upload.

-- One row per distinct version of an event. Exact repeats collapse; variants > 1 marks an event ID
-- with contradictory versions, which totals leave out and the coverage query counts.
CREATE VIEW sf_observations_v3 AS
WITH deduplicated AS (
    SELECT DISTINCT schema_v, project_id, run_id, job_id, event_id, event_kind,
        event_day, host_kind, phase, attempt, family, outcome, exit_code,
        duration_ms, output_bytes, output_state, repeat_after_error, gap_code,
        review_scope, review_round, review_pass, implementation_host,
        implementation_model, reviewer_host, reviewer_model, reviewer_policy,
        reviewer_isolation, reviewer_fallback, review_verdict, findings_count,
        implementation_provider, reviewer_provider, implementation_evidence,
        reviewer_evidence
    FROM sf_events_v3
    WHERE schema_v = 3
)
SELECT schema_v, project_id, run_id, job_id, event_id, event_kind,
    event_day, host_kind, phase, attempt, family, outcome, exit_code,
    duration_ms, output_bytes, output_state, repeat_after_error, gap_code,
    review_scope, review_round, review_pass, implementation_host,
    implementation_model, reviewer_host, reviewer_model, reviewer_policy,
    reviewer_isolation, reviewer_fallback, review_verdict, findings_count,
    implementation_provider, reviewer_provider, implementation_evidence,
    reviewer_evidence, count(*) OVER (PARTITION BY project_id, event_id) AS variants
FROM deduplicated;

-- Reviews by who implemented and who reviewed. An unnamed model is null, and the evidence column says
-- why: unknown, conflict or multiple.
CREATE VIEW sf_review_models_v3 AS
SELECT project_id, review_scope, implementation_host, implementation_provider,
    implementation_model, implementation_evidence, reviewer_host, reviewer_provider,
    reviewer_model, reviewer_evidence, reviewer_policy, reviewer_isolation,
    reviewer_fallback, count(*) AS reviews,
    sum(CASE WHEN review_verdict = 'repair' THEN 1 ELSE 0 END) AS repairs
FROM sf_observations_v3
WHERE event_kind = 'review' AND variants = 1
GROUP BY project_id, review_scope, implementation_host, implementation_provider,
    implementation_model, implementation_evidence, reviewer_host, reviewer_provider,
    reviewer_model, reviewer_evidence, reviewer_policy, reviewer_isolation,
    reviewer_fallback;

-- Keep this statement last. It needs sf_lineage_v1, which exists only where lineage is authorized;
-- metrics-only readers leave it out, along with the last two queries.
CREATE VIEW sf_links_v1 AS
SELECT d.*, count(*) OVER (PARTITION BY project_id, link_id) AS variants
FROM (SELECT DISTINCT * FROM sf_lineage_v1 WHERE schema_v = 1) d;
