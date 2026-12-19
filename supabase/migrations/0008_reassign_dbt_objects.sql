-- Give silver and gold back to the role pipeline.
-- 0006 made pipeline the owner, but the nightly runs between 0006 and the switch of
-- the GitHub secrets still logged in as postgres, and dbt recreated 14 tables and views
-- with postgres as owner. The first run as pipeline then failed with
-- "must be owner of table dim_error_type". From now on CI logs in as pipeline, so the
-- objects it creates stay owned by pipeline.

do $$
declare
    r record;
begin
    for r in
        select n.nspname, c.relname, c.relkind
        from pg_class c
        join pg_namespace n on n.oid = c.relnamespace
        where n.nspname in ('silver', 'gold')
          and c.relkind in ('r', 'v', 'm', 'p')
          and pg_get_userbyid(c.relowner) <> 'pipeline'
    loop
        execute format(
            'alter %s %I.%I owner to pipeline',
            case r.relkind when 'v' then 'view' when 'm' then 'materialized view' else 'table' end,
            r.nspname, r.relname
        );
    end loop;
end
$$;
