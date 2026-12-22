-- Platform admin, phase 2: suspending a store or an account, the health
-- screen, and alerts to the platform's owners.
--
-- A suspended store keeps businesses.status = 'active'. The older 'suspended'
-- status hides the store from its own customers and blocks corrections; here
-- the store only loses the right to add debt. Payments, reversals, dispute
-- decisions and lowering an amount keep working, and customers see everything.
begin;

-- ---------- Store suspension ----------
create table private.store_suspensions (
  id bigint generated always as identity primary key,
  business_id uuid not null references public.businesses(id) on delete cascade,
  -- For the platform only; the store reads public_message.
  reason text not null check (char_length(reason) between 3 and 500),
  public_message text not null check (char_length(public_message) between 3 and 300),
  suspended_by uuid references auth.users(id) on delete set null,
  suspended_at timestamptz not null default now(),
  lifted_by uuid references auth.users(id) on delete set null,
  lifted_at timestamptz
);
create unique index uq_store_suspensions_open on private.store_suspensions(business_id) where lifted_at is null;
alter table private.store_suspensions enable row level security;
revoke all on private.store_suspensions from public, anon, authenticated;

create function private.is_store_suspended(p_business_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from private.store_suspensions s where s.business_id = p_business_id and s.lifted_at is null)
$$;

-- Every way of recording a debt ends in this table, so the rule lives here.
-- An edit and a partly accepted dispute first reverse the old entry and then
-- write the smaller one: within one transaction, new debt is allowed up to the
-- debt that transaction has reversed for the same customer and currency.
create function private.guard_suspended_store_entry()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_room numeric;
begin
  if new.direction <> 'debit' or new.entry_type not in ('debt', 'opening_balance')
     or not private.is_store_suspended(new.business_id) then
    return new;
  end if;
  select coalesce(sum(case when e.entry_type = 'reversal' and e.direction = 'credit' then e.amount
                           when e.entry_type in ('debt', 'opening_balance') and e.direction = 'debit' then -e.amount
                           else 0 end), 0)
    into v_room
    from public.ledger_entries e
   where e.business_customer_id = new.business_customer_id
     and e.currency_code = new.currency_code
     and e.created_at = transaction_timestamp();
  if new.amount > v_room then
    raise exception 'store_suspended' using errcode = '55000';
  end if;
  return new;
end;
$$;
create trigger trg_guard_suspended_store before insert on public.ledger_entries
  for each row execute function private.guard_suspended_store_entry();

-- Opening another store would walk around the suspension.
create function private.guard_suspended_owner_store()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if exists (select 1 from public.businesses b
               join private.store_suspensions s on s.business_id = b.id and s.lifted_at is null
              where b.owner_user_id = new.owner_user_id and b.status = 'active') then
    raise exception 'store_suspended' using errcode = '55000';
  end if;
  return new;
end;
$$;
create trigger trg_guard_suspended_owner before insert on public.businesses
  for each row execute function private.guard_suspended_owner_store();

