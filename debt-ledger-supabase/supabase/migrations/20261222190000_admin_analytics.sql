-- The analytics on the panel's home page: counts and totals for a period,
-- compared with the period before it. Totals only, never one store's figures.
-- Days are Yemen's days, by when things reached the server (created_at).
begin;

create index if not exists idx_ledger_created_at on public.ledger_entries (created_at);

create function public.admin_analytics(p_days integer)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text := private.require_staff();
  v_now timestamptz := now();
  v_today date := (now() at time zone 'Asia/Aden')::date;
  v_first date;
  v_from timestamptz;
  v_shift interval;
  v_result jsonb;
begin
  if p_days is null or p_days not in (7, 30, 90) then
    raise exception 'invalid_days' using errcode = '22023';
  end if;
  v_first := v_today - (p_days - 1);
  v_from := v_first::timestamp at time zone 'Asia/Aden';
  -- The period before is the same length and stops at the same time of day,
  -- so an unfinished today is not compared with a whole day.
  v_shift := make_interval(days => p_days);

  with
  people as (
    select u.id, u.created_at from auth.users u
     where u.deleted_at is null
       and not exists (select 1 from private.platform_staff s where s.user_id = u.id)),
  -- What people recorded: a debt or a payment that was not reversed later.
  work as (
    select e.business_id, e.entry_type, e.created_at, e.created_at >= v_from as is_now
      from public.ledger_entries e
      join public.ledger_entry_state s on s.entry_id = e.id
     where e.entry_type in ('debt','payment') and not s.is_reversed
       and e.created_at <= v_now and e.created_at >= v_from - v_shift
       and (e.created_at >= v_from or e.created_at <= v_now - v_shift)),
  things as (
    select 'users' as kind, created_at from people
    union all select 'stores', created_at from public.businesses
    union all select 'customers', created_at from public.business_customers
    union all select 'disputes', created_at from public.disputes
    union all select entry_type::text, created_at from work),
  counted as (
    select kind, (created_at at time zone 'Asia/Aden')::date as day, created_at >= v_from as is_now, count(*) as n
      from things
     where created_at <= v_now and created_at >= v_from - v_shift
       and (created_at >= v_from or created_at <= v_now - v_shift)
     group by 1, 2, 3),
  kinds as (select unnest(array['users','stores','customers','disputes','debt','payment']) as kind)
  select jsonb_build_object(
    'days', p_days,
    'first_day', v_first,
    'read_at', v_now,
    'series', (
      select jsonb_object_agg(k.kind, jsonb_build_object(
        'now', (select coalesce(sum(c.n), 0) from counted c where c.kind = k.kind and c.is_now),
        'before', (select coalesce(sum(c.n), 0) from counted c where c.kind = k.kind and not c.is_now),
        'daily', (select jsonb_agg(coalesce(c.n, 0) order by d.i)
                    from generate_series(0, p_days - 1) as d(i)
                    left join counted c on c.kind = k.kind and c.is_now and c.day = v_first + d.i)))
      from kinds k),
    'working_stores', jsonb_build_object(
      'now', (select count(distinct business_id) from work where is_now),
      'before', (select count(distinct business_id) from work where not is_now)),
    -- Weekday (0 is Sunday) by three-hour part of the day; empty parts are left out.
    'hours', (
      select coalesce(jsonb_agg(jsonb_build_array(h.weekday, h.part, h.n) order by h.weekday, h.part), '[]'::jsonb)
        from (select extract(dow from created_at at time zone 'Asia/Aden')::int as weekday,
                     floor(extract(hour from created_at at time zone 'Asia/Aden') / 3)::int as part, count(*) as n
                from work where is_now group by 1, 2) h),
    -- How far stores have come, since the beginning. Each step is part of the one before.
    'journey', (
      select jsonb_build_object('opened', count(*), 'customer', count(*) filter (where c.yes),
               'entry', count(*) filter (where c.yes and e.yes),
               'working', count(*) filter (where c.yes and e.yes and exists (select 1 from work w where w.is_now and w.business_id = b.id)))
        from public.businesses b
        cross join lateral (select exists (select 1 from public.business_customers x where x.business_id = b.id) as yes) c
        cross join lateral (select exists (select 1 from public.ledger_entries x where x.business_id = b.id) as yes) e
       where b.status = 'active'),
    'cities', (
      select coalesce(jsonb_agg(jsonb_build_object('city', t.city, 'n', t.n) order by t.n desc, t.city), '[]'::jsonb)
        from (select nullif(btrim(city), '') as city, count(*) as n from public.businesses
               where status = 'active' group by 1 order by 2 desc, 1 limit 6) t),
    -- What each person is on today: a plan that ran out counts as free.
    'plans', (
      select coalesce(jsonb_object_agg(t.plan, t.n), '{}'::jsonb)
        from (select case when s.plan_code is not null and (s.current_period_end is null or s.current_period_end > v_now)
                          then s.plan_code else 'free' end as plan, count(*) as n
                from people p left join public.account_subscriptions s on s.user_id = p.id group by 1) t),
    'ending_soon', (
      select count(*) from people p join public.account_subscriptions s on s.user_id = p.id
       where s.plan_code not in ('free','founder') and s.current_period_end > v_now and s.current_period_end <= v_now + interval '14 days'),
    'dispute_reasons', (
      select coalesce(jsonb_object_agg(t.reason, t.n), '{}'::jsonb)
        from (select reason, count(*) as n from public.disputes where created_at >= v_from group by 1) t),
    'disputes_open', (select count(*) from public.dispute_state where status in ('open','awaiting_merchant','awaiting_customer','escalated')),
    -- Half of them were settled faster than this.
    'dispute_hours', (
      select round((percentile_cont(0.5) within group (order by extract(epoch from s.resolved_at - d.created_at) / 3600))::numeric, 1)
        from public.dispute_state s join public.disputes d on d.id = s.dispute_id where s.resolved_at >= v_from),
    'support_hours', (
      select round((percentile_cont(0.5) within group (order by extract(epoch from handled_at - created_at) / 3600))::numeric, 1)
        from public.account_service_requests where handled_at >= v_from),
    -- Money, by role: the ledgers' totals for the owner, the platform's income
    -- for the owner and finance. Currencies are never added together.
    'ledger_money', case when v_role = 'owner' then (
      select coalesce(jsonb_agg(jsonb_build_object('currency', t.currency_code, 'debts', t.debts, 'payments', t.payments) order by t.n desc), '[]'::jsonb)
        from (select e.currency_code, count(*) as n,
                     coalesce(sum(e.amount) filter (where e.entry_type = 'debt'), 0) as debts,
                     coalesce(sum(e.amount) filter (where e.entry_type = 'payment'), 0) as payments
                from public.ledger_entries e join public.ledger_entry_state s on s.entry_id = e.id
               where e.entry_type in ('debt','payment') and not s.is_reversed and e.created_at >= v_from
               group by 1) t) end,
    'income', case when v_role in ('owner','finance') then (
      select coalesce(jsonb_agg(jsonb_build_object('currency', t.currency_code, 'amount', t.amount, 'n', t.n) order by t.n desc), '[]'::jsonb)
        from (select currency_code, sum(amount) as amount, count(*) as n from public.subscription_payment_requests
               where status = 'approved' and reviewed_at >= v_from group by 1) t) end,
    'codes_redeemed', case when v_role in ('owner','finance') then (
      select count(*) from private.subscription_events where event_type = 'redeemed' and created_at >= v_from) end)
  into v_result;
  return v_result;
end;
$$;

-- Running subscriptions, counted as the analytics count them: people, not staff,
-- and a paid plan without an end is running.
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
    'paid_subscriptions', (select count(*) from public.account_subscriptions a
                            join auth.users u on u.id = a.user_id and u.deleted_at is null
                           where a.plan_code not in ('free','founder') and (a.current_period_end is null or a.current_period_end > now())
                             and not exists (select 1 from private.platform_staff s where s.user_id = a.user_id)));
end;
$$;

revoke all on function public.admin_analytics(integer) from public, anon;
grant execute on function public.admin_analytics(integer) to authenticated;

notify pgrst, 'reload schema';
commit;
