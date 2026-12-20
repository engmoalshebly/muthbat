-- Subscription foundation (phase one).
--
-- Adds plans, one subscription per owner account, an audit trail, and limit
-- checks on the four things a plan counts: active customers per business,
-- business statements per month, currencies per business and active
-- businesses per owner. Enforcement ships switched off and every existing and
-- new owner starts on the unlimited "founder" plan, so nothing changes for
-- users until private.subscription_config.enforce_limits is turned on.
--
-- What a plan never blocks: recording a debt or payment, reversals, viewing,
-- exporting, the customer side, archiving, or removing a currency.
begin;

-- ---------- Plans ----------
create table public.subscription_plans (
  code text primary key check (code ~ '^[a-z_]{2,32}$'),
  name_ar text not null check (char_length(trim(name_ar)) between 2 and 60),
  sort_order smallint not null,
  is_public boolean not null default true,
  -- A missing key or a JSON null means unlimited; booleans gate features.
  limits jsonb not null check (jsonb_typeof(limits) = 'object'),
  -- {"USD":{"month":1,"year":10},"SAR":{...}}; regional riyal prices are
  -- set later from the current exchange rate without an app release.
  prices jsonb not null default '{}'::jsonb check (jsonb_typeof(prices) = 'object'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

insert into public.subscription_plans(code, name_ar, sort_order, is_public, limits, prices) values
  ('free', 'مجاني', 10, true,
   '{"customers":50,"statements_per_month":5,"currencies":2,"businesses":1,"storage_mb":100,"automation":false,"advanced_accounting":false,"statement_watermark":true}',
   '{}'),
  ('merchant', 'تاجر', 20, true,
   '{"customers":300,"statements_per_month":null,"currencies":null,"businesses":1,"storage_mb":1024,"automation":true,"advanced_accounting":false,"statement_watermark":false}',
   '{"USD":{"month":1,"year":10}}'),
  ('pro', 'محترف', 30, true,
   '{"customers":null,"statements_per_month":null,"currencies":null,"businesses":1,"storage_mb":5120,"automation":true,"advanced_accounting":true,"statement_watermark":false}',
   '{"USD":{"month":3,"year":30}}'),
  ('wholesale', 'جملة وفروع', 40, true,
   '{"customers":null,"statements_per_month":null,"currencies":null,"businesses":3,"storage_mb":20480,"automation":true,"advanced_accounting":true,"statement_watermark":false}',
   '{"USD":{"month":8,"year":80}}'),
  ('founder', 'المؤسسون', 5, false,
   '{"customers":null,"statements_per_month":null,"currencies":null,"businesses":3,"storage_mb":5120,"automation":true,"advanced_accounting":true,"statement_watermark":false}',
   '{}');

-- ---------- Global switch ----------
create table private.subscription_config (
  id boolean primary key default true check (id),
  enforce_limits boolean not null default false,
  -- Plan given to an owner when their first business is created.
  signup_plan_code text not null references public.subscription_plans(code),
  -- null = no end date (founder); otherwise days from signup.
  signup_plan_days integer check (signup_plan_days is null or signup_plan_days between 1 and 3650),
  -- Extra customers accepted above the limit, for ones added while offline.
  customer_grace_percent integer not null default 10 check (customer_grace_percent between 0 and 100),
  customer_grace_min integer not null default 5 check (customer_grace_min between 0 and 1000),
  updated_at timestamptz not null default now()
);
insert into private.subscription_config(signup_plan_code) values ('founder');

-- ---------- Subscriptions (one per owner account) ----------
create table public.account_subscriptions (
  user_id uuid primary key references auth.users(id) on delete cascade,
  plan_code text not null references public.subscription_plans(code),
  source text not null check (source in ('founder','trial','manual','activation_code','google_play')),
  started_at timestamptz not null default now(),
  current_period_end timestamptz,
  grace_days smallint not null default 7 check (grace_days between 0 and 60),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table private.subscription_events (
  id bigint generated always as identity primary key,
  user_id uuid not null,
  event_type text not null check (event_type in ('created','granted','extended','changed','backfilled')),
  from_plan text,
  to_plan text,
  period_end timestamptz,
  source text,
  note text,
  created_at timestamptz not null default now()
);
create index idx_subscription_events_user on private.subscription_events(user_id, created_at desc);

-- Monthly statement counting.
create index if not exists idx_statements_business_time
  on public.statements(business_id, created_at desc) where business_id is not null;

alter table public.subscription_plans enable row level security;
alter table public.account_subscriptions enable row level security;
alter table private.subscription_config enable row level security;
alter table private.subscription_events enable row level security;

revoke all on public.subscription_plans, public.account_subscriptions from public, anon, authenticated;
revoke all on private.subscription_config, private.subscription_events from public, anon, authenticated;
grant select on public.subscription_plans to authenticated;
grant select on public.account_subscriptions to authenticated;

create policy subscription_plans_public_read on public.subscription_plans
for select to authenticated using (is_public);
create policy account_subscriptions_own_read on public.account_subscriptions
for select to authenticated using (user_id = (select auth.uid()));

-- ---------- Helpers ----------
create function private.effective_plan_code(p_user_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select case
              when s.current_period_end is null
                or now() < s.current_period_end + make_interval(days => s.grace_days)
              then s.plan_code
              else 'free'
            end
       from public.account_subscriptions s
      where s.user_id = p_user_id),
    (select c.signup_plan_code from private.subscription_config c),
    'free')
$$;

-- Integer limit for a key, or null when unlimited.
create function private.plan_limit(p_plan_code text, p_key text)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select case when jsonb_typeof(p.limits -> p_key) = 'number'
              then (p.limits ->> p_key)::integer end
    from public.subscription_plans p
   where p.code = p_plan_code
$$;

-- Raises plan_limit_reached (SQLSTATE PLN01) when p_new_total goes past the
-- owner's limit plus p_grace. Does nothing while enforcement is off.
create function private.assert_plan_capacity(
  p_owner_user_id uuid,
  p_metric text,
  p_new_total integer,
  p_grace integer default 0
)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_plan text;
  v_limit integer;
begin
  if not coalesce((select enforce_limits from private.subscription_config), false) then
    return;
  end if;
  v_plan := private.effective_plan_code(p_owner_user_id);
  v_limit := private.plan_limit(v_plan, p_metric);
  if v_limit is null or p_new_total <= v_limit + greatest(p_grace, 0) then
    return;
  end if;
  raise exception 'plan_limit_reached'
    using errcode = 'PLN01',
          detail = jsonb_build_object('metric', p_metric, 'limit', v_limit, 'plan', v_plan)::text,
          hint = 'upgrade_plan';
end;
$$;

create function private.customer_grace(p_limit integer)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select case when p_limit is null then 0 else
    greatest(c.customer_grace_min, ceil(p_limit * c.customer_grace_percent / 100.0)::integer) end
  from private.subscription_config c
$$;

-- ---------- Limit triggers ----------
create function private.enforce_customer_capacity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner uuid;
  v_count integer;
begin
  if new.is_archived then return new; end if;
  if tg_op = 'UPDATE' then
    -- Only restoring an archived customer adds one to the count.
    if not old.is_archived then return new; end if;
  end if;
  if not coalesce((select enforce_limits from private.subscription_config), false) then
    return new;
  end if;

  select owner_user_id into v_owner from public.businesses where id = new.business_id;
  perform pg_advisory_xact_lock(hashtextextended('plan:customers:' || new.business_id::text, 0));
  select count(*)::integer into v_count
    from public.business_customers
   where business_id = new.business_id and not is_archived and id <> new.id;

  perform private.assert_plan_capacity(
    v_owner, 'customers', v_count + 1,
    private.customer_grace(private.plan_limit(private.effective_plan_code(v_owner), 'customers')));
  return new;
end;
$$;

create trigger trg_business_customers_plan_capacity
before insert or update of is_archived on public.business_customers
for each row execute function private.enforce_customer_capacity();

create function private.enforce_statement_capacity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner uuid;
  v_tz text;
  v_count integer;
begin
  -- Consolidated statements belong to customers, who never pay.
  if new.scope <> 'business_customer' or new.business_id is null then return new; end if;
  if not coalesce((select enforce_limits from private.subscription_config), false) then
    return new;
  end if;

  select owner_user_id, timezone into v_owner, v_tz from public.businesses where id = new.business_id;
  perform pg_advisory_xact_lock(hashtextextended('plan:statements:' || new.business_id::text, 0));
  select count(*)::integer into v_count
    from public.statements
   where business_id = new.business_id
     and created_at >= (date_trunc('month', now() at time zone v_tz) at time zone v_tz);

  perform private.assert_plan_capacity(v_owner, 'statements_per_month', v_count + 1);
  return new;
end;
$$;

create trigger trg_statements_plan_capacity
before insert on public.statements
for each row execute function private.enforce_statement_capacity();

create function private.enforce_business_capacity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
  v_new_currencies integer := 1 + coalesce(cardinality(new.additional_currencies), 0);
begin
  if not coalesce((select enforce_limits from private.subscription_config), false) then
    return new;
  end if;

  if tg_op = 'INSERT' then
    perform pg_advisory_xact_lock(hashtextextended('plan:businesses:' || new.owner_user_id::text, 0));
    select count(*)::integer into v_count
      from public.businesses
     where owner_user_id = new.owner_user_id and status = 'active';
    perform private.assert_plan_capacity(new.owner_user_id, 'businesses', v_count + 1);
    perform private.assert_plan_capacity(new.owner_user_id, 'currencies', v_new_currencies);
  elsif v_new_currencies > 1 + coalesce(cardinality(old.additional_currencies), 0) then
    -- Removing currencies is always allowed; only growth is checked.
    perform private.assert_plan_capacity(new.owner_user_id, 'currencies', v_new_currencies);
  end if;
  return new;
end;
$$;

create trigger trg_businesses_plan_capacity
before insert or update of additional_currencies on public.businesses
for each row execute function private.enforce_business_capacity();

-- First business of an owner starts their subscription on the signup plan.
create function private.ensure_owner_subscription()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  c private.subscription_config;
  v_end timestamptz;
begin
  select * into c from private.subscription_config;
  v_end := case when c.signup_plan_days is null then null
                else now() + make_interval(days => c.signup_plan_days) end;
  insert into public.account_subscriptions(user_id, plan_code, source, current_period_end)
  values (new.owner_user_id, c.signup_plan_code,
          case when c.signup_plan_code = 'founder' then 'founder' else 'trial' end, v_end)
  on conflict (user_id) do nothing;
  if found then
    insert into private.subscription_events(user_id, event_type, to_plan, period_end, source)
    values (new.owner_user_id, 'created', c.signup_plan_code, v_end, 'signup');
  end if;
  return new;
end;
$$;

create trigger trg_businesses_ensure_subscription
after insert on public.businesses
for each row execute function private.ensure_owner_subscription();

-- ---------- Backfill: every current owner is a founder ----------
with owners as (
  select distinct owner_user_id as user_id from public.businesses
), inserted as (
  insert into public.account_subscriptions(user_id, plan_code, source, current_period_end)
  select o.user_id, 'founder', 'founder', null
    from owners o
    join auth.users u on u.id = o.user_id
  on conflict (user_id) do nothing
  returning user_id
)
insert into private.subscription_events(user_id, event_type, to_plan, source, note)
select user_id, 'backfilled', 'founder', 'founder', 'subscription foundation'
  from inserted;

-- ---------- Read model for the app ----------
-- The caller's plan, its limits, the public plans to upgrade to, and usage
-- for each business they own.
create function public.my_subscription()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_plan text;
  v_sub public.account_subscriptions;
  v_result jsonb;
begin
  if v_user is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  v_plan := private.effective_plan_code(v_user);
  select * into v_sub from public.account_subscriptions where user_id = v_user;

  select jsonb_build_object(
    'plan_code', v_plan,
    'plan_name_ar', p.name_ar,
    'limits', p.limits,
    'enforced', coalesce((select enforce_limits from private.subscription_config), false),
    'subscribed_plan_code', v_sub.plan_code,
    'source', v_sub.source,
    'current_period_end', v_sub.current_period_end,
    'in_grace', v_sub.current_period_end is not null
                and now() >= v_sub.current_period_end
                and now() < v_sub.current_period_end + make_interval(days => v_sub.grace_days),
    'grace_ends_at', case when v_sub.current_period_end is null then null
                          else v_sub.current_period_end + make_interval(days => v_sub.grace_days) end,
    'active_businesses', (select count(*) from public.businesses b
                           where b.owner_user_id = v_user and b.status = 'active'),
    'usage', coalesce((
      select jsonb_agg(jsonb_build_object(
        'business_id', b.id,
        'business_name', b.name,
        'customers', (select count(*) from public.business_customers bc
                       where bc.business_id = b.id and not bc.is_archived),
        'statements_this_month', (select count(*) from public.statements s
                                   where s.business_id = b.id
                                     and s.created_at >= (date_trunc('month', now() at time zone b.timezone) at time zone b.timezone)),
        'currencies', 1 + coalesce(cardinality(b.additional_currencies), 0),
        'storage_mb', round(coalesce((select sum(f.size_bytes) from public.files f
                                       where f.business_id = b.id), 0) / 1048576.0, 1)
      ) order by b.created_at)
      from public.businesses b
      where b.owner_user_id = v_user and b.status = 'active'), '[]'::jsonb),
    'plans', (select coalesce(jsonb_agg(jsonb_build_object(
                'code', x.code, 'name_ar', x.name_ar, 'limits', x.limits, 'prices', x.prices)
                order by x.sort_order), '[]'::jsonb)
              from public.subscription_plans x where x.is_public)
  ) into v_result
  from public.subscription_plans p
  where p.code = v_plan;

  return v_result;
end;
$$;

-- ---------- Operator command ----------
-- Grants, extends or changes a subscription. Server-side only; the payment
-- and activation-code flows in the next phase call this.
create function public.service_grant_subscription(
  p_user_id uuid,
  p_plan_code text,
  p_period_end timestamptz,
  p_source text default 'manual',
  p_note text default null
)
returns public.account_subscriptions
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old public.account_subscriptions;
  v_new public.account_subscriptions;
begin
  if not exists (select 1 from public.subscription_plans where code = p_plan_code) then
    raise exception 'Unknown plan' using errcode = '22023';
  end if;
  if p_period_end is not null and p_period_end <= now() then
    raise exception 'Period end must be in the future' using errcode = '22023';
  end if;
  if not exists (select 1 from auth.users where id = p_user_id) then
    raise exception 'User not found' using errcode = 'P0002';
  end if;

  select * into v_old from public.account_subscriptions where user_id = p_user_id for update;

  insert into public.account_subscriptions(user_id, plan_code, source, current_period_end)
  values (p_user_id, p_plan_code, p_source, p_period_end)
  on conflict (user_id) do update
    set plan_code = excluded.plan_code,
        source = excluded.source,
        current_period_end = excluded.current_period_end,
        started_at = case when public.account_subscriptions.plan_code = excluded.plan_code
                          then public.account_subscriptions.started_at else now() end,
        updated_at = now()
  returning * into v_new;

  insert into private.subscription_events(user_id, event_type, from_plan, to_plan, period_end, source, note)
  values (p_user_id,
          case when v_old.user_id is null then 'granted'
               when v_old.plan_code = p_plan_code then 'extended'
               else 'changed' end,
          v_old.plan_code, p_plan_code, p_period_end, p_source, p_note);
  return v_new;
end;
$$;

revoke all on function private.effective_plan_code(uuid) from public, anon, authenticated;
revoke all on function private.plan_limit(text, text) from public, anon, authenticated;
revoke all on function private.assert_plan_capacity(uuid, text, integer, integer) from public, anon, authenticated;
revoke all on function private.customer_grace(integer) from public, anon, authenticated;
revoke all on function private.enforce_customer_capacity() from public, anon, authenticated;
revoke all on function private.enforce_statement_capacity() from public, anon, authenticated;
revoke all on function private.enforce_business_capacity() from public, anon, authenticated;
revoke all on function private.ensure_owner_subscription() from public, anon, authenticated;
revoke all on function public.my_subscription() from public, anon;
grant execute on function public.my_subscription() to authenticated;
revoke all on function public.service_grant_subscription(uuid, text, timestamptz, text, text) from public, anon, authenticated;
grant execute on function public.service_grant_subscription(uuid, text, timestamptz, text, text) to service_role;

commit;
