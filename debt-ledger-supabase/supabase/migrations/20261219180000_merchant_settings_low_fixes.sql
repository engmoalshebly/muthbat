-- Low-severity fixes from the merchant settings audit (2026-12-19).
--
-- 1. New messages in a customer request reached an open chat only by its
--    12-second poll: the chat subscribes to inserts, but the table was never
--    published to realtime. Reads stay limited by the table's RLS.
-- 2. The late-dispute alert («مهلة الاعتراض») went to the owner only; the
--    store's active admins, who answer disputes too, now get it as well.

begin;

-- 1 -------------------------------------------------------------------------
do $pub$
begin
  if not exists (select 1 from pg_publication_tables
                 where pubname='supabase_realtime' and schemaname='public' and tablename='shop_request_messages') then
    alter publication supabase_realtime add table public.shop_request_messages;
  end if;
end $pub$;

-- 2 -------------------------------------------------------------------------
create or replace function public.service_dispatch_automation(p_run_id uuid, p_user_id uuid, p_type notification_type, p_title text, p_body text, p_entity_type text, p_entity_id uuid, p_data jsonb, p_push boolean)
returns void
language plpgsql
security definer
set search_path to ''
as $function$
declare r public.automation_runs; a public.automation_rules; v_owner uuid;
begin
 select * into r from public.automation_runs where id=p_run_id for update;
 if not found then raise exception 'run_not_found'; end if;
 if coalesce((r.result->>'dispatched')::boolean,false) then
  update public.automation_runs set status='succeeded' where id=r.id;
  return;
 end if;
 select * into a from public.automation_rules where id=r.rule_id;
 select owner_user_id into v_owner from public.businesses where id=a.business_id;
 if r.business_customer_id is not null then
  -- The in-app notification is the delivery; a row nobody would ever send
  -- is not kept as 'queued'.
  insert into public.reminders(business_id,business_customer_id,sent_by_user_id,channel,message_snapshot,status,sent_at)
  values(a.business_id,r.business_customer_id,v_owner,a.channel,left(p_body,1000),
    case when p_user_id is not null then 'sent' else 'failed' end::public.reminder_status,
    case when p_user_id is not null then now() end);
 end if;
 if p_user_id is not null then
  perform private.enqueue_notification(p_user_id,p_type,p_title,p_body,p_entity_type,p_entity_id,
   p_data || jsonb_build_object('push',p_push,'automation_run_id',p_run_id));
 end if;
 -- A late-dispute alert is for the team that answers disputes: the store's
 -- active admins get it too, not the owner alone.
 if p_entity_type='dispute' and r.business_customer_id is null then
  perform private.enqueue_notification(m.user_id,p_type,p_title,p_body,p_entity_type,p_entity_id,
   p_data || jsonb_build_object('push',p_push,'automation_run_id',p_run_id))
  from public.business_members m
  where m.business_id=a.business_id and m.status='active' and m.role='admin'
    and m.user_id is distinct from p_user_id;
 end if;
 update public.automation_runs set status='succeeded',completed_at=now(),result=jsonb_build_object('dispatched',true,'enqueued',p_user_id is not null) where id=r.id;
end $function$;

commit;
