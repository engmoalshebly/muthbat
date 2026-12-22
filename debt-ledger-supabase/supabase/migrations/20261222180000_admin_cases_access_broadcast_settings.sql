-- Platform admin, phase 3: escalated disputes and reports, temporary read
-- access to one store, broadcast messages, and subscription settings.
--
-- Nothing here writes to a ledger. An escalation has its own row instead of
-- using dispute_state = 'escalated': people escalate mostly after a decision,
-- and a new message in the dispute would overwrite that status.
begin;

-- ---------- Escalations and reports ----------
create table private.platform_cases (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('escalation', 'report')),
  opened_by uuid not null references auth.users(id) on delete restrict,
  opener_workspace text not null check (opener_workspace in ('customer', 'merchant')),
  business_id uuid not null references public.businesses(id) on delete cascade,
  dispute_id uuid references public.disputes(id) on delete cascade,
  -- Set when a store reports a customer; otherwise a report is about the store.
  reported_user_id uuid references auth.users(id) on delete restrict,
  reason text check (reason in ('fake_debt', 'harassment', 'impersonation', 'privacy', 'other')),
  message text not null check (char_length(message) <= 2000),
  outcome text check (char_length(outcome) <= 1000),
  handled_by uuid references auth.users(id) on delete set null,
  handled_at timestamptz,
  created_at timestamptz not null default now(),
  check ((kind = 'escalation') = (dispute_id is not null)),
  check ((kind = 'report') = (reason is not null))
);
-- One review per dispute; one open report per person and target.
create unique index uq_platform_cases_dispute on private.platform_cases(dispute_id);
create unique index uq_platform_cases_open_report on private.platform_cases(opened_by, business_id, reported_user_id)
  nulls not distinct where kind = 'report' and handled_at is null;
create index idx_platform_cases_queue on private.platform_cases(created_at) where handled_at is null;
alter table private.platform_cases enable row level security;
revoke all on private.platform_cases from public, anon, authenticated;

-- Which side of the dispute the caller is on, or null.
create function private.dispute_side(p_dispute public.disputes)
returns text language sql stable security definer set search_path = '' as $$
  select case
    when private.is_customer_owner(p_dispute.customer_id) then 'customer'
    when private.is_business_member(p_dispute.business_id, array['owner','admin','accountant']::public.business_role[]) then 'merchant' end
$$;

-- A dispute may be escalated once decided against someone, or after three
-- days without a decision.
create function private.dispute_escalation_from(p_dispute_id uuid)
returns timestamptz language sql stable security definer set search_path = '' as $$
  select case when s.status in ('rejected', 'partially_accepted') then d.created_at
              when s.status in ('open', 'awaiting_merchant', 'awaiting_customer', 'escalated') then d.created_at + interval '3 days' end
    from public.disputes d join public.dispute_state s on s.dispute_id = d.id where d.id = p_dispute_id
$$;

