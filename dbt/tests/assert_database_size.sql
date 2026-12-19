{{ config(severity='error', warn_if='>=1', error_if='>=2') }}

-- The Free plan allows 500 MB, and the database turns read-only above it, so the
-- game would stop saving answers (security audit 2026-12-19). One row per limit
-- passed: above 250 MB the nightly run warns, above 400 MB it fails, so the red run
-- is caught by the daily check of failed GitHub Actions. The rate limit in
-- migration 0005 keeps growth from the browser to at most about 45 MB a day.

with size as (
    select pg_database_size(current_database()) as bytes
)

select 'above_250_mb' as check_name, pg_size_pretty(bytes) as size from size
where bytes > 250 * 1024 * 1024

union all

select 'above_400_mb', pg_size_pretty(bytes) from size
where bytes > 400 * 1024 * 1024
