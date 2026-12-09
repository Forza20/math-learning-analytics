-- Rate limit for the public game (security audit 2026-12-09).
-- The browser can insert anonymously, and session_id is set by the client, so a
-- limit per session stops no one. This caps all real (browser) rows together:
-- at most 120 per minute and 2,000 per hour. A full class playing at once stays
-- well below that. A bot can fill at most about 15 MB a day instead of hundreds.
--
-- Only rows with source = 'real' are counted and limited. anon cannot set source
-- (column grant in 0001), so every browser row is 'real'. The simulator writes
-- 'simulated' over a direct connection and is not affected.
--
-- A rejected row returns HTTP 400 to the game, which logs it and does not retry.
-- The trigger counts with the existing index on received_at. Rows inserted earlier
-- in the same statement are counted too, so one large batch request is capped as well.

create or replace function bronze.limit_real_inserts()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    per_minute integer;
    per_hour   integer;
begin
    if new.source <> 'real' then
        return new;
    end if;

    select
        count(*) filter (where received_at > now() - interval '1 minute'),
        count(*)
    into per_minute, per_hour
    from bronze.answer_events
    where source = 'real'
      and received_at > now() - interval '1 hour';

    if per_minute >= 120 or per_hour >= 2000 then
        raise exception 'Too many answers right now, try again later'
            using errcode = 'check_violation';
    end if;

    return new;
end;
$$;

-- Only the trigger may run it: no direct calls through the Data API.
revoke all on function bronze.limit_real_inserts() from public, anon, authenticated;

drop trigger if exists limit_real_inserts on bronze.answer_events;
create trigger limit_real_inserts
    before insert on bronze.answer_events
    for each row
    execute function bronze.limit_real_inserts();