create function private.notify_dispute_sides(p_dispute public.disputes, p_except uuid, p_title text, p_body text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_customer uuid := (select user_id from public.customers where id = p_dispute.customer_id);
  v_merchant uuid := (select owner_user_id from public.businesses where id = p_dispute.business_id);
begin
  if v_customer is not null and v_customer is distinct from p_except then
    perform private.enqueue_notification(v_customer, 'system', p_title, p_body, 'dispute', p_dispute.id, '{"workspace":"customer"}');
  end if;
  if v_merchant is not null and v_merchant is distinct from p_except then
    perform private.enqueue_notification(v_merchant, 'system', p_title, p_body, 'dispute', p_dispute.id, '{"workspace":"merchant"}');
  end if;
end;
$$;

create function public.escalate_dispute(p_dispute_id uuid, p_message text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_dispute public.disputes;
  v_side text;
  v_from timestamptz;
  v_id uuid;
  v_message text := btrim(coalesce(p_message, ''));
begin
  select * into v_dispute from public.disputes where id = p_dispute_id;
  v_side := private.dispute_side(v_dispute);
  if v_dispute.id is null or v_side is null then raise exception 'Not authorized' using errcode = '42501'; end if;
  if char_length(v_message) not between 5 and 2000 then raise exception 'message_required' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('case:' || p_dispute_id::text, 0));
  if exists (select 1 from private.platform_cases where dispute_id = p_dispute_id) then
    raise exception 'already_escalated' using errcode = '55000';
  end if;
  v_from := private.dispute_escalation_from(p_dispute_id);
  if v_from is null or v_from > now() then raise exception 'too_early' using errcode = '55000'; end if;
  insert into private.platform_cases(kind, opened_by, opener_workspace, business_id, dispute_id, message)
  values ('escalation', (select auth.uid()), v_side, v_dispute.business_id, p_dispute_id, v_message) returning id into v_id;
  perform private.notify_dispute_sides(v_dispute, (select auth.uid()), 'رُفع الاعتراض إلى إدارة المنصة',
    'طلب الطرف الآخر مراجعة الاعتراض من إدارة مُثبَت. ستصلك النتيجة هنا.');
  perform private.notify_platform_staff(array['owner','support'], 'اعتراض مُصعّد جديد', 'افتح «البلاغات والتصعيد» في المنصة لمراجعته.');
  return v_id;
end;
$$;

-- What the dispute screen shows to either side. The other side's message
-- stays between them and the platform.
create function public.dispute_escalation(p_dispute_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_dispute public.disputes;
  v_side text;
  v_case private.platform_cases;
begin
  select * into v_dispute from public.disputes where id = p_dispute_id;
  v_side := private.dispute_side(v_dispute);
  if v_dispute.id is null or v_side is null then raise exception 'Not authorized' using errcode = '42501'; end if;
  select * into v_case from private.platform_cases where dispute_id = p_dispute_id;
  return jsonb_build_object(
    'status', case when v_case.id is null then 'none' when v_case.handled_at is null then 'open' else 'closed' end,
    'opened_by', v_case.opener_workspace, 'opened_at', v_case.created_at,
    'outcome', v_case.outcome, 'handled_at', v_case.handled_at,
    'available_from', case when v_case.id is null then private.dispute_escalation_from(p_dispute_id) end);
end;
$$;

create function public.report_abuse(p_business_customer_id uuid, p_workspace text, p_reason text, p_message text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := (select auth.uid());
  v_link public.business_customers;
  v_reported uuid;
  v_message text := btrim(coalesce(p_message, ''));
  v_id uuid;
begin
  select * into v_link from public.business_customers where id = p_business_customer_id;
  if v_link.id is null or not coalesce(case p_workspace
       when 'customer' then private.is_customer_owner(v_link.customer_id)
       when 'merchant' then private.is_business_member(v_link.business_id) end, false) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  if p_workspace = 'merchant' then
    select user_id into v_reported from public.customers where id = v_link.customer_id;
    if v_reported is null then raise exception 'not_registered' using errcode = '22023'; end if;
  end if;
  if p_reason is null or p_reason not in ('fake_debt', 'harassment', 'impersonation', 'privacy', 'other') then
    raise exception 'reason_required' using errcode = '22023';
  end if;
  if char_length(v_message) not between 5 and 2000 then raise exception 'message_required' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('report:' || v_user::text, 0));
  if exists (select 1 from private.platform_cases c where c.kind = 'report' and c.opened_by = v_user and c.handled_at is null
               and c.business_id = v_link.business_id and c.reported_user_id is not distinct from v_reported) then
    raise exception 'already_reported' using errcode = '55000';
  end if;
  if (select count(*) from private.platform_cases where kind = 'report' and opened_by = v_user and created_at > now() - interval '1 day') >= 5 then
    raise exception 'daily_limit' using errcode = '54000';
  end if;
  insert into private.platform_cases(kind, opened_by, opener_workspace, business_id, reported_user_id, reason, message)
  values ('report', v_user, p_workspace, v_link.business_id, v_reported, p_reason, v_message) returning id into v_id;
  perform private.notify_platform_staff(array['owner','support'], 'بلاغ جديد', 'افتح «البلاغات والتصعيد» في المنصة لمراجعته.');
  return v_id;
end;
$$;

create function public.my_reports()
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'reason', c.reason, 'message', c.message,
           'about', case when c.reported_user_id is null then b.name else 'عميل في ' || b.name end,
           'created_at', c.created_at, 'outcome', c.outcome, 'handled_at', c.handled_at) order by c.created_at desc), '[]'::jsonb)
    from (select * from private.platform_cases x where x.kind = 'report' and x.opened_by = (select auth.uid())
           order by x.created_at desc limit 50) c
    join public.businesses b on b.id = c.business_id
