-- Medium-severity fixes from the merchant settings audit (2026-12-19).
--
-- 1. Manual journals could only be posted in the store's base currency, even
--    from the USD trial-balance tab. post_manual_journal takes an optional
--    p_currency_code (a currency the store allows); without it the base
--    currency is used as before.
-- 2. Automatic reminders left a `reminders` row in 'queued' forever: nothing
--    sends that table. A row now records what happened: 'sent' when the
--    in-app notification was queued for a linked customer. (The function no
--    longer creates reminders for customers who have not linked an account.)
-- 3. New customer messages in shop requests notified the owner only; admins,
--    who can read and answer requests, now hear about them too.
-- 4. When an owner deleted their account the store was closed but its other
--    members stayed active and kept reading its customers and balances.
--    Closing the store now removes its whole team; stores closed earlier
--    are cleaned up below.

begin;

-- 1 -------------------------------------------------------------------------
drop function if exists public.post_manual_journal(uuid,date,text,jsonb,text,uuid);

create or replace function private.command_post_manual_journal(
  p_business_id uuid, p_entry_date date, p_description text, p_lines jsonb,
  p_source_reference text, p_client_request_id uuid, p_currency_code text)
returns uuid
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_journal uuid;
  v_line jsonb;
  v_line_number smallint:=0;
  v_account uuid;
  v_debit numeric;
  v_credit numeric;
  v_request_id uuid:=coalesce(p_client_request_id,gen_random_uuid());
  v_currency text:=nullif(upper(btrim(coalesce(p_currency_code,''))),'');
begin
  perform pg_advisory_xact_lock(hashtextextended(v_request_id::text,0));
  if not private.is_business_member(p_business_id,array['owner','admin','accountant']::public.business_role[]) then
    raise exception 'Not authorized' using errcode='42501';
  end if;
  select result_entity_id into v_journal from public.command_receipts
   where idempotency_key=v_request_id and command_type='post_manual_journal';
  if found then return v_journal; end if;
  if jsonb_typeof(p_lines)<>'array' or jsonb_array_length(p_lines)<2 then
    raise exception 'Manual journal requires at least two lines';
  end if;
  if v_currency is not null and not private.business_allows_currency(p_business_id, v_currency) then
    raise exception 'Currency not allowed for this business' using errcode='22023';
  end if;
  perform private.assert_posting_period_open(p_business_id,p_entry_date);
  insert into public.journal_entries(business_id,source_type,source_reference,entry_date,description,posted_by_user_id,currency_code)
    values(p_business_id,'manual_adjustment',p_source_reference,p_entry_date,trim(p_description),(select auth.uid()),v_currency) returning id into v_journal;
  for v_line in select value from jsonb_array_elements(p_lines) loop
    v_line_number:=v_line_number+1;
    v_account:=(v_line->>'account_id')::uuid;
    v_debit:=coalesce((v_line->>'debit_amount')::numeric,0);
    v_credit:=coalesce((v_line->>'credit_amount')::numeric,0);
    if not exists(select 1 from public.chart_of_accounts where id=v_account and business_id=p_business_id and allows_manual_posting and status='active') then
      raise exception 'Manual posting is not allowed to account %',v_account;
    end if;
    insert into public.journal_entry_lines(journal_entry_id,line_number,account_id,description,debit_amount,credit_amount)
      values(v_journal,v_line_number,v_account,nullif(trim(v_line->>'description'),''),v_debit,v_credit);
  end loop;
  insert into public.command_receipts(idempotency_key,user_id,command_type,status,result_entity_id,result)
  values(v_request_id,(select auth.uid()),'post_manual_journal','accepted',v_journal,jsonb_build_object('journal_entry_id',v_journal))
  on conflict(idempotency_key) do nothing;
  return v_journal;
end;
$function$;
revoke all on function private.command_post_manual_journal(uuid,date,text,jsonb,text,uuid,text) from public, anon, authenticated;

-- The 6-argument version now posts through the 7-argument one.
create or replace function private.command_post_manual_journal(
  p_business_id uuid, p_entry_date date, p_description text, p_lines jsonb,
  p_source_reference text default null, p_client_request_id uuid default null)
returns uuid
language sql
security definer
set search_path to ''
as $$ select private.command_post_manual_journal(p_business_id,p_entry_date,p_description,p_lines,p_source_reference,p_client_request_id,null::text) $$;

create function public.post_manual_journal(
  p_business_id uuid, p_entry_date date, p_description text, p_lines jsonb,
  p_source_reference text default null, p_client_request_id uuid default null,
  p_currency_code text default null)
