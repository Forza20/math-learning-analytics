-- Rate limit per sender (security audit 2026-12-19).
-- 0004 capped all browser rows together, so one script could use the whole quota
-- and lock every real player out. Now each sender has its own limit, below the
-- shared one, so a single sender can no longer reach the shared cap:
--
--   per sender:  120 rows per minute, 1,000 per hour (a school class behind one
--                router stays below this)
--   all senders: 600 rows per minute, 6,000 per hour (storage backstop: at most
--                about 45 MB a day, against 500 MB on the Free plan)
--
-- The sender is the IP address in the cf-connecting-ip header. Cloudflare sets it
-- in front of Supabase and rejects a request that tries to send its own (tested
-- 2026-12-19: error 1000). The first part of x-forwarded-for can be faked by the
-- client, so it is only a fallback, and then its last part is used. IPv6 addresses
-- are grouped by /64, because one machine often holds a whole /64.
--
-- Privacy (App/CLAUDE.md: no personal data about children; decision in
-- docs/decisions.md, 2026-12-19): the IP address is never stored. Only a SHA-256
-- hash of the address plus a random salt is kept, in its own schema that the API
-- cannot reach. Counter rows are deleted after one hour, and the salt is replaced
-- every day (UTC), so an old hash can no longer be linked to an address. Nothing
-- of this reaches bronze, dbt or the dashboard.
--
-- Requests without the header (the simulator's direct connection writes
-- source = 'simulated' anyway) are not limited per sender.

create schema if not exists ratelimit;
revoke all on schema ratelimit from public, anon, authenticated;

create table if not exists ratelimit.daily_salt (
    day   date  primary key,
    salt  bytea not null
);

create table if not exists ratelimit.sender_minute (
    sender_hash  bytea       not null,
    minute       timestamptz not null,
    n            integer     not null,
    primary key (sender_hash, minute)
);

create index if not exists sender_minute_minute_idx on ratelimit.sender_minute (minute);

-- No policies: only the trigger function below (security definer) touches them.
alter table ratelimit.daily_salt enable row level security;
alter table ratelimit.sender_minute enable row level security;
revoke all on all tables in schema ratelimit from public, anon, authenticated;

create or replace function bronze.limit_real_inserts()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    headers      json;
    sender       text;
    today        date := (now() at time zone 'utc')::date;
    day_salt     bytea;
    v_hash       bytea;
    sender_min   integer;
    sender_hour  integer;
    per_minute   integer;
    per_hour     integer;
begin
    if new.source <> 'real' then
        return new;
    end if;

    -- 1. Per sender, first: a blocked row is not inserted, so it never counts
    --    towards the shared limit below.
    headers := nullif(current_setting('request.headers', true), '')::json;
    sender := coalesce(
        nullif(headers->>'cf-connecting-ip', ''),
        nullif(trim(split_part(headers->>'x-forwarded-for', ',', -1)), '')
    );

    if sender is not null then
        begin
            if family(sender::inet) = 6 then
                sender := host(network(set_masklen(sender::inet, 64)));
            end if;
        exception when others then
            null;  -- not a valid address: count the raw text as the sender
        end;

        delete from ratelimit.sender_minute where minute < now() - interval '1 hour';
        delete from ratelimit.daily_salt where day < today;
        insert into ratelimit.daily_salt (day, salt)
            values (today, extensions.gen_random_bytes(32))
            on conflict (day) do nothing;
        select salt into day_salt from ratelimit.daily_salt where day = today;

        v_hash := extensions.digest(day_salt || convert_to(sender, 'UTF8'), 'sha256');

        insert into ratelimit.sender_minute as s (sender_hash, minute, n)
            values (v_hash, date_trunc('minute', now()), 1)
            on conflict (sender_hash, minute) do update set n = s.n + 1
            returning s.n into sender_min;

        select coalesce(sum(n), 0) into sender_hour
        from ratelimit.sender_minute
        where sender_minute.sender_hash = v_hash
          and minute > now() - interval '1 hour';

        if sender_min > 120 or sender_hour > 1000 then
            raise exception 'Too many answers right now, try again later'
                using errcode = 'check_violation';
        end if;
    end if;

    -- 2. All senders together: storage backstop, as in 0004 but higher.
    select
        count(*) filter (where received_at > now() - interval '1 minute'),
        count(*)
    into per_minute, per_hour
    from bronze.answer_events
    where source = 'real'
      and received_at > now() - interval '1 hour';

    if per_minute >= 600 or per_hour >= 6000 then
        raise exception 'Too many answers right now, try again later'
            using errcode = 'check_violation';
    end if;

    return new;
end;
$$;

-- Only the trigger may run it: no direct calls through the Data API.
revoke all on function bronze.limit_real_inserts() from public, anon, authenticated;

-- 0004 was never applied to the live project (found 2026-12-19: no trigger), so
-- create the trigger here too. Safe to run again.
drop trigger if exists limit_real_inserts on bronze.answer_events;
create trigger limit_real_inserts
    before insert on bronze.answer_events
    for each row
    execute function bronze.limit_real_inserts();