$$;

create function public.admin_cases(p_closed boolean default false)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_staff(array['owner','support']);
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', c.id, 'kind', c.kind, 'reason', c.reason, 'message', c.message,
             'opener_id', c.opened_by, 'opener_name', private.person_name(c.opened_by), 'opener_workspace', c.opener_workspace,
             'store_id', b.id, 'store_name', b.name, 'store_owner_id', b.owner_user_id,
             'reported_id', c.reported_user_id, 'reported_name', private.person_name(c.reported_user_id),
             'dispute_id', c.dispute_id, 'dispute_status', (select s.status from public.dispute_state s where s.dispute_id = c.dispute_id),
             'created_at', c.created_at, 'outcome', c.outcome, 'handled_at', c.handled_at,
             'handled_by', (select s.display_name from private.platform_staff s where s.user_id = c.handled_by))
             order by case when p_closed then c.handled_at end desc, c.created_at)
      from (select * from private.platform_cases x where (x.handled_at is not null) = coalesce(p_closed, false)
             order by case when p_closed then x.handled_at end desc, x.created_at limit 100) c
      join public.businesses b on b.id = c.business_id), '[]'::jsonb);
end;
$$;

create function public.admin_close_case(p_case_id uuid, p_outcome text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_case private.platform_cases;
  v_dispute public.disputes;
  v_outcome text := btrim(coalesce(p_outcome, ''));
begin
  perform private.require_staff(array['owner','support']);
  if char_length(v_outcome) not between 5 and 1000 then raise exception 'message_required' using errcode = '22023'; end if;
  select * into v_case from private.platform_cases where id = p_case_id for update;
  if not found then raise exception 'case_not_found' using errcode = 'P0002'; end if;
  if v_case.handled_at is not null then raise exception 'already_reviewed' using errcode = '55000'; end if;
  if (select auth.uid()) in (v_case.opened_by, v_case.reported_user_id)
     or exists (select 1 from public.businesses b where b.id = v_case.business_id and b.owner_user_id = (select auth.uid())) then
    raise exception 'own_case' using errcode = '42501';
  end if;
  update private.platform_cases set outcome = v_outcome, handled_at = now(), handled_by = (select auth.uid()) where id = p_case_id;
  perform private.log_admin_action('case.close', 'case', p_case_id::text, null, null, jsonb_build_object('kind', v_case.kind));
  if v_case.kind = 'escalation' then
    select * into v_dispute from public.disputes where id = v_case.dispute_id;
    perform private.notify_dispute_sides(v_dispute, null, 'نتيجة مراجعة الاعتراض',
      'أنهت إدارة مُثبَت مراجعة الاعتراض. افتحه لقراءة النتيجة.');
  else
    perform private.enqueue_notification(v_case.opened_by, 'system', 'رد على بلاغك',
      'راجع فريق مُثبَت بلاغك. تجد الرد في «الدعم وطلبات الحساب».', 'support_request', null,
      jsonb_build_object('workspace', v_case.opener_workspace));
  end if;
end;
$$;

-- A closed account keeps no words of its own.
create function private.scrub_closed_account_cases()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  update private.platform_cases set message = '', handled_at = coalesce(handled_at, now()) where opened_by = new.id;
  return new;
end;
$$;
create trigger trg_scrub_closed_account_cases after update of status on public.profiles
  for each row when (new.status = 'closed' and old.status is distinct from 'closed')
  execute function private.scrub_closed_account_cases();

-- ---------- Temporary read access ----------
create table private.support_access_grants (
  id uuid primary key default gen_random_uuid(),
  staff_user_id uuid not null references auth.users(id) on delete cascade,
  business_id uuid not null references public.businesses(id) on delete cascade,
  case_id uuid references private.platform_cases(id) on delete set null,
  reason text not null check (char_length(reason) between 3 and 500),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null
);
create index idx_support_access_grants_live on private.support_access_grants(staff_user_id, business_id, expires_at);
alter table private.support_access_grants enable row level security;
revoke all on private.support_access_grants from public, anon, authenticated;

create function public.admin_open_access(p_business_id uuid, p_reason text, p_case_id uuid default null)
returns timestamptz language plpgsql security definer set search_path = '' as $$
declare
  v_store public.businesses;
  v_reason text;
  v_until timestamptz := now() + interval '30 minutes';
begin
  perform private.require_staff(array['owner','support']);
  perform private.require_fresh_code();
  v_reason := private.required_reason(p_reason);
  select * into v_store from public.businesses where id = p_business_id;
  if not found then raise exception 'store_not_found' using errcode = 'P0002'; end if;
  if p_case_id is not null and not exists (select 1 from private.platform_cases where id = p_case_id and business_id = p_business_id) then
    raise exception 'case_not_found' using errcode = 'P0002';
  end if;
  update private.support_access_grants set expires_at = now()
   where staff_user_id = (select auth.uid()) and business_id = p_business_id and expires_at > now();
  insert into private.support_access_grants(staff_user_id, business_id, case_id, reason, expires_at)
  values ((select auth.uid()), p_business_id, p_case_id, v_reason, v_until);
  perform private.log_admin_action('access.open', 'store', p_business_id::text, v_reason, null, jsonb_build_object('until', v_until));
  perform private.enqueue_notification(v_store.owner_user_id, 'security', 'اطّلاع مؤقت على سجل متجرك',
    'فتح فريق مُثبَت سجل متجر «' || v_store.name || '» للقراءة فقط لمدة 30 دقيقة ضمن أعمال الدعم والمراجعة. لا يستطيع الفريق تعديل أي قيد.',
    'store_access', p_business_id, jsonb_build_object('workspace', 'merchant'));
  return v_until;
end;
$$;

create function public.admin_end_access(p_business_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_staff(array['owner','support']);
  update private.support_access_grants set expires_at = now()
   where staff_user_id = (select auth.uid()) and business_id = p_business_id and expires_at > now();
  if found then perform private.log_admin_action('access.end', 'store', p_business_id::text); end if;
end;
$$;

create function public.admin_my_access()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_staff(array['owner','support']);
  return coalesce((select jsonb_agg(jsonb_build_object('store_id', b.id, 'store_name', b.name, 'reason', g.reason,
                      'case_id', g.case_id, 'until', g.expires_at) order by g.expires_at desc)
                     from private.support_access_grants g join public.businesses b on b.id = g.business_id
                    where g.staff_user_id = (select auth.uid()) and g.expires_at > now()), '[]'::jsonb);
end;
$$;

create function private.require_access(p_business_id uuid)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_staff(array['owner','support']);
  if not exists (select 1 from private.support_access_grants g
                  where g.staff_user_id = (select auth.uid()) and g.business_id = p_business_id and g.expires_at > now()) then
    raise exception 'access_required' using errcode = '42501';
  end if;
end;
$$;

-- Customers of the store with their balances. No phone numbers.
create function public.admin_store_customers(p_business_id uuid, p_query text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_text text := lower(btrim(coalesce(p_query, '')));
begin
  perform private.require_access(p_business_id);
  perform private.log_admin_action('access.read', 'store', p_business_id::text, null, null, jsonb_build_object('view', 'customers'));
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.local_display_name, 'linked', c.link_status = 'linked',
             'balances', (select coalesce(jsonb_agg(jsonb_build_object('currency', x.currency_code, 'amount', x.current_balance,
                             'entries', x.entry_count) order by x.currency_code), '[]'::jsonb)
                            from public.customer_currency_balances x where x.business_customer_id = c.id and x.entry_count > 0))
             order by c.local_display_name)
      from (select * from public.business_customers bc where bc.business_id = p_business_id and not bc.is_archived
               and (v_text = '' or strpos(lower(bc.local_display_name), v_text) > 0)
             order by bc.local_display_name limit 200) c), '[]'::jsonb);
