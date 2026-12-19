-- Fixes from the customer-account audit (2026-12-19).
--
-- 1. ledger_timeline joined every dispute of an entry, so an entry disputed a
--    second time (after the first was resolved) appeared twice in statements
--    and snapshots. It now carries only the latest dispute's resolution.
-- 2. A linked customer could read the merchant's private note and credit
--    limit about them straight from business_customers. Those two columns are
--    no longer readable by app users; merchant reads already go through
--    SECURITY DEFINER snapshots and commands.
-- 3. service_account_deletion_blockers lets delete-account refuse to close a
--    store while a linked customer still has a balance or an open dispute.
-- 4. export_my_data returns the caller's own data at once instead of an
--    unprocessed "data export" ticket.
-- 5. A second support message while a request of the same kind is still open
--    was dropped; it is now appended to that request.
-- 6. notification_preferences.by_workspace holds separate customer and
--    merchant switches; the push worker prefers them over the shared columns,
--    which older app versions keep writing.

begin;

-- 1 -------------------------------------------------------------------------
create index if not exists idx_disputes_entry_latest
  on public.disputes (entry_id, created_at desc, id desc);

create or replace view public.ledger_timeline
with (security_invoker = true) as
select
  le.id, le.business_id, le.business_customer_id, le.customer_id,
  le.entry_type, le.direction, le.amount, le.currency_code, le.description,
  le.occurred_at, le.due_date, le.external_reference,
  le.reversal_of_entry_id, le.client_request_id, le.source_device_id,
  le.created_by_user_id, le.created_at, les.confirmation_status,
  les.dispute_status, les.is_reversed, les.reversal_entry_id,
  le.category, le.payment_method, le.reference_number,
  le.bank_or_agent_name, le.attachment_url,
  latest.resolution_note as dispute_resolution_note,
  latest.resolved_at as dispute_resolved_at
from public.ledger_entries le
join public.ledger_entry_state les on les.entry_id = le.id
left join lateral (
  select ds.resolution_note, ds.resolved_at
  from public.disputes d
  join public.dispute_state ds on ds.dispute_id = d.id
  where d.entry_id = le.id
  order by d.created_at desc, d.id desc
  limit 1
) latest on true;

-- 2 -------------------------------------------------------------------------
revoke select on public.business_customers from authenticated;
grant select (id, business_id, customer_id, local_display_name, default_due_days,
  link_status, is_archived, created_by_user_id, created_at, updated_at)
  on public.business_customers to authenticated;

