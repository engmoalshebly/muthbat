-- Subscription payments (phase two): wallet transfers reviewed by the team,
-- and activation codes sold by agents.
--
-- * The owner transfers through a local wallet, then submits the transfer
--   reference from the app; an operator approves or rejects it.
-- * An agent sells a code; the owner redeems it in the app.
-- Both paths end in private.extend_subscription, which extends a running
-- subscription of the same plan and otherwise starts the new plan now.
-- A founder with no end date cannot buy or redeem: they already have
-- everything, and a code spent there would be wasted.
begin;

-- ---------- Wider sources and events ----------
alter table public.account_subscriptions drop constraint account_subscriptions_source_check;
alter table public.account_subscriptions add constraint account_subscriptions_source_check
  check (source in ('founder','trial','manual','activation_code','wallet_transfer','google_play'));

alter table private.subscription_events drop constraint subscription_events_event_type_check;
alter table private.subscription_events add constraint subscription_events_event_type_check
  check (event_type in ('created','granted','extended','changed','backfilled','redeemed','payment_approved'));

-- Quarter prices; the yearly price already carries two free months.
update public.subscription_plans
   set prices = jsonb_set(prices, '{USD,quarter}', to_jsonb((prices #>> '{USD,month}')::numeric * 3))
 where prices ? 'USD';

-- ---------- Shared extension rule ----------
create function private.extend_subscription(
  p_user_id uuid,
  p_plan_code text,
  p_days integer,
  p_source text,
  p_event text,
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
  v_end timestamptz;
begin
  if p_days is null or p_days < 1 or p_days > 1100 then
    raise exception 'Invalid duration' using errcode = '22023';
  end if;
  if not exists (select 1 from public.subscription_plans where code = p_plan_code and is_public) then
    raise exception 'Unknown plan' using errcode = '22023';
  end if;

  select * into v_old from public.account_subscriptions where user_id = p_user_id for update;
  if v_old.plan_code = 'founder' and v_old.current_period_end is null then
    raise exception 'founder_active' using errcode = '55000';
  end if;

  v_end := case
    when v_old.plan_code = p_plan_code and v_old.current_period_end > now()
      then v_old.current_period_end + make_interval(days => p_days)
    else now() + make_interval(days => p_days)
  end;

  insert into public.account_subscriptions(user_id, plan_code, source, current_period_end)
  values (p_user_id, p_plan_code, p_source, v_end)
  on conflict (user_id) do update
    set plan_code = excluded.plan_code,
        source = excluded.source,
        current_period_end = excluded.current_period_end,
        started_at = case when public.account_subscriptions.plan_code = excluded.plan_code
                            and public.account_subscriptions.current_period_end > now()
                          then public.account_subscriptions.started_at else now() end,
        updated_at = now()
  returning * into v_new;

  insert into private.subscription_events(user_id, event_type, from_plan, to_plan, period_end, source, note)
  values (p_user_id, p_event, v_old.plan_code, p_plan_code, v_end, p_source, p_note);
  return v_new;
end;
$$;

-- ---------- Activation codes ----------
create table private.activation_code_batches (
  id uuid primary key default gen_random_uuid(),
  plan_code text not null references public.subscription_plans(code),
  duration_days integer not null check (duration_days between 1 and 1100),
  code_count integer not null check (code_count between 1 and 500),
  agent_name text check (agent_name is null or char_length(agent_name) <= 120),
  note text check (note is null or char_length(note) <= 500),
  -- Codes nobody redeemed by then stop working.
  redeem_before timestamptz,
  created_at timestamptz not null default now()
);

create table private.activation_codes (
  id uuid primary key default gen_random_uuid(),
  batch_id uuid not null references private.activation_code_batches(id),
  -- sha256 of the normalised code; the code itself is shown once at creation.
  code_hash text not null unique check (code_hash ~ '^[0-9a-f]{64}$'),
  code_last4 text not null check (code_last4 ~ '^[A-Z0-9]{4}$'),
  status text not null default 'available' check (status in ('available','redeemed','revoked')),
  redeemed_by uuid references auth.users(id) on delete set null,
  redeemed_at timestamptz,
  created_at timestamptz not null default now()
);
create index idx_activation_codes_batch on private.activation_codes(batch_id, status);

alter table private.activation_code_batches enable row level security;
alter table private.activation_codes enable row level security;
revoke all on private.activation_code_batches, private.activation_codes from public, anon, authenticated;

-- Upper case, letters and digits only, so "mtb-abcd efgh" matches "MTB-ABCD-EFGH".
create function private.normalize_activation_code(p_code text)
returns text
language sql
immutable
set search_path = ''
as $$
  select regexp_replace(upper(coalesce(p_code, '')), '[^A-Z0-9]', '', 'g')
$$;

create function private.activation_code_hash(p_code text)
returns text
language sql
immutable
set search_path = ''
as $$
  select encode(extensions.digest(private.normalize_activation_code(p_code), 'sha256'), 'hex')
$$;

-- Creates a batch and returns its codes in plain text, once. Format
-- MTB-XXXX-XXXX-XXXX from 31 unambiguous characters (no 0/O, 1/I/L).
create function public.service_create_activation_codes(
  p_plan_code text,
  p_duration_days integer,
  p_count integer,
  p_agent_name text default null,
  p_note text default null,
  p_redeem_before timestamptz default null
)
returns table(batch_id uuid, code text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  v_batch uuid;
  v_bytes bytea;
  v_raw text;
  v_code text;
  i integer;
  j integer;
begin
  if not exists (select 1 from public.subscription_plans p where p.code = p_plan_code and p.is_public)
     or p_plan_code = 'free' then
    raise exception 'Unknown plan' using errcode = '22023';
  end if;

  insert into private.activation_code_batches(plan_code, duration_days, code_count, agent_name, note, redeem_before)
  values (p_plan_code, p_duration_days, p_count, nullif(trim(p_agent_name), ''), nullif(trim(p_note), ''), p_redeem_before)
  returning id into v_batch;

  for i in 1..p_count loop
    loop
      v_bytes := extensions.gen_random_bytes(12);
      v_raw := '';
      for j in 0..11 loop
        v_raw := v_raw || substr(v_alphabet, (get_byte(v_bytes, j) % 31) + 1, 1);
      end loop;
      v_code := 'MTB-' || substr(v_raw, 1, 4) || '-' || substr(v_raw, 5, 4) || '-' || substr(v_raw, 9, 4);
      begin
        insert into private.activation_codes(batch_id, code_hash, code_last4)
        values (v_batch, private.activation_code_hash(v_code), right(v_raw, 4));
        exit;
      exception when unique_violation then
        -- A collision is astronomically unlikely; draw again.
      end;
    end loop;
    batch_id := v_batch;
    code := v_code;
    return next;
  end loop;
end;
$$;

-- Redeems a code for the caller. A wrong code returns {ok:false} instead of
-- raising, so the attempt still counts against the hourly limit.
create function public.redeem_activation_code(p_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_code private.activation_codes;
  v_batch private.activation_code_batches;
  v_sub public.account_subscriptions;
begin
  if v_user is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  perform private.service_consume_rate_limit('redeem_activation_code', v_user::text, 10, 3600);

  if char_length(private.normalize_activation_code(p_code)) <> 15 then
    return jsonb_build_object('ok', false, 'error', 'invalid_code');
  end if;

  select * into v_code from private.activation_codes
   where code_hash = private.activation_code_hash(p_code)
   for update;
  if not found or v_code.status = 'revoked' then
    return jsonb_build_object('ok', false, 'error', 'invalid_code');
  end if;
  if v_code.status = 'redeemed' then
    return jsonb_build_object('ok', false,
      'error', case when v_code.redeemed_by = v_user then 'already_redeemed_by_you' else 'already_redeemed' end);
  end if;

  select * into v_batch from private.activation_code_batches where id = v_code.batch_id;
  if v_batch.redeem_before is not null and now() > v_batch.redeem_before then
    return jsonb_build_object('ok', false, 'error', 'code_expired');
  end if;
  if exists (select 1 from public.account_subscriptions
              where user_id = v_user and plan_code = 'founder' and current_period_end is null) then
    return jsonb_build_object('ok', false, 'error', 'founder_active');
  end if;

  v_sub := private.extend_subscription(v_user, v_batch.plan_code, v_batch.duration_days,
                                       'activation_code', 'redeemed', 'code …' || v_code.code_last4);
  update private.activation_codes
     set status = 'redeemed', redeemed_by = v_user, redeemed_at = now()
   where id = v_code.id;

  return jsonb_build_object('ok', true, 'plan_code', v_sub.plan_code,
                            'current_period_end', v_sub.current_period_end,
                            'days', v_batch.duration_days);
end;
$$;

create function public.service_revoke_activation_code(p_code text)
returns boolean
language sql
security definer
set search_path = ''
as $$
  with revoked as (
    update private.activation_codes set status = 'revoked'
     where code_hash = private.activation_code_hash(p_code) and status = 'available'
    returning 1
  )
  select exists (select 1 from revoked)
$$;

-- ---------- Wallet transfers ----------
-- Where owners send money. The operator fills these in and switches them on.
create table public.subscription_payment_methods (
  code text primary key check (code ~ '^[a-z_]{2,32}$'),
  name_ar text not null check (char_length(trim(name_ar)) between 2 and 60),
  account_name text,
  account_number text,
  instructions_ar text,
  is_active boolean not null default false,
  sort_order smallint not null default 100,
  updated_at timestamptz not null default now(),
  check (not is_active or (coalesce(trim(account_number), '') <> '' and coalesce(trim(account_name), '') <> ''))
);

insert into public.subscription_payment_methods(code, name_ar, sort_order) values
  ('jaib', 'جيب', 10),
  ('jawali', 'جوالي', 20),
  ('kuraimi', 'الكريمي', 30),
  ('onecash', 'ون كاش', 40),
  ('floosak', 'فلوسك', 50);

create table public.subscription_payment_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  plan_code text not null references public.subscription_plans(code),
  billing_period text not null check (billing_period in ('month','quarter','year')),
  method_code text not null references public.subscription_payment_methods(code),
  amount numeric(14,2) not null check (amount > 0),
  currency_code varchar(3) not null check (currency_code in ('YER','SAR','USD')),
  transfer_reference text not null check (char_length(trim(transfer_reference)) between 3 and 60),
  payer_note text check (payer_note is null or char_length(payer_note) <= 300),
  status text not null default 'pending' check (status in ('pending','approved','rejected','cancelled')),
  review_note text check (review_note is null or char_length(review_note) <= 300),
  granted_until timestamptz,
  client_request_id uuid not null,
  created_at timestamptz not null default now(),
  reviewed_at timestamptz,
  unique (user_id, client_request_id)
);
-- The same wallet reference cannot be claimed twice while it is pending or used.
create unique index uq_payment_requests_reference
  on public.subscription_payment_requests(method_code, upper(trim(transfer_reference)))
  where status in ('pending','approved');
create index idx_payment_requests_user on public.subscription_payment_requests(user_id, created_at desc);
create index idx_payment_requests_pending on public.subscription_payment_requests(created_at) where status = 'pending';

alter table public.subscription_payment_methods enable row level security;
alter table public.subscription_payment_requests enable row level security;
revoke all on public.subscription_payment_methods, public.subscription_payment_requests from public, anon, authenticated;
grant select on public.subscription_payment_methods, public.subscription_payment_requests to authenticated;

create policy payment_methods_active_read on public.subscription_payment_methods
for select to authenticated using (is_active);
create policy payment_requests_own_read on public.subscription_payment_requests
for select to authenticated using (user_id = (select auth.uid()));

create function private.billing_period_days(p_period text)
returns integer
language sql
immutable
set search_path = ''
as $$
  select case p_period when 'month' then 30 when 'quarter' then 91 when 'year' then 365 end
$$;

create function public.submit_subscription_payment(
  p_plan_code text,
  p_billing_period text,
  p_method_code text,
  p_amount numeric,
  p_currency_code text,
  p_transfer_reference text,
  p_client_request_id uuid,
  p_payer_note text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_id uuid;
begin
  if v_user is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  if p_client_request_id is null then
    raise exception 'Request id required' using errcode = '22023';
  end if;

  -- A retry after a lost reply gets the same request back.
  select id into v_id from public.subscription_payment_requests
   where user_id = v_user and client_request_id = p_client_request_id;
  if found then return v_id; end if;

  if p_plan_code = 'free' or not exists (
       select 1 from public.subscription_plans where code = p_plan_code and is_public) then
    raise exception 'Unknown plan' using errcode = '22023';
  end if;
  if private.billing_period_days(p_billing_period) is null then
    raise exception 'Invalid billing period' using errcode = '22023';
  end if;
  if not exists (select 1 from public.subscription_payment_methods where code = p_method_code and is_active) then
    raise exception 'Payment method unavailable' using errcode = '22023';
  end if;
  if exists (select 1 from public.account_subscriptions
              where user_id = v_user and plan_code = 'founder' and current_period_end is null) then
    raise exception 'founder_active' using errcode = '55000';
  end if;
  if (select count(*) from public.subscription_payment_requests
       where user_id = v_user and status = 'pending') >= 3 then
    raise exception 'Too many pending payments' using errcode = '54000';
  end if;
  if (select count(*) from public.subscription_payment_requests
       where user_id = v_user and created_at > now() - interval '1 day') >= 5 then
    raise exception 'Daily request limit reached' using errcode = '54000';
  end if;

  begin
    insert into public.subscription_payment_requests(
      user_id, plan_code, billing_period, method_code, amount, currency_code,
      transfer_reference, payer_note, client_request_id)
    values (v_user, p_plan_code, p_billing_period, p_method_code, round(p_amount, 2), upper(p_currency_code),
            trim(p_transfer_reference), nullif(trim(p_payer_note), ''), p_client_request_id)
    returning id into v_id;
  exception when unique_violation then
    raise exception 'Transfer reference already used' using errcode = '23505';
  end;
  return v_id;
end;
$$;

create function public.cancel_subscription_payment(p_request_id uuid)
returns boolean
language sql
security definer
set search_path = ''
as $$
  with cancelled as (
    update public.subscription_payment_requests
       set status = 'cancelled', reviewed_at = now()
     where id = p_request_id and user_id = auth.uid() and status = 'pending'
    returning 1
  )
  select exists (select 1 from cancelled)
$$;

-- Operator decision. Approval extends the subscription by the paid period.
create function public.service_review_subscription_payment(
  p_request_id uuid,
  p_approve boolean,
  p_note text default null
)
returns public.subscription_payment_requests
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req public.subscription_payment_requests;
  v_sub public.account_subscriptions;
begin
  select * into v_req from public.subscription_payment_requests where id = p_request_id for update;
  if not found then
    raise exception 'Payment request not found' using errcode = 'P0002';
  end if;
  if v_req.status <> 'pending' then
    raise exception 'Payment request already reviewed' using errcode = '55000';
  end if;

  if p_approve then
    v_sub := private.extend_subscription(v_req.user_id, v_req.plan_code,
               private.billing_period_days(v_req.billing_period), 'wallet_transfer', 'payment_approved',
               v_req.method_code || ' ' || v_req.transfer_reference);
  end if;

  update public.subscription_payment_requests
     set status = case when p_approve then 'approved' else 'rejected' end,
         review_note = nullif(trim(p_note), ''),
         granted_until = v_sub.current_period_end,
         reviewed_at = now()
   where id = p_request_id
  returning * into v_req;
  return v_req;
end;
$$;

-- ---------- Grants ----------
revoke all on function private.extend_subscription(uuid, text, integer, text, text, text) from public, anon, authenticated;
revoke all on function private.normalize_activation_code(text) from public, anon, authenticated;
revoke all on function private.activation_code_hash(text) from public, anon, authenticated;
revoke all on function private.billing_period_days(text) from public, anon, authenticated;

revoke all on function public.service_create_activation_codes(text, integer, integer, text, text, timestamptz) from public, anon, authenticated;
revoke all on function public.service_revoke_activation_code(text) from public, anon, authenticated;
revoke all on function public.service_review_subscription_payment(uuid, boolean, text) from public, anon, authenticated;
grant execute on function public.service_create_activation_codes(text, integer, integer, text, text, timestamptz) to service_role;
grant execute on function public.service_revoke_activation_code(text) to service_role;
grant execute on function public.service_review_subscription_payment(uuid, boolean, text) to service_role;

revoke all on function public.redeem_activation_code(text) from public, anon;
revoke all on function public.submit_subscription_payment(text, text, text, numeric, text, text, uuid, text) from public, anon;
revoke all on function public.cancel_subscription_payment(uuid) from public, anon;
grant execute on function public.redeem_activation_code(text) to authenticated;
grant execute on function public.submit_subscription_payment(text, text, text, numeric, text, text, uuid, text) to authenticated;
grant execute on function public.cancel_subscription_payment(uuid) to authenticated;

commit;
