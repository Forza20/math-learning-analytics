-- Read-only role for the Statistik repo, which counts real rounds and answers per day.
-- stats_reader was made by hand in the SQL editor, so no migration created it and a
-- database rebuilt from these files would lack it (found 2026-12-26). This file
-- describes the role as it is in the live project. Safe to run again.
--
-- It can read bronze.answer_events and nothing else.
--
-- The password is not set here, so a new role cannot log in until the owner sets one
-- and puts it in the SUPABASE_DB_URL secret of the Statistik repo.

do $$
begin
    if not exists (select 1 from pg_roles where rolname = 'stats_reader') then
        create role stats_reader login;
    end if;
end
$$;

-- At most two sessions, and no query longer than 30 seconds.
alter role stats_reader connection limit 2;
alter role stats_reader set statement_timeout = '30s';

grant usage on schema bronze to stats_reader;
grant select on bronze.answer_events to stats_reader;

drop policy if exists stats_reader_select on bronze.answer_events;
create policy stats_reader_select
    on bronze.answer_events
    for select
    to stats_reader
    using (true);