-- 3 -------------------------------------------------------------------------
create or replace function public.service_account_deletion_blockers(p_user_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with owned as (
    select b.id from public.businesses b
    where b.owner_user_id = p_user_id and b.status <> 'closed'
  )
  select pg_catalog.jsonb_build_object(
    'open_balances', (
      select pg_catalog.count(distinct bal.business_customer_id)
      from public.business_customer_balances bal
      join public.business_customers bc on bc.id = bal.business_customer_id
      where bal.business_id in (select id from owned)
        and bc.link_status = 'linked'
        and bal.current_balance <> 0),
    'open_disputes', (
      select pg_catalog.count(*)
      from public.disputes d
      join public.dispute_state ds on ds.dispute_id = d.id
      where d.business_id in (select id from owned)
        and ds.status in ('open', 'awaiting_merchant', 'awaiting_customer', 'escalated'))
  );
$$;
revoke all on function public.service_account_deletion_blockers(uuid) from public, anon, authenticated;
grant execute on function public.service_account_deletion_blockers(uuid) to service_role;

-- 4 -------------------------------------------------------------------------
create or replace function public.export_my_data()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_customer uuid;
  v_result jsonb;
begin
  if v_user is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  select c.id into v_customer from public.customers c where c.user_id = v_user;

  select pg_catalog.jsonb_build_object(
    'format', 'muthbat-personal-data-v1',
    'exported_at', pg_catalog.now(),
    'profile', (
      select pg_catalog.jsonb_build_object(
        'display_name', p.display_name, 'city', p.city,
        'customer_display_name', p.customer_display_name,
        'customer_city', p.customer_city, 'preferred_language', p.preferred_language,
        'created_at', p.created_at)
      from public.profiles p where p.id = v_user),
    'owned_businesses', coalesce((
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
        'name', b.name, 'business_type', b.business_type, 'city', b.city,
        'currency_code', b.currency_code, 'status', b.status, 'created_at', b.created_at)
        order by b.created_at)
      from public.businesses b where b.owner_user_id = v_user), '[]'::jsonb),
    'linked_shops', coalesce((
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
        'shop', b.name, 'currency_code', bal.currency_code,
        'current_balance', bal.current_balance, 'entry_count', bal.entry_count,
        'last_entry_at', bal.last_entry_at)
        order by b.name, bal.currency_code)
      from public.business_customers bc
      join public.businesses b on b.id = bc.business_id
      join public.business_customer_balances bal on bal.business_customer_id = bc.id
      where bc.customer_id = v_customer and bc.link_status = 'linked'), '[]'::jsonb),
    'entries', coalesce((
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
        'shop', b.name, 'entry_type', t.entry_type, 'direction', t.direction,
        'amount', t.amount, 'currency_code', t.currency_code,
        'description', t.description, 'occurred_at', t.occurred_at,
        'due_date', t.due_date, 'confirmation_status', t.confirmation_status,
        'dispute_status', t.dispute_status, 'is_reversed', t.is_reversed)
        order by t.occurred_at, t.id)
      from (
        select t.* from public.ledger_timeline t
        join public.business_customers bc on bc.id = t.business_customer_id
        where bc.customer_id = v_customer and bc.link_status = 'linked'
        order by t.occurred_at desc, t.id desc
        limit 20000
      ) t
      join public.businesses b on b.id = t.business_id), '[]'::jsonb),
    'disputes', coalesce((
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
        'shop', b.name, 'reason', d.reason, 'description', d.description,
        'status', ds.status, 'resolution_note', ds.resolution_note,
        'created_at', d.created_at, 'resolved_at', ds.resolved_at,
        'messages', coalesce((
          select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'from', case when m.sender_user_id = v_user then 'me' else 'shop' end,
            'message', m.message, 'created_at', m.created_at) order by m.created_at)
          from public.dispute_messages m where m.dispute_id = d.id), '[]'::jsonb))
        order by d.created_at)
      from public.disputes d
      join public.businesses b on b.id = d.business_id
      left join public.dispute_state ds on ds.dispute_id = d.id
      where d.opened_by_user_id = v_user), '[]'::jsonb),
    'shop_requests', coalesce((
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
        'shop', b.name, 'subject', r.subject, 'status', r.status,
        'created_at', r.created_at,
        'messages', coalesce((
          select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'from', case when m.sender_user_id = v_user then 'me' else 'shop' end,
            'body', m.body, 'created_at', m.created_at) order by m.created_at)
          from public.shop_request_messages m where m.request_id = r.id), '[]'::jsonb))
        order by r.created_at)
      from public.shop_requests r
      join public.businesses b on b.id = r.business_id
      where r.customer_user_id = v_user), '[]'::jsonb),
    'support_requests', coalesce((
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
        'kind', s.kind, 'status', s.status, 'message', s.message,
        'response', s.response, 'created_at', s.created_at) order by s.created_at)
      from public.account_service_requests s where s.user_id = v_user), '[]'::jsonb),
    'notification_preferences', (
      select pg_catalog.to_jsonb(np) - 'user_id'
      from public.notification_preferences np where np.user_id = v_user)
  ) into v_result;
  return v_result;
end;
$$;
revoke all on function public.export_my_data() from public, anon;
grant execute on function public.export_my_data() to authenticated;

-- 5 -------------------------------------------------------------------------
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
      if pg_catalog.char_length(v_combined) > 2000 then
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

-- 6 -------------------------------------------------------------------------
alter table public.notification_preferences
  add column if not exists by_workspace jsonb not null default '{}'::jsonb;
alter table public.notification_preferences
  drop constraint if exists notification_preferences_by_workspace_check;
alter table public.notification_preferences
  add constraint notification_preferences_by_workspace_check
  check (pg_catalog.jsonb_typeof(by_workspace) = 'object'
     and (by_workspace - 'customer' - 'merchant') = '{}'::jsonb);

commit;