-- What the store's own members see. Null when the store is not suspended.
create function public.store_suspension(p_business_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('message', s.public_message, 'since', s.suspended_at)
    from private.store_suspensions s
   where s.business_id = p_business_id and s.lifted_at is null
     and private.is_business_member(p_business_id)
$$;

create function public.admin_suspend_store(p_business_id uuid, p_reason text, p_public_message text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_store public.businesses;
  v_reason text;
  v_message text := btrim(coalesce(p_public_message, ''));
begin
  perform private.require_staff(array['owner']);
  perform private.require_fresh_code();
  v_reason := private.required_reason(p_reason);
  if char_length(v_message) not between 3 and 300 then
    raise exception 'message_required' using errcode = '22023';
  end if;
  select * into v_store from public.businesses where id = p_business_id for update;
  if not found or v_store.status <> 'active' then
    raise exception 'store_not_found' using errcode = 'P0002';
  end if;
  perform private.require_person(v_store.owner_user_id);
  if private.is_store_suspended(p_business_id) then
    raise exception 'already_suspended' using errcode = '55000';
  end if;
  insert into private.store_suspensions(business_id, reason, public_message, suspended_by)
  values (p_business_id, v_reason, v_message, (select auth.uid()));
  perform private.log_admin_action('store.suspend', 'store', p_business_id::text, v_reason, null,
    jsonb_build_object('message', v_message));
  perform private.enqueue_notification(v_store.owner_user_id, 'system', 'أُوقفت إضافة الديون في متجرك',
    'متجر «' || v_store.name || '»: ' || v_message || ' يمكنك تسجيل الدفعات وتصحيح القيود، ومراسلة الدعم من التطبيق.',
    'store_suspension', p_business_id, jsonb_build_object('workspace', 'merchant'));
end;
$$;

create function public.admin_lift_store_suspension(p_business_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_reason text;
  v_store public.businesses;
begin
  perform private.require_staff(array['owner']);
  perform private.require_fresh_code();
  v_reason := private.required_reason(p_reason);
  update private.store_suspensions set lifted_at = now(), lifted_by = (select auth.uid())
   where business_id = p_business_id and lifted_at is null;
  if not found then raise exception 'not_suspended' using errcode = '55000'; end if;
  select * into v_store from public.businesses where id = p_business_id;
  perform private.log_admin_action('store.resume', 'store', p_business_id::text, v_reason);
  perform private.enqueue_notification(v_store.owner_user_id, 'system', 'عاد متجرك للعمل كاملًا',
    'رُفع الإيقاف عن متجر «' || v_store.name || '». القيود التي رُفضت أثناء الإيقاف محفوظة في هاتفك، ويمكنك إعادة إرسالها من «عمليات رفضها الخادم».',
    'store_suspension', p_business_id, jsonb_build_object('workspace', 'merchant'));
end;
$$;

-- ---------- Account suspension ----------
-- Uses the sign-in service's own ban, so no new session can start. The
-- person's stores and balances are untouched.
create function public.admin_suspend_person(p_user_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_reason text;
  v_sessions integer;
begin
  perform private.require_staff(array['owner']);
  perform private.require_fresh_code();
  v_reason := private.required_reason(p_reason);
  perform private.require_person(p_user_id);
  if exists (select 1 from public.profiles where id = p_user_id and status = 'closed') then
    raise exception 'account_not_found' using errcode = 'P0002';
  end if;
  update auth.users set banned_until = now() + interval '100 years'
   where id = p_user_id and (banned_until is null or banned_until <= now());
  if not found then raise exception 'already_suspended' using errcode = '55000'; end if;
  v_sessions := public.service_revoke_user_sessions(p_user_id);
  perform private.log_admin_action('person.suspend', 'person', p_user_id::text, v_reason, null,
    jsonb_build_object('count', v_sessions));
end;
$$;

create function public.admin_lift_person_suspension(p_user_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_reason text;
begin
  perform private.require_staff(array['owner']);
  perform private.require_fresh_code();
  v_reason := private.required_reason(p_reason);
  perform private.require_person(p_user_id);
  update auth.users set banned_until = null where id = p_user_id and banned_until > now();
  if not found then raise exception 'not_suspended' using errcode = '55000'; end if;
  perform private.log_admin_action('person.resume', 'person', p_user_id::text, v_reason);
end;
$$;

-- Everyone and every store stopped now.
create function public.admin_suspended()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_staff(array['owner','finance','support']);
  return coalesce((select jsonb_agg(x.j order by x.since desc) from (
    select s.suspended_at as since, jsonb_build_object('person_id', b.owner_user_id, 'store', b.name,
             'name', private.person_name(b.owner_user_id), 'reason', s.reason, 'since', s.suspended_at) as j
      from private.store_suspensions s join public.businesses b on b.id = s.business_id
     where s.lifted_at is null and b.status = 'active'
    union all
    select a.created_at, jsonb_build_object('person_id', u.id, 'store', null,
             'name', private.person_name(u.id), 'reason', a.reason, 'since', a.created_at)
      from auth.users u
      left join lateral (select l.reason, l.created_at from private.admin_actions l
                          where l.action = 'person.suspend' and l.target_id = u.id::text
                          order by l.id desc limit 1) a on true
     where u.banned_until > now() and u.deleted_at is null) x), '[]'::jsonb);
end;
$$;

-- The person page: each store now carries its id and its suspension.
create or replace function public.admin_person(p_user_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_role text := private.require_staff(array['owner','finance','support']);
begin
  perform private.require_person(p_user_id);
  if not exists (select 1 from private.admin_actions
                  where actor_user_id = (select auth.uid()) and action = 'person.view' and target_type = 'person'
                    and target_id = p_user_id::text and created_at > now() - interval '10 minutes') then
    perform private.log_admin_action('person.view', 'person', p_user_id::text);
  end if;
  return (
    select jsonb_build_object(
      'id', u.id, 'name', private.person_name(u.id), 'phone', u.phone, 'created_at', u.created_at,
      'last_sign_in_at', u.last_sign_in_at,
      'sessions', (select count(*) from auth.sessions s where s.user_id = u.id),
      'suspension', case when u.banned_until > now() then coalesce(
          (select jsonb_build_object('reason', l.reason, 'since', l.created_at) from private.admin_actions l
            where l.action = 'person.suspend' and l.target_id = u.id::text order by l.id desc limit 1),
          jsonb_build_object('reason', null, 'since', null)) end,
      'plan', private.effective_plan_code(u.id), 'subscribed_plan', a.plan_code, 'source', a.source,
      'until', a.current_period_end,
      'stores', (select coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'name', b.name, 'city', b.city, 'status', b.status,
                    'created_at', b.created_at,
                    'suspension', (select jsonb_build_object('reason', s.reason, 'message', s.public_message, 'since', s.suspended_at)
                                     from private.store_suspensions s where s.business_id = b.id and s.lifted_at is null),
                    'customers', (select count(*) from public.business_customers bc where bc.business_id = b.id and not bc.is_archived),
                    'entries', (select count(*) from public.ledger_entries e where e.business_id = b.id)) order by b.created_at), '[]'::jsonb)
                   from public.businesses b where b.owner_user_id = u.id),
      'works_in', (select coalesce(jsonb_agg(b.name order by b.name), '[]'::jsonb) from public.business_members m
                     join public.businesses b on b.id = m.business_id
                    where m.user_id = u.id and m.status = 'active' and b.owner_user_id <> u.id),
      'devices', (select coalesce(jsonb_agg(jsonb_build_object('name', d.device_name, 'platform', d.platform,
                     'last_seen_at', d.last_seen_at) order by d.last_seen_at desc), '[]'::jsonb)
                    from (select * from public.device_installations x where x.user_id = u.id and x.revoked_at is null
                           order by x.last_seen_at desc nulls last limit 10) d),
      'history', (select coalesce(jsonb_agg(jsonb_build_object('event', e.event_type, 'plan', e.to_plan, 'until', e.period_end,
                     'source', e.source, 'created_at', e.created_at) order by e.id desc), '[]'::jsonb)
                    from (select * from private.subscription_events x where x.user_id = u.id order by x.id desc limit 10) e),
      'support', case when v_role in ('owner','support') then
                   (select count(*) from public.account_service_requests r where r.user_id = u.id) end)
    from auth.users u left join public.account_subscriptions a on a.user_id = u.id
   where u.id = p_user_id);
end;
$$;

-- ---------- Alerts to the owners ----------
create table private.admin_alerts (
  kind text primary key,
  is_open boolean not null default false,
  since timestamptz,
  last_sent_at timestamptz
);
alter table private.admin_alerts enable row level security;
revoke all on private.admin_alerts from public, anon, authenticated;

create function private.notify_platform_staff(p_roles text[], p_title text, p_body text)
returns void language sql security definer set search_path = '' as $$
  select private.enqueue_notification(s.user_id, 'system', p_title, p_body, 'admin_alert', null,
           jsonb_build_object('workspace', private.home_workspace(s.user_id)))
    from private.platform_staff s where s.is_active and s.role = any(p_roles)
$$;

-- The last days of scheduled runs. The history has no index on time, so only
-- its newest rows are read.
create function private.scheduled_jobs()
returns table(job_name text, last_status text, last_started_at timestamptz, failures bigint, is_late boolean)
language sql stable security definer set search_path = '' as $$
  with recent as materialized (
    select d.jobid, d.runid, d.status, d.start_time from cron.job_run_details d order by d.runid desc limit 4000)
  select j.jobname::text, l.status::text, l.start_time,
         (select count(*) from recent r where r.jobid = j.jobid and r.status = 'failed' and r.start_time > now() - interval '24 hours'),
         -- Every job of ours runs at least hourly.
         l.start_time is not null and l.start_time < now() - interval '2 hours'
    from cron.job j
    left join lateral (select r.status, r.start_time from recent r
                        where r.jobid = j.jobid and r.start_time is not null order by r.runid desc limit 1) l on true
   where j.active
$$;

-- One message when a problem starts, then one a day while it lasts. Failed
-- notifications are shown on the screen only: alerting about them by
-- notification would feed itself.
create function private.check_admin_alerts()
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_found record;
  v_sent integer := 0;
begin
  for v_found in
    select * from (values
      ('integrity', (select coalesce(sum(open_issues), 0) > 0 from private.financial_integrity_status()),
        'خلل في سلامة الأرصدة', 'وجد الفحص المجدول فرقًا في الأرصدة أو القيود المحاسبية. افتح «صحة النظام» في المنصة.'),
      ('jobs', exists (select 1 from private.scheduled_jobs() j where j.last_status = 'failed' or j.is_late),
        'مهمة مجدولة متعطلة', 'فشلت مهمة مجدولة أو تأخرت عن موعدها. افتح «صحة النظام» في المنصة.'),
      ('push', exists (select 1 from private.notification_outbox o where o.processed_at is null and o.attempt_count = 0
                          and o.available_at < now() - interval '30 minutes'),
        'الإشعارات متأخرة', 'إشعارات تنتظر الإرسال منذ أكثر من نصف ساعة. افتح «صحة النظام» في المنصة.'),
      ('payments', exists (select 1 from public.subscription_payment_requests r where r.status = 'pending' and r.created_at < now() - interval '24 hours'),
        'دفعات تنتظر المراجعة', 'دفعة اشتراك تنتظر المراجعة منذ أكثر من يوم.'),
      ('support', exists (select 1 from public.account_service_requests r where r.status = 'pending' and r.created_at < now() - interval '24 hours'),
        'طلبات دعم تنتظر الرد', 'طلب دعم ينتظر الرد منذ أكثر من يوم.')
    ) v(kind, problem, title, body)
  loop
    insert into private.admin_alerts(kind) values (v_found.kind) on conflict do nothing;
    if v_found.problem then
      update private.admin_alerts
         set is_open = true, since = case when is_open then since else now() end, last_sent_at = now()
       where kind = v_found.kind and (not is_open or last_sent_at < now() - interval '1 day');
      if found then
        perform private.notify_platform_staff(array['owner'], v_found.title, v_found.body);
        v_sent := v_sent + 1;
      end if;
    else
      update private.admin_alerts set is_open = false, since = null where kind = v_found.kind and is_open;
    end if;
  end loop;
  return v_sent;
end;
$$;
select cron.schedule('admin-alerts-quarter-hour', '7,22,37,52 * * * *', 'select private.check_admin_alerts();');

-- A changed wallet number redirects customers' money: every owner hears of it
-- whichever way it was changed. The number itself is not in the message.
create function private.alert_wallet_change()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if (new.account_number, new.account_name, new.is_active) is distinct from (old.account_number, old.account_name, old.is_active) then
    perform private.notify_platform_staff(array['owner'], 'تغيّرت بيانات محفظة استلام',
      'عُدّلت بيانات «' || new.name_ar || '». إن لم يكن التعديل منك أو بعلمك فافتح المنصة وراجع السجل فورًا.');
  end if;
  return new;
end;
$$;
create trigger trg_wallet_change_alert after update on public.subscription_payment_methods
  for each row execute function private.alert_wallet_change();

-- ---------- Health ----------
create function public.admin_health()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_staff(array['owner','auditor']);
  return jsonb_build_object(
    'checked_at', now(),
    'alerts', (select coalesce(jsonb_agg(jsonb_build_object('kind', a.kind, 'since', a.since) order by a.since), '[]'::jsonb)
                 from private.admin_alerts a where a.is_open),
    'integrity', (select jsonb_agg(jsonb_build_object('check', i.check_type, 'open', i.open_issues) order by i.check_type)
                    from private.financial_integrity_status() i),
    'notifications', (select jsonb_build_object(
         'waiting', count(*) filter (where o.processed_at is null and o.available_at <= now()),
         'oldest_waiting_at', min(o.available_at) filter (where o.processed_at is null and o.available_at <= now()),
         'later', count(*) filter (where o.processed_at is null and o.available_at > now()),
         'sent_today', count(*) filter (where o.processed_at > now() - interval '24 hours' and o.last_error is null))
       from private.notification_outbox o where o.processed_at is null or o.processed_at > now() - interval '24 hours'),
    'failed', (select jsonb_build_object('count', count(*),
         'recent', count(*) filter (where d.created_at > now() - interval '24 hours'), 'latest_at', max(d.created_at),
         'last_error', (select left(x.error, 200) from private.dead_letter_jobs x
                         where x.job_type = 'notification' and x.resolved_at is null order by x.id desc limit 1))
       from private.dead_letter_jobs d where d.job_type = 'notification' and d.resolved_at is null),
    'jobs', (select coalesce(jsonb_agg(jsonb_build_object('name', j.job_name, 'status', j.last_status, 'at', j.last_started_at,
         'failures', j.failures, 'late', j.is_late) order by j.job_name), '[]'::jsonb) from private.scheduled_jobs() j),
    'database_bytes', pg_database_size(current_database()),
    'storage_bytes', (select coalesce(sum((o.metadata->>'size')::bigint), 0) from storage.objects o),
    'files', (select count(*) from storage.objects));
end;
$$;

-- Sends again what failed in the last day. Older ones are only marked as
-- handled: a late reminder is worse than none.
create function public.admin_retry_notifications()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_retried integer;
  v_closed integer;
begin
  perform private.require_staff(array['owner']);
  with again as (
    update private.dead_letter_jobs d set resolved_at = now()
     where d.job_type = 'notification' and d.resolved_at is null and d.created_at > now() - interval '24 hours'
    returning d.source_id),
  queued as (
    update private.notification_outbox o set processed_at = null, locked_at = null, attempt_count = 0, last_error = null, available_at = now()
      from again a where o.id::text = a.source_id returning o.notification_id)
  update public.notifications n set delivery_status = 'queued' from queued q where n.id = q.notification_id;
  get diagnostics v_retried = row_count;
  update private.dead_letter_jobs d set resolved_at = now()
   where d.job_type = 'notification' and d.resolved_at is null;
  get diagnostics v_closed = row_count;
  if v_retried + v_closed > 0 then
    perform private.log_admin_action('notifications.retry', null, null, null, null,
      jsonb_build_object('retried', v_retried, 'closed', v_closed));
  end if;
  return jsonb_build_object('retried', v_retried, 'closed', v_closed);
end;
$$;

-- A notification that fails again after a retry must be listed again.
create or replace function private.service_fail_notification(p_outbox_id bigint, p_error text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_attempt smallint; v_notification_id uuid;
begin
  select attempt_count,notification_id into v_attempt,v_notification_id
  from private.notification_outbox where id=p_outbox_id for update;
  if not found then return; end if;
  if v_attempt >= 8 then
    update private.notification_outbox set processed_at=now(),locked_at=null,last_error=left(p_error,2000) where id=p_outbox_id;
    update public.notifications set delivery_status='failed' where id=v_notification_id;
    insert into private.dead_letter_jobs(job_type,source_id,error,payload)
    values('notification',p_outbox_id::text,left(p_error,2000),jsonb_build_object('notification_id',v_notification_id,'attempt_count',v_attempt))
    on conflict(job_type,source_id) do update
      set error=excluded.error,payload=excluded.payload,created_at=now(),resolved_at=null
      where dead_letter_jobs.resolved_at is not null;
  else
    update private.notification_outbox
    set locked_at=null,last_error=left(p_error,2000),
        available_at=now()+make_interval(secs => least(21600,(power(2,least(v_attempt,8))::integer*60)))
    where id=p_outbox_id;
    update public.notifications set delivery_status='queued' where id=v_notification_id;
  end if;
end;
$$;

-- ---------- Grants ----------
do $$
declare f regprocedure;
begin
  for f in select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'private' and p.proname in
              ('is_store_suspended','guard_suspended_store_entry','guard_suspended_owner_store','notify_platform_staff',
               'scheduled_jobs','check_admin_alerts','alert_wallet_change') loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
  for f in select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname in
              ('store_suspension','admin_suspend_store','admin_lift_store_suspension','admin_suspend_person',
               'admin_lift_person_suspension','admin_suspended','admin_health','admin_retry_notifications') loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

notify pgrst, 'reload schema';
commit;
