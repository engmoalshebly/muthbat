-- Subscription changes that keep paid time safe:
-- 1) Upgrading converts the paid days left on the old plan into days on the
--    new one, by monthly USD price, instead of dropping them.
-- 2) A lower plan can't replace a higher plan that is still running
--    ('higher_plan_active'), whether by code, wallet request or approval.
-- 3) Wallet requests record the plan's USD price when sent (expected_usd), so
--    the operator can check the amount.
-- 4) The owner gets a notification when a wallet payment is approved or
--    rejected.
-- 5) Statement counting is limited to 'business_customer' statements.
--
-- Every function keeps its signature, so create or replace keeps its grants.
begin;

-- ---------- Defensive statement scope filter ----------
create or replace function private.enforce_statement_capacity()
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
  if new.scope <> 'business_customer' or new.business_id is null then return new; end if;
  if not coalesce((select enforce_limits from private.subscription_config), false) then
    return new;
  end if;

  select owner_user_id, timezone into v_owner, v_tz from public.businesses where id = new.business_id;
  perform pg_advisory_xact_lock(hashtextextended('plan:statements:' || new.business_id::text, 0));
  select count(*)::integer into v_count
    from public.statements
   where business_id = new.business_id
     and scope = 'business_customer'
     and created_at >= (date_trunc('month', now() at time zone v_tz) at time zone v_tz);

  perform private.assert_plan_capacity(v_owner, 'statements_per_month', v_count + 1);
  return new;
end;
$$;

create or replace function public.my_subscription()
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
                                     and s.scope = 'business_customer'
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

