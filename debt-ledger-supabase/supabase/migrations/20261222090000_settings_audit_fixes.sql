-- Fixes from the settings review (2026-12-22).
--
-- 1. Support requests were stored but nobody was told and there was no way to
--    answer: a support team list, a notification to it for every new message,
--    and an inbox with replies that reach the person as a notification.
-- 2. An open request took 2000 characters in total, then refused the person
--    until the team answered. Each message is still up to 2000, the whole
--    request up to 8000.
-- 3. «بعد الاستحقاق» with 0 days repeated the due-day reminder on the same day.
--    Every rule except the due-day one needs at least one day.
-- 4. The late-dispute alert of a store admin landed in the customer workspace.

begin;

-- 1 -------------------------------------------------------------------------
create table private.support_team (
  user_id uuid primary key references auth.users(id) on delete cascade,
  added_at timestamptz not null default now()
);
revoke all on private.support_team from public, anon, authenticated;

create function private.is_support_agent(p_user_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from private.support_team t
    join public.profiles p on p.id = t.user_id
    where t.user_id = p_user_id and p.status <> 'closed');
$$;
revoke all on function private.is_support_agent(uuid) from public, anon, authenticated;

-- Where the person will look for a notice that belongs to no workspace.
create function private.home_workspace(p_user_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select case when exists (
      select 1 from public.businesses b where b.owner_user_id = p_user_id and b.status = 'active')
    or exists (
      select 1 from public.business_members m where m.user_id = p_user_id and m.status = 'active')
    then 'merchant' else 'customer' end;
$$;
revoke all on function private.home_workspace(uuid) from public, anon, authenticated;

create function private.notify_support_team()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  -- Closing an account blanks the message; only words from the person count.
  if new.status not in ('pending', 'in_progress') then return new; end if;
  if tg_op = 'UPDATE' and new.message is not distinct from old.message then return new; end if;
  -- The text stays in the inbox: notifications also show on a locked phone.
  perform private.enqueue_notification(
    t.user_id, 'system',
    case when tg_op = 'INSERT' then 'طلب دعم جديد' else 'رسالة جديدة في طلب دعم' end,
    'افتح «صندوق الدعم» لقراءة الرسالة والرد عليها.',
    'support_inbox', new.id,
    pg_catalog.jsonb_build_object('workspace', private.home_workspace(t.user_id)))
  from private.support_team t
  where private.is_support_agent(t.user_id);
  return new;
end;
$$;
revoke all on function private.notify_support_team() from public, anon, authenticated;
create trigger trg_account_service_requests_notify_team
  after insert or update of message on public.account_service_requests
  for each row execute function private.notify_support_team();

create function public.is_support_agent()
returns boolean language sql stable security definer set search_path = '' as $$
  select private.is_support_agent((select auth.uid()));
$$;

create function public.support_inbox(p_closed boolean default false)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_support_agent((select auth.uid())) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  return coalesce((
    select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
      'id', r.id, 'kind', r.kind, 'status', r.status, 'message', r.message,
      'response', r.response, 'created_at', r.created_at, 'handled_at', r.handled_at,
      'person_name', coalesce(r.display_name, r.customer_display_name),
      'person_phone', r.phone) order by r.sort_at)
    from (
      select s.*, p.display_name, p.customer_display_name, u.phone,
        -- Open: longest waiting first. Closed: latest first.
        case when coalesce(p_closed, false)
          then -extract(epoch from s.updated_at) else extract(epoch from s.created_at) end as sort_at
      from public.account_service_requests s
      left join public.profiles p on p.id = s.user_id
      left join auth.users u on u.id = s.user_id
      where (s.status in ('completed', 'cancelled')) = coalesce(p_closed, false)
      order by sort_at limit 100
    ) r), '[]'::jsonb);
end;
$$;

create function public.support_answer(p_request_id uuid, p_response text, p_close boolean default true)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_request public.account_service_requests;
  v_text text := pg_catalog.btrim(coalesce(p_response, ''));
  v_response text;
begin
  if not private.is_support_agent((select auth.uid())) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  select * into v_request from public.account_service_requests where id = p_request_id for update;
  if not found then raise exception 'Request not found' using errcode = 'P0002'; end if;
  if v_request.status not in ('pending', 'in_progress') then
    raise exception 'Request is already closed' using errcode = '55000';
  end if;
  if v_text = '' then
    -- An answered request can be closed without another reply, also when its
    -- replies already fill the space.
    if not coalesce(p_close, true) or coalesce(v_request.response, '') = '' then
      raise exception 'Response is required' using errcode = '22023';
    end if;
    update public.account_service_requests
       set status = 'completed', handled_at = pg_catalog.now()
     where id = p_request_id;
    return;
  end if;
  v_response := case when coalesce(v_request.response, '') = '' then v_text
    else v_request.response || E'\n\n' || v_text end;
  if pg_catalog.char_length(v_response) > 4000 then
    raise exception 'Response is too long' using errcode = '22023';
  end if;
  update public.account_service_requests
     set response = v_response, handled_at = pg_catalog.now(),
         status = case when coalesce(p_close, true) then 'completed' else 'in_progress' end
   where id = p_request_id;
  perform private.enqueue_notification(
    v_request.user_id, 'system', 'رد فريق الدعم على طلبك',
    'افتح «طلبات الدعم» لقراءة الرد.', 'support_request', v_request.id,
    pg_catalog.jsonb_build_object('workspace', private.home_workspace(v_request.user_id)));