end;
$$;

create function public.admin_customer_entries(p_business_customer_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_link public.business_customers;
begin
  select * into v_link from public.business_customers where id = p_business_customer_id;
  perform private.require_access(v_link.business_id);
  perform private.log_admin_action('access.read', 'store', v_link.business_id::text, null, null,
    jsonb_build_object('view', 'entries', 'customer', p_business_customer_id));
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', e.id, 'type', e.entry_type, 'direction', e.direction, 'amount', e.amount,
             'currency', e.currency_code, 'description', e.description, 'occurred_at', e.occurred_at, 'created_at', e.created_at,
             'by', private.person_name(e.created_by_user_id), 'reversed', coalesce(s.is_reversed, false),
             'confirmation', s.confirmation_status, 'dispute_id', d.id, 'dispute_status', ds.status) order by e.occurred_at desc, e.id)
      from (select * from public.ledger_entries x where x.business_customer_id = p_business_customer_id
             order by x.occurred_at desc, x.id limit 200) e
      left join public.ledger_entry_state s on s.entry_id = e.id
      left join lateral (select x.id from public.disputes x where x.entry_id = e.id order by x.created_at desc limit 1) d on true
      left join public.dispute_state ds on ds.dispute_id = d.id), '[]'::jsonb);
end;
$$;