-- ---------- Upgrade proration & downgrade protection ----------
create or replace function private.extend_subscription(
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
  v_old_plan public.subscription_plans;
  v_new_plan public.subscription_plans;
  v_remaining_days numeric;
  v_old_price numeric;
  v_new_price numeric;
  v_credit_days integer := 0;
  v_end timestamptz;
begin
  if p_days is null or p_days < 1 or p_days > 1100 then
    raise exception 'Invalid duration' using errcode = '22023';
  end if;
  select * into v_new_plan from public.subscription_plans where code = p_plan_code and is_public;
  if not found then
    raise exception 'Unknown plan' using errcode = '22023';
  end if;

  select * into v_old from public.account_subscriptions where user_id = p_user_id for update;
  if v_old.plan_code = 'founder' and v_old.current_period_end is null then
    raise exception 'founder_active' using errcode = '55000';
  end if;

  if v_old.plan_code is not null
     and v_old.plan_code <> p_plan_code
     and v_old.current_period_end is not null
     and v_old.current_period_end > now() then
    select * into v_old_plan from public.subscription_plans where code = v_old.plan_code;
    if v_old_plan.sort_order > v_new_plan.sort_order then
      raise exception 'higher_plan_active' using errcode = '55000';
    end if;
    -- Convert remaining paid days proportionally by monthly USD price so upgrading never wastes paid time.
    v_old_price := (v_old_plan.prices #>> '{USD,month}')::numeric;
    v_new_price := (v_new_plan.prices #>> '{USD,month}')::numeric;
    v_remaining_days := extract(epoch from (v_old.current_period_end - now())) / 86400.0;
    if v_old_price is not null and v_old_price > 0
       and v_new_price is not null and v_new_price > 0
       and v_remaining_days > 0 then
      v_credit_days := greatest(1, ceil(v_remaining_days * (v_old_price / v_new_price))::integer);
    end if;
  end if;

  v_end := case
    when v_old.plan_code = p_plan_code and v_old.current_period_end > now()
      then v_old.current_period_end + make_interval(days => p_days)
    else now() + make_interval(days => p_days + v_credit_days)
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
  values (p_user_id, p_event, v_old.plan_code, p_plan_code, v_end, p_source,
          case when v_credit_days > 0
               then coalesce(p_note || ' | ', '') || 'upgrade_credit_days=' || v_credit_days
               else p_note end);
  return v_new;
end;
$$;

create or replace function public.redeem_activation_code(p_code text)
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
  v_old public.account_subscriptions;
  v_old_sort smallint;
  v_new_sort smallint;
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

  select * into v_old from public.account_subscriptions where user_id = v_user;
  if v_old.plan_code = 'founder' and v_old.current_period_end is null then
    return jsonb_build_object('ok', false, 'error', 'founder_active');
  end if;
  if v_old.plan_code is not null
     and v_old.plan_code <> v_batch.plan_code
     and v_old.current_period_end is not null
     and v_old.current_period_end > now() then
    select sort_order into v_old_sort from public.subscription_plans where code = v_old.plan_code;
    select sort_order into v_new_sort from public.subscription_plans where code = v_batch.plan_code;
    if v_old_sort > v_new_sort then
      return jsonb_build_object('ok', false, 'error', 'higher_plan_active');
    end if;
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

-- ---------- Expected USD snapshot & operator notifications ----------
alter table public.subscription_payment_requests
  add column if not exists expected_usd numeric(14,2);

create or replace function public.submit_subscription_payment(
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
  v_plan public.subscription_plans;
  v_old public.account_subscriptions;
  v_old_sort smallint;
  v_expected_usd numeric(14,2);
begin
  if v_user is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  if p_client_request_id is null then
    raise exception 'Request id required' using errcode = '22023';
  end if;

  select id into v_id from public.subscription_payment_requests
   where user_id = v_user and client_request_id = p_client_request_id;
  if found then return v_id; end if;

  if p_plan_code = 'free' then
    raise exception 'Unknown plan' using errcode = '22023';
  end if;
  select * into v_plan from public.subscription_plans where code = p_plan_code and is_public;
  if not found then
    raise exception 'Unknown plan' using errcode = '22023';
  end if;
  if private.billing_period_days(p_billing_period) is null then
    raise exception 'Invalid billing period' using errcode = '22023';
  end if;
  if not exists (select 1 from public.subscription_payment_methods where code = p_method_code and is_active) then
    raise exception 'Payment method unavailable' using errcode = '22023';
  end if;

  select * into v_old from public.account_subscriptions where user_id = v_user;
  if v_old.plan_code = 'founder' and v_old.current_period_end is null then
    raise exception 'founder_active' using errcode = '55000';
  end if;
  if v_old.plan_code is not null
     and v_old.plan_code <> p_plan_code
     and v_old.current_period_end is not null
     and v_old.current_period_end > now() then
    select sort_order into v_old_sort from public.subscription_plans where code = v_old.plan_code;
    if v_old_sort > v_plan.sort_order then
      raise exception 'higher_plan_active' using errcode = '55000';
    end if;
  end if;

  if (select count(*) from public.subscription_payment_requests
       where user_id = v_user and status = 'pending') >= 3 then
    raise exception 'Too many pending payments' using errcode = '54000';
  end if;
  if (select count(*) from public.subscription_payment_requests
       where user_id = v_user and created_at > now() - interval '1 day') >= 5 then
    raise exception 'Daily request limit reached' using errcode = '54000';
  end if;

  v_expected_usd := (v_plan.prices #>> array['USD', p_billing_period])::numeric(14,2);

  begin
    insert into public.subscription_payment_requests(
      user_id, plan_code, billing_period, method_code, amount, currency_code,
      expected_usd, transfer_reference, payer_note, client_request_id)
    values (v_user, p_plan_code, p_billing_period, p_method_code, round(p_amount, 2), upper(p_currency_code),
            v_expected_usd, trim(p_transfer_reference), nullif(trim(p_payer_note), ''), p_client_request_id)
    returning id into v_id;
  exception when unique_violation then
    raise exception 'Transfer reference already used' using errcode = '23505';
  end;
  return v_id;
end;
$$;

create or replace function public.service_review_subscription_payment(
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
  v_plan_name text;
begin
  select * into v_req from public.subscription_payment_requests where id = p_request_id for update;
  if not found then
    raise exception 'Payment request not found' using errcode = 'P0002';
  end if;
  if v_req.status <> 'pending' then
    raise exception 'Payment request already reviewed' using errcode = '55000';
  end if;

  select name_ar into v_plan_name from public.subscription_plans where code = v_req.plan_code;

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

  insert into public.notifications(user_id, type, title, body, entity_type, entity_id, data)
  values (
    v_req.user_id,
    'system',
    case when p_approve then 'تم تفعيل اشتراكك' else 'تعذر تأكيد طلب الاشتراك' end,
    case when p_approve
         then 'تم اعتماد التحويل وتفعيل خطة «' || coalesce(v_plan_name, v_req.plan_code) || '».'
         else 'لم نتمكن من تأكيد التحويل (' || v_req.transfer_reference || ').' ||
              case when nullif(trim(p_note), '') is not null then ' السبب: ' || trim(p_note) else '' end
    end,
    'subscription_payment_request',
    v_req.id,
    jsonb_build_object(
      'kind', case when p_approve then 'subscription_payment_approved' else 'subscription_payment_rejected' end,
      'plan_code', v_req.plan_code,
      'granted_until', v_req.granted_until
    )
  );

  return v_req;
end;
$$;

commit;