end;
$$;

-- Who answers support. Run by the operator only.
create function public.service_set_support_agent(p_phone text, p_active boolean default true)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_user uuid;
begin
  select u.id into v_user from auth.users u
   where u.phone = pg_catalog.regexp_replace(coalesce(p_phone, ''), '\D', '', 'g')
     and u.phone <> '' and u.deleted_at is null;
  if v_user is null then raise exception 'Account not found' using errcode = 'P0002'; end if;
  if p_active then
    insert into private.support_team(user_id) values (v_user) on conflict (user_id) do nothing;
  else
    delete from private.support_team where user_id = v_user;
  end if;
  return p_active;
end;
$$;

revoke all on function public.is_support_agent() from public, anon;
revoke all on function public.support_inbox(boolean) from public, anon;
revoke all on function public.support_answer(uuid, text, boolean) from public, anon;
revoke all on function public.service_set_support_agent(text, boolean) from public, anon, authenticated;
grant execute on function public.is_support_agent() to authenticated;
grant execute on function public.support_inbox(boolean) to authenticated;
grant execute on function public.support_answer(uuid, text, boolean) to authenticated;
grant execute on function public.service_set_support_agent(text, boolean) to service_role;

-- 2 -------------------------------------------------------------------------
alter table public.account_service_requests
  drop constraint if exists account_service_requests_message_check;
alter table public.account_service_requests
  add constraint account_service_requests_message_check check (char_length(message) <= 8000);

create or replace function private.command_request_account_service(p_kind text, p_message text default '')
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_id uuid;
  v_existing text;
  v_text text := pg_catalog.btrim(coalesce(p_message, ''));
  v_combined text;
begin
  if v_user is null then raise exception 'Authentication required' using errcode = '42501'; end if;
  if p_kind is null or p_kind not in ('support', 'data_export', 'account_deletion') then
    raise exception 'Invalid request kind' using errcode = '22023';
  end if;
  if pg_catalog.char_length(v_text) > 2000 then
    raise exception 'Message exceeds 2000 characters' using errcode = '22023';
  end if;
  -- Serialize retries and clicks across devices without duplicating requests.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_user::text || '/account-service', 0));
  select id, message into v_id, v_existing from public.account_service_requests
  where user_id = v_user and kind = p_kind and status in ('pending', 'in_progress');
  if v_id is not null then
    -- The same text again is a retry; anything new joins the open request.
    if v_text <> '' and pg_catalog.strpos(v_existing, v_text) = 0 then
      v_combined := case when v_existing = '' then v_text
        else v_existing || E'\n\n— ' ||
          pg_catalog.to_char(pg_catalog.now() at time zone 'UTC', 'YYYY-MM-DD HH24:MI') ||
          E' UTC —\n' || v_text end;
      if pg_catalog.char_length(v_combined) > 8000 then
        raise exception 'Open request message limit reached' using errcode = '22023';
      end if;
      update public.account_service_requests set message = v_combined where id = v_id;
    end if;
    return v_id;
  end if;
  if (select count(*) from public.account_service_requests
      where user_id = v_user and created_at > pg_catalog.now() - interval '1 day') >= 10 then
    raise exception 'Daily request limit reached' using errcode = '54000';
  end if;
  insert into public.account_service_requests(user_id, kind, message)
  values (v_user, p_kind, v_text) returning id into v_id;
  return v_id;
end;
$$;

-- 3 -------------------------------------------------------------------------
update public.automation_rules
   set offset_days = greatest(abs(offset_days), 1)
 where trigger_type <> 'on_due' and offset_days < 1;
alter table public.automation_rules
  add constraint automation_rules_days_check check (trigger_type = 'on_due' or offset_days >= 1);

-- 4 -------------------------------------------------------------------------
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
   p_data || jsonb_build_object('workspace','merchant','push',p_push,'automation_run_id',p_run_id))
  from public.business_members m
  where m.business_id=a.business_id and m.status='active' and m.role='admin'
    and m.user_id is distinct from p_user_id;
 end if;
 update public.automation_runs set status='succeeded',completed_at=now(),result=jsonb_build_object('dispatched',true,'enqueued',p_user_id is not null) where id=r.id;
end $function$;

notify pgrst, 'reload schema';
commit;
