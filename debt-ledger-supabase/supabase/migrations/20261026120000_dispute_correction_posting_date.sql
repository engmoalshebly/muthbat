-- Recovered on 2026-12-17 from the staging project's migration history
-- (supabase_migrations.schema_migrations). It was applied to staging on
-- 2026-10-26 but never committed to this repository.

-- Future dispute corrections post at decision time; historical rows remain immutable.

begin;

do $posting_date$

declare v_definition text;

begin

  v_definition := pg_get_functiondef('private.command_resolve_dispute(uuid,public.dispute_current_status,text,numeric,uuid)'::regprocedure);

  if position('v_entry.id::text,v_entry.occurred_at' in v_definition)>0 then

    v_definition := replace(v_definition,'v_entry.id::text,v_entry.occurred_at','v_entry.id::text,now()');

    execute v_definition;

  elsif position('v_entry.id::text,now()' in v_definition)=0 then

    raise exception 'Unexpected dispute correction function; review before changing posting dates';

  end if;

end;

$posting_date$;

notify pgrst, 'reload schema';

commit;
