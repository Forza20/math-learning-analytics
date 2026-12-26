-- Own database role for the nightly pipeline (security audit 2026-12-19).
-- Until now the simulator, dbt and dashboard/export.py logged in as postgres, so a
-- leaked GitHub secret gave full control of the database. The role pipeline can only:
--   - read bronze.answer_events, and insert simulated rows (never 'real' ones)
--   - own the silver and gold schemas and everything dbt builds in them
--   - create a schema (dbt creates silver and gold if they are missing)
-- It cannot touch auth, storage, the ratelimit schema or other roles.
--
-- The password is not set here. tools/new_pipeline_password.py makes one on the
-- owner's PC, copies it to the clipboard for the GitHub secret, and writes only a
-- SCRAM verifier (no password) that is applied with ALTER ROLE.
--
-- stats_reader (read-only role for the Statistik repo) gets a connection limit and
-- a statement timeout, so a leaked password cannot open many slow sessions.

do $$
begin
    if not exists (select 1 from pg_roles where rolname = 'pipeline') then
        create role pipeline login noinherit;
    end if;
end
$$;

-- postgres must be a member to hand objects over to pipeline.
grant pipeline to postgres;

grant connect, temporary, create on database postgres to pipeline;

-- Bronze: read everything, insert simulated rows only (all columns, for event_id).
grant usage on schema bronze to pipeline;
grant select, insert on bronze.answer_events to pipeline;

drop policy if exists pipeline_select on bronze.answer_events;
create policy pipeline_select
    on bronze.answer_events
    for select
    to pipeline
    using (true);

drop policy if exists pipeline_insert_simulated on bronze.answer_events;
create policy pipeline_insert_simulated
    on bronze.answer_events
    for insert
    to pipeline
    with check (source = 'simulated');

-- Silver and gold: pipeline owns the schemas and every object dbt has built so far.
alter schema silver owner to pipeline;
alter schema gold owner to pipeline;

alter view  silver.answers          owner to pipeline;
alter view  silver.sessions         owner to pipeline;
alter table silver.error_types      owner to pipeline;
alter table silver.exercise_levels  owner to pipeline;
alter table silver.spelling_words   owner to pipeline;

alter table gold.dim_date               owner to pipeline;
alter table gold.dim_error_type         owner to pipeline;
alter table gold.dim_exercise           owner to pipeline;
alter table gold.fct_answers            owner to pipeline;
alter table gold.fct_sessions           owner to pipeline;
alter table gold.mart_daily_activity    owner to pipeline;
alter table gold.mart_difficulty        owner to pipeline;
alter table gold.mart_dropoff           owner to pipeline;
alter table gold.mart_errors            owner to pipeline;
alter table gold.mart_hardest_questions owner to pipeline;
alter table gold.mart_task_types        owner to pipeline;
alter table gold.mart_times_tables      owner to pipeline;

-- stats_reader: at most two sessions, and no query longer than 30 seconds.
-- The role was made by hand before this file. In a new database it does not exist yet:
-- 0009 creates it with the same limits.
do $$
begin
    if exists (select 1 from pg_roles where rolname = 'stats_reader') then
        alter role stats_reader connection limit 2;
        alter role stats_reader set statement_timeout = '30s';
    end if;
end
$$;