returns uuid
language sql
set search_path to ''
as $$ select private.command_post_manual_journal(p_business_id,p_entry_date,p_description,p_lines,p_source_reference,p_client_request_id,p_currency_code) $$;
revoke all on function public.post_manual_journal(uuid,date,text,jsonb,text,uuid,text) from public, anon;
grant execute on function public.post_manual_journal(uuid,date,text,jsonb,text,uuid,text) to authenticated, service_role;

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
 update public.automation_runs set status='succeeded',completed_at=now(),result=jsonb_build_object('dispatched',true,'enqueued',p_user_id is not null) where id=r.id;
end $function$;

update public.reminders r
   set status = case when bc.link_status = 'linked' then 'sent' else 'failed' end::public.reminder_status,
       sent_at = case when bc.link_status = 'linked' then coalesce(r.sent_at, r.created_at) end
  from public.business_customers bc
 where bc.id = r.business_customer_id and r.status = 'queued';

-- 3 -------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.command_shop_message(p_request_id uuid, p_message_id uuid, p_workspace text, p_body text, p_business_customer_id uuid DEFAULT NULL::uuid, p_status text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_request public.shop_requests%rowtype; v_existing public.shop_request_messages%rowtype;
 v_bc public.business_customers%rowtype; v_target uuid;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='42501'; end if;
 if p_request_id is null or p_message_id is null or p_workspace is null or p_workspace not in ('customer','merchant')
   or p_body is null or char_length(btrim(p_body)) not between 1 and 2000 then
   raise exception 'Invalid message' using errcode='22023'; end if;
 -- Serializes creation and retries for a thread without guessing recipients.
 perform pg_advisory_xact_lock(hashtextextended(p_request_id::text,0));
 select * into v_request from public.shop_requests where id=p_request_id for update;
 if not found then
   if p_workspace<>'customer' or p_business_customer_id is null or p_status is not null
     or not private.can_customer_access_business_customer(p_business_customer_id) then
     raise exception 'Not authorized' using errcode='42501'; end if;
   select * into strict v_bc from public.business_customers where id=p_business_customer_id;
   insert into public.shop_requests(id,business_customer_id,business_id,customer_user_id,subject)
   values(p_request_id,v_bc.id,v_bc.business_id,auth.uid(),left(btrim(p_body),120)) returning * into v_request;
 end if;
 if p_business_customer_id is not null and p_business_customer_id<>v_request.business_customer_id then
   raise exception 'Request scope mismatch' using errcode='22023'; end if;
 if p_workspace='customer' then
   if v_request.customer_user_id<>auth.uid() or not private.can_customer_access_business_customer(v_request.business_customer_id) then
     raise exception 'Not authorized' using errcode='42501'; end if;
 else
   if not private.is_business_member(v_request.business_id,array['owner','admin']::public.business_role[]) then
     raise exception 'Not authorized' using errcode='42501'; end if;
 end if;
 select * into v_existing from public.shop_request_messages where id=p_message_id;
 if found then
   if v_existing.request_id<>p_request_id or v_existing.sender_user_id<>auth.uid()
     or v_existing.sender_workspace<>p_workspace or v_existing.body<>btrim(p_body)
     or v_existing.status_event is distinct from p_status then
     raise exception 'Message identifier conflict' using errcode='22023'; end if;
   return p_request_id;
 end if;
 if p_status is not null then
   if not ((p_workspace='customer' and p_status='cancelled' and v_request.status='pending')
     or (p_workspace='merchant' and v_request.status='pending' and p_status in ('accepted','declined'))
     or (p_workspace='merchant' and v_request.status='accepted' and p_status='completed')) then
     raise exception 'Invalid request transition' using errcode='22023'; end if;
 end if;
 if (select count(*) from public.shop_request_messages where request_id=p_request_id and sender_user_id=auth.uid()
   and created_at>now()-interval '1 minute')>=20 then
   raise exception 'Too many messages; retry later' using errcode='54000'; end if;
 insert into public.shop_request_messages(id,request_id,sender_user_id,sender_workspace,body,status_event)
 values(p_message_id,p_request_id,auth.uid(),p_workspace,btrim(p_body),p_status);
 update public.shop_requests set status=coalesce(p_status,status),updated_at=now() where id=p_request_id;
 if p_workspace='customer' then
   -- Everyone who can answer the request hears about it: the owner and the
   -- store's active admins, not the owner alone.
   for v_target in
     select b.owner_user_id from public.businesses b where b.id=v_request.business_id
     union
     select m.user_id from public.business_members m
      where m.business_id=v_request.business_id and m.status='active' and m.role in ('owner','admin')
   loop
     perform private.enqueue_notification(v_target,'system','رسالة جديدة في طلب المحل','لديك تحديث في طلبك أو مراسلات المحل.',
       'shop_request',p_request_id,jsonb_build_object('workspace','merchant',
       'business_id',v_request.business_id,'business_customer_id',v_request.business_customer_id));
   end loop;
 else
   v_target:=v_request.customer_user_id;
   perform private.enqueue_notification(v_target,'system','رسالة جديدة في طلب المحل','لديك تحديث في طلبك أو مراسلات المحل.',
     'shop_request',p_request_id,jsonb_build_object('workspace','customer',
     'business_id',v_request.business_id,'business_customer_id',v_request.business_customer_id));
 end if;
 return p_request_id;
end $function$;

-- 4 -------------------------------------------------------------------------
create or replace function public.service_close_user_account(p_user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_businesses integer := 0;
  v_links integer := 0;
  v_customer_id uuid;
begin
  if p_user_id is null then
    raise exception 'user id is required' using errcode = '22023';
  end if;

  -- Serialise concurrent requests for the same account.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('account-deletion:' || p_user_id::text, 0));

  if exists (select 1 from private.account_deletions where user_id = p_user_id) then
    return pg_catalog.jsonb_build_object('status', 'already_closed');
  end if;
  if not exists (select 1 from public.profiles where id = p_user_id) then
    raise exception 'account not found' using errcode = 'P0002';
  end if;

  update public.businesses
     set status = 'closed', contact_phone_display = null, address = null, logo_path = null
   where owner_user_id = p_user_id and status <> 'closed';
  get diagnostics v_businesses = row_count;

  update public.business_members
     set status = 'removed'
   where user_id = p_user_id and status <> 'removed';

  -- A closed store keeps no team: membership alone still let its staff read
  -- the store's customers, phones and balances after the owner left.
  update public.business_members m
     set status = 'removed'
    from public.businesses b
   where m.business_id = b.id and b.owner_user_id = p_user_id
     and b.status = 'closed' and m.status <> 'removed';

  select id into v_customer_id from public.customers where user_id = p_user_id;
  if v_customer_id is not null then
    update public.customer_link_requests r
       set status = 'cancelled'
      from public.business_customers bc
     where r.business_customer_id = bc.id and bc.customer_id = v_customer_id
       and r.status = 'pending';

    update public.business_customers
       set link_status = 'unlinked'
     where customer_id = v_customer_id and link_status in ('linked', 'pending');
    get diagnostics v_links = row_count;

    update public.customers set user_id = null where id = v_customer_id;

    if exists (select 1 from public.business_customers where customer_id = v_customer_id) then
      -- A store still keeps this customer in its own books: keep the store's
      -- contact entry but drop the person's proof of ownership.
      update private.customer_contacts set verified_at = null where customer_id = v_customer_id;
    else
      delete from private.customer_contacts where customer_id = v_customer_id;
      update public.customers set status = 'closed' where id = v_customer_id;
    end if;
  end if;

  delete from public.device_push_tokens where user_id = p_user_id;
  delete from public.notifications where user_id = p_user_id;
  delete from public.notification_preferences where user_id = p_user_id;
  delete from public.sync_checkpoints where user_id = p_user_id;
  delete from public.upload_sessions where user_id = p_user_id;
  delete from public.device_installations where user_id = p_user_id;
  delete from private.customer_read_snapshots where user_id = p_user_id;
  delete from private.merchant_sync_entry_acks where user_id = p_user_id;
  delete from private.merchant_sync_devices where user_id = p_user_id;
  delete from private.merchant_sync_snapshots where user_id = p_user_id;
  delete from private.local_notebook_contact_preparations where user_id = p_user_id;

  -- Support and export requests hold the person's own words; keep only the
  -- fact that they existed, and close any that were still open.
  update public.account_service_requests
     set message = '',
         response = null,
         status = case when status in ('pending', 'in_progress') then 'cancelled' else status end,
         handled_at = coalesce(handled_at, pg_catalog.now())
   where user_id = p_user_id;

  update public.profiles
     set display_name = 'حساب محذوف', avatar_path = null, city = null, status = 'closed',
         customer_display_name = null, customer_city = null
   where id = p_user_id;

  insert into private.account_deletions (user_id, closed_business_count, unlinked_customer_count)
  values (p_user_id, v_businesses, v_links);

  return pg_catalog.jsonb_build_object(
    'status', 'closed',
    'closed_businesses', v_businesses,
    'unlinked_stores', v_links
  );
end;
$$;

revoke all on function public.service_close_user_account(uuid) from public, anon, authenticated;
grant execute on function public.service_close_user_account(uuid) to service_role;

update public.business_members m
   set status = 'removed'
  from public.businesses b
  join private.account_deletions d on d.user_id = b.owner_user_id
 where m.business_id = b.id and b.status = 'closed' and m.status <> 'removed';

commit;
