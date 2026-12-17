-- Recovered on 2026-12-17 from the staging project's migration history
-- (supabase_migrations.schema_migrations). It was applied to staging on
-- 2026-10-25 but never committed to this repository.

-- Store reply audience before the existing enrichment trigger runs.
create function private.capture_notification_audience() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.data->>'workspace' in ('customer','merchant') then
  new.data:=new.data||jsonb_build_object('_event_workspace',new.data->>'workspace');
 end if;
 return new;
end $$;
revoke all on function private.capture_notification_audience() from public,anon,authenticated;
create trigger aa_notification_audience before insert on public.notifications for each row execute function private.capture_notification_audience();
-- Event audience wins over the recipient's other roles. A single authenticated
-- identity can own a store AND be a customer of that same or another store.
create function private.notification_event_workspace(p_type public.notification_type,p_data jsonb,p_title text)
returns text language sql immutable set search_path='' as $$
 select case
 when p_type in ('ledger_created','dispute_resolved','payment_due','reminder') then 'customer'
 when p_type in ('ledger_confirmed','ledger_disputed') then 'merchant'
 when p_type='link_request' then case when p_title like 'تم %' then 'merchant' else 'customer' end
 else case when p_data->>'_event_workspace' in ('customer','merchant') then p_data->>'_event_workspace' when p_data->>'workspace' in ('customer','merchant') then p_data->>'workspace' else 'merchant' end
 end
$$;
revoke all on function private.notification_event_workspace(public.notification_type,jsonb,text) from public,anon,authenticated;
create function private.fix_notification_event_workspace() returns trigger language plpgsql security definer set search_path='' as $$
begin
 new.data:=(coalesce(new.data,'{}'::jsonb)||jsonb_build_object('workspace',private.notification_event_workspace(new.type,new.data,new.title)))-'_event_workspace';
 return new;
end $$;
revoke all on function private.fix_notification_event_workspace() from public,anon,authenticated;
-- Runs after enrich_notification_workspace in alphabetical trigger order.
create trigger zz_notification_event_workspace before insert on public.notifications
for each row execute function private.fix_notification_event_workspace();
do $migration$
declare definition text;
begin
 select pg_get_functiondef('private.command_add_dispute_message(uuid,text,uuid,text)'::regprocedure) into definition;
 if position('''dispute'',p_dispute_id,''{}''::jsonb' in definition)=0 then raise exception 'Unexpected dispute notification contract'; end if;
 definition:=replace(definition,'''dispute'',p_dispute_id,''{}''::jsonb','''dispute'',p_dispute_id,jsonb_build_object(''workspace'',case when v_is_customer then ''merchant'' else ''customer'' end)');
 execute definition;
end $migration$;
update public.notifications set data=coalesce(data,'{}'::jsonb)||jsonb_build_object('workspace',private.notification_event_workspace(type,data,title))
where data->>'workspace' is distinct from private.notification_event_workspace(type,data,title);
notify pgrst,'reload schema';