create function public.admin_dispute(p_dispute_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_dispute public.disputes;
begin
  select * into v_dispute from public.disputes where id = p_dispute_id;
  perform private.require_access(v_dispute.business_id);
  perform private.log_admin_action('access.read', 'store', v_dispute.business_id::text, null, null,
    jsonb_build_object('view', 'dispute', 'dispute', p_dispute_id));
  return (
    select jsonb_build_object('id', v_dispute.id, 'reason', v_dispute.reason, 'description', v_dispute.description,
      'created_at', v_dispute.created_at, 'status', s.status, 'resolution_note', s.resolution_note, 'resolved_at', s.resolved_at,
      'customer', bc.local_display_name, 'store', b.name,
      'entry', jsonb_build_object('type', e.entry_type, 'direction', e.direction, 'amount', e.amount, 'currency', e.currency_code,
                 'description', e.description, 'occurred_at', e.occurred_at, 'by', private.person_name(e.created_by_user_id)),
      'attachments', (select count(*) from public.ledger_entry_files f where f.entry_id = e.id)
                   + (select count(*) from public.dispute_message_files f join public.dispute_messages m on m.id = f.message_id where m.dispute_id = v_dispute.id),
      'messages', (select coalesce(jsonb_agg(jsonb_build_object('from', coalesce(m.sender_workspace,
                       case when m.sender_user_id = v_dispute.opened_by_user_id then 'customer' else 'merchant' end),
                       'text', m.message, 'at', m.created_at) order by m.created_at), '[]'::jsonb)
                     from public.dispute_messages m where m.dispute_id = v_dispute.id))
      from public.ledger_entries e
      join public.dispute_state s on s.dispute_id = v_dispute.id
      join public.business_customers bc on bc.id = e.business_customer_id
      join public.businesses b on b.id = e.business_id
     where e.id = v_dispute.entry_id);
end;
$$;

-- ---------- Broadcast ----------
create table private.broadcasts (
  id uuid primary key default gen_random_uuid(),
  audience text not null check (audience in ('all', 'merchants', 'customers')),
  title text not null check (char_length(title) between 3 and 80),
  body text not null check (char_length(body) between 5 and 600),
  recipients integer not null default 0,
  sent_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
alter table private.broadcasts enable row level security;
revoke all on private.broadcasts from public, anon, authenticated;

create function private.broadcast_audience(p_audience text)
returns table(user_id uuid, workspace text) language sql stable security definer set search_path = '' as $$
  select x.id, x.workspace from (
    select u.id, private.home_workspace(u.id) as workspace
      from auth.users u join public.profiles p on p.id = u.id
     where u.deleted_at is null and p.status = 'active' and (u.banned_until is null or u.banned_until <= now())
       and not exists (select 1 from private.platform_staff s where s.user_id = u.id)) x
   where p_audience = 'all' or (p_audience = 'merchants' and x.workspace = 'merchant')
      or (p_audience = 'customers' and x.workspace = 'customer')
$$;

create function public.admin_broadcasts()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_staff(array['owner']);
  return jsonb_build_object(
    'counts', (select jsonb_build_object('all', count(*), 'merchants', count(*) filter (where workspace = 'merchant'),
                      'customers', count(*) filter (where workspace = 'customer')) from private.broadcast_audience('all')),
    'next_at', (select max(created_at) + interval '1 day' from private.broadcasts where created_at > now() - interval '1 day'),
    'sent', (select coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'audience', b.audience, 'title', b.title, 'body', b.body,
                'recipients', b.recipients, 'created_at', b.created_at,
                'read', (select count(*) from public.notifications n where n.entity_type = 'broadcast' and n.entity_id = b.id and n.read_at is not null))
                order by b.created_at desc), '[]'::jsonb)
               from (select * from private.broadcasts order by created_at desc limit 20) b));
