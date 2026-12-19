-- Bot hardening (load review 2026-12-19). Replaces bronze.limit_real_inserts from 0005
-- with two changes; the limits themselves are unchanged.
--
-- 1. IPv6 senders are grouped per /48 instead of per /64. One machine can easily hold
--    a /48 (65,536 /64 networks) and would otherwise count as that many senders and
--    use up the shared limit alone. A /48 is usually one customer or one site, much
--    like one IPv4 address behind a router.
-- 2. A limit hit now answers HTTP 429 instead of 400. PostgREST turns SQLSTATE PT429
--    into status 429, so the game can tell "try later" from "bad row" and keeps the
--    answer in its offline queue instead of dropping it.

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
                sender := host(network(set_masklen(sender::inet, 48)));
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
                using errcode = 'PT429';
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
            using errcode = 'PT429';
    end if;

    return new;
end;
$$;