end;
$$;

-- One a day. Phones are reached 25 a minute, half of what the sender can do,
-- so ordinary notifications are not held up.
create function public.admin_send_broadcast(p_audience text, p_title text, p_body text)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
  v_count integer;
  v_title text := btrim(coalesce(p_title, ''));
  v_body text := btrim(coalesce(p_body, ''));
begin
  perform private.require_staff(array['owner']);
  perform private.require_fresh_code();
  if p_audience is null or p_audience not in ('all', 'merchants', 'customers') then
    raise exception 'audience_required' using errcode = '22023';
  end if;
  if char_length(v_title) not between 3 and 80 or char_length(v_body) not between 5 and 600 then
    raise exception 'message_required' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('platform-broadcast', 0));
  if exists (select 1 from private.broadcasts where created_at > now() - interval '1 day') then
    raise exception 'daily_limit' using errcode = '54000';
  end if;
  insert into private.broadcasts(audience, title, body, sent_by) values (p_audience, v_title, v_body, (select auth.uid())) returning id into v_id;
  with made as (
    insert into public.notifications(user_id, type, title, body, entity_type, entity_id, data)
    select a.user_id, 'system', v_title, v_body, 'broadcast', v_id, jsonb_build_object('workspace', a.workspace)
      from private.broadcast_audience(p_audience) a returning id)
  insert into private.notification_outbox(notification_id, available_at)
  select m.id, now() + make_interval(mins => ((row_number() over () - 1) / 25)::integer) from made m;
  get diagnostics v_count = row_count;
  if v_count = 0 then raise exception 'audience_empty' using errcode = '22023'; end if;
  update private.broadcasts set recipients = v_count where id = v_id;
  perform private.log_admin_action('broadcast.send', 'broadcast', v_id::text, null, null,
    jsonb_build_object('audience', p_audience, 'title', v_title, 'text', v_body, 'count', v_count));
  return v_count;
end;
$$;

-- ---------- Settings ----------
create function public.admin_settings()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_staff(array['owner']);
  return jsonb_build_object(
    'enforce_limits', (select enforce_limits from private.subscription_config),
    'signup_plan', (select signup_plan_code from private.subscription_config),
    'signup_days', (select signup_plan_days from private.subscription_config),
    'open_founders', (select count(*) from public.account_subscriptions where plan_code = 'founder' and current_period_end is null),
    'founders_until', (select max(current_period_end) from public.account_subscriptions where plan_code = 'founder'),
    'plans', (select jsonb_agg(jsonb_build_object('code', p.code, 'name', p.name_ar, 'public', p.is_public, 'limits', p.limits,
                'prices', p.prices, 'people', (select count(*) from public.account_subscriptions a where a.plan_code = p.code))
                order by p.sort_order) from public.subscription_plans p));
end;
$$;

create function public.admin_update_signup(p_enforce boolean, p_signup_plan text, p_signup_days integer, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_old private.subscription_config;
  v_reason text;
begin
  perform private.require_staff(array['owner']);
  perform private.require_fresh_code();
  v_reason := private.required_reason(p_reason);
  select * into v_old from private.subscription_config for update;
  if p_enforce is null or not exists (select 1 from public.subscription_plans where code = p_signup_plan) then
    raise exception 'invalid_plan' using errcode = '22023';
  end if;
  if p_signup_days is not null and p_signup_days not between 1 and 3650 then
    raise exception 'invalid_number' using errcode = '22023';
  end if;
  -- Limits without a way to pay would only lock people out.
  if p_enforce and not v_old.enforce_limits
     and not exists (select 1 from public.subscription_payment_methods where is_active) then
    raise exception 'wallet_required' using errcode = '55000';
  end if;
  update private.subscription_config
     set enforce_limits = p_enforce, signup_plan_code = p_signup_plan, signup_plan_days = p_signup_days, updated_at = now();
  perform private.log_admin_action('settings.signup', 'settings', 'signup', v_reason,
    jsonb_build_object('enforce', v_old.enforce_limits, 'plan', v_old.signup_plan_code, 'days', v_old.signup_plan_days),
    jsonb_build_object('enforce', p_enforce, 'plan', p_signup_plan, 'days', p_signup_days));
end;
$$;

-- Limits and prices keep exactly the keys the app and the checks read.
create function public.admin_update_plan(p_code text, p_limits jsonb, p_prices jsonb, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_old public.subscription_plans;
  v_reason text;
  v_key text;
  v_value jsonb;
begin
  perform private.require_staff(array['owner']);
  perform private.require_fresh_code();
  v_reason := private.required_reason(p_reason);
  select * into v_old from public.subscription_plans where code = p_code for update;
  if not found then raise exception 'invalid_plan' using errcode = '22023'; end if;
  if jsonb_typeof(p_limits) is distinct from 'object' or jsonb_typeof(p_prices) is distinct from 'object'
     or (select array_agg(k order by k) from jsonb_object_keys(p_limits) k)
        is distinct from (select array_agg(k order by k) from jsonb_object_keys(v_old.limits) k) then
    raise exception 'invalid_number' using errcode = '22023';
  end if;
  for v_key, v_value in select * from jsonb_each(p_limits) loop
    if jsonb_typeof(v_old.limits->v_key) = 'boolean' then
      if jsonb_typeof(v_value) <> 'boolean' then raise exception 'invalid_number' using errcode = '22023'; end if;
    elsif jsonb_typeof(v_value) = 'number' then
      if (v_value #>> '{}')::numeric not between 1 and 10000000 or (v_value #>> '{}')::numeric % 1 <> 0 then
        raise exception 'invalid_number' using errcode = '22023';
      end if;
    elsif jsonb_typeof(v_value) <> 'null' then raise exception 'invalid_number' using errcode = '22023';
    end if;
  end loop;
  -- A paid plan keeps its three prices; a free one gets none.
  if v_old.prices = '{}'::jsonb then
    if p_prices <> '{}'::jsonb then raise exception 'invalid_number' using errcode = '22023'; end if;
  elsif (select count(*) from jsonb_object_keys(p_prices)) <> 1 or jsonb_typeof(p_prices->'USD') is distinct from 'object'
     or (select array_agg(k order by k) from jsonb_object_keys(p_prices->'USD') k) is distinct from array['month','quarter','year']
     or exists (select 1 from jsonb_each(p_prices->'USD') x where jsonb_typeof(x.value) <> 'number'
                  or (case when jsonb_typeof(x.value) = 'number' then (x.value #>> '{}')::numeric end) not between 0.01 and 10000) then
    raise exception 'invalid_number' using errcode = '22023';
  end if;
  update public.subscription_plans set limits = p_limits, prices = p_prices, updated_at = now() where code = p_code;
  perform private.log_admin_action('settings.plan', 'plan', p_code, v_reason,
    jsonb_build_object('limits', v_old.limits, 'prices', v_old.prices), jsonb_build_object('limits', p_limits, 'prices', p_prices));
end;
$$;

-- Gives every open-ended founder an end date, at least a month away.
create function public.admin_end_founders(p_until timestamptz, p_reason text)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_reason text;
  v_count integer;
begin
  perform private.require_staff(array['owner']);
  perform private.require_fresh_code();
  v_reason := private.required_reason(p_reason);
  if p_until is null or p_until < now() + interval '30 days' or p_until > now() + interval '1100 days' then
    raise exception 'invalid_date' using errcode = '22023';
  end if;
  with changed as (
    update public.account_subscriptions set current_period_end = p_until, updated_at = now()
     where plan_code = 'founder' and current_period_end is null returning user_id, source)
  insert into private.subscription_events(user_id, event_type, from_plan, to_plan, period_end, source, note)
  select c.user_id, 'changed', 'founder', 'founder', p_until, c.source, v_reason from changed c;
  get diagnostics v_count = row_count;
  perform private.log_admin_action('settings.founders', 'settings', 'founders', v_reason, null,
    jsonb_build_object('until', p_until, 'count', v_count));
  return v_count;
end;
$$;

-- ---------- Existing functions that learn about the above ----------
create or replace function public.admin_summary()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_staff();
  return jsonb_build_object(
    'pending_payments', (select count(*) from public.subscription_payment_requests where status = 'pending'),
    'oldest_payment_at', (select min(created_at) from public.subscription_payment_requests where status = 'pending'),
    'open_support', (select count(*) from public.account_service_requests where status in ('pending','in_progress')),
    'oldest_support_at', (select min(created_at) from public.account_service_requests where status in ('pending','in_progress')),
    'open_cases', (select count(*) from private.platform_cases where handled_at is null),
    'oldest_case_at', (select min(created_at) from private.platform_cases where handled_at is null),
    'alerts', (select coalesce(jsonb_agg(a.kind order by a.kind), '[]'::jsonb) from private.admin_alerts a where a.is_open),
    'failed_notifications', (select count(*) from private.dead_letter_jobs
                              where job_type = 'notification' and resolved_at is null),
    'integrity_issues', (select coalesce(sum(open_issues), 0) from private.financial_integrity_status()),
    'active_wallets', (select count(*) from public.subscription_payment_methods where is_active),
    'users', (select count(*) from auth.users u where u.deleted_at is null
                and not exists (select 1 from private.platform_staff s where s.user_id = u.id)),
    'new_users', (select count(*) from auth.users u where u.deleted_at is null and u.created_at > now() - interval '7 days'
                and not exists (select 1 from private.platform_staff s where s.user_id = u.id)),
    'stores', (select count(*) from public.businesses where status = 'active'),
    'customers', (select count(*) from public.business_customers where not is_archived),
    'entries_today', (select count(*) from public.ledger_entries where created_at > now() - interval '24 hours'),
    'paid_subscriptions', (select count(*) from public.account_subscriptions
                            where plan_code not in ('free','founder') and current_period_end > now()));
end;
$$;

create or replace function public.admin_action_log(p_before bigint default null, p_limit integer default 50)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_staff(array['owner','auditor']);
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', a.id, 'actor_name', coalesce(a.actor_name, private.person_name(a.actor_user_id)), 'actor_role', a.actor_role, 'action', a.action,
      'target_type', a.target_type, 'target_id', a.target_id, 'reason', a.reason,
      'target_name', case when a.target_type = 'store'
        then (select b.name from public.businesses b where b.id = private.try_uuid(a.target_id))
        else private.person_name(case a.target_type
          when 'person' then private.try_uuid(a.target_id)
          when 'payment' then (select r.user_id from public.subscription_payment_requests r where r.id = private.try_uuid(a.target_id))
          when 'support_request' then (select r.user_id from public.account_service_requests r where r.id = private.try_uuid(a.target_id))
          when 'case' then (select c.opened_by from private.platform_cases c where c.id = private.try_uuid(a.target_id))
        end) end,
      'old_data', a.old_data, 'new_data', a.new_data, 'created_at', a.created_at) order by a.id desc)
    from (select * from private.admin_actions
           where p_before is null or id < p_before
           order by id desc limit greatest(1, least(coalesce(p_limit, 50), 200))) a), '[]'::jsonb);
end;
$$;

-- The person's copy of their data includes their reports.
CREATE OR REPLACE FUNCTION public.export_my_data()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
    'reports', public.my_reports(),
    'notification_preferences', (
      select pg_catalog.to_jsonb(np) - 'user_id'
      from public.notification_preferences np where np.user_id = v_user)
  ) into v_result;
  return v_result;
end;
$function$;

-- A reply sent from the phone inbox leaves a record too.
create or replace function public.support_answer(p_request_id uuid, p_response text, p_close boolean default true)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_support_agent((select auth.uid())) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  perform private.apply_support_answer(p_request_id, p_response, p_close);
  perform private.log_admin_action(
    case when btrim(coalesce(p_response, '')) = '' then 'support.close' else 'support.reply' end, 'support_request', p_request_id::text, null, null,
    jsonb_build_object('closed', coalesce(p_close, true), 'phone', true));
end;
$$;

-- ---------- Grants ----------
do $$
declare f regprocedure;
begin
  for f in select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'private' and p.proname in
              ('dispute_side','dispute_escalation_from','notify_dispute_sides','scrub_closed_account_cases','require_access','broadcast_audience') loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
  for f in select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname in
              ('escalate_dispute','dispute_escalation','report_abuse','my_reports','admin_cases','admin_close_case',
               'admin_open_access','admin_end_access','admin_my_access','admin_store_customers','admin_customer_entries','admin_dispute',
               'admin_broadcasts','admin_send_broadcast','admin_settings','admin_update_signup','admin_update_plan','admin_end_founders') loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

notify pgrst, 'reload schema';
commit;
