-- Admin platform, phase 1: daily work from the panel.
--
-- * Support inbox, wallet payments, activation codes, wallets, finding a
--   person, signing a person out, and granting a subscription.
-- * Every function starts with private.require_staff() and every change (and
--   every opened profile) leaves a record in private.admin_actions.
-- * The payment result now reaches the phone, not only the in-app list.
--
-- Nothing here reads or changes a balance or a ledger entry.
begin;

-- ---------- Helpers ----------
-- Enough of the number to recognise it, not to call it.
create function private.masked_phone(p_phone text)
returns text language sql immutable set search_path = '' as $$
  select case when char_length(coalesce(p_phone, '')) < 8 then null
    else left(p_phone, 5) || repeat('*', char_length(p_phone) - 8) || right(p_phone, 3) end
$$;

create function private.person_name(p_user_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select coalesce(nullif(btrim(p.display_name), ''), nullif(btrim(p.customer_display_name), ''))
    from public.profiles p where p.id = p_user_id
$$;

create function private.required_reason(p_reason text, p_max integer default 500)
returns text language plpgsql immutable set search_path = '' as $$
begin
  if char_length(btrim(coalesce(p_reason, ''))) not between 3 and p_max then
    raise exception 'reason_required' using errcode = '22023';
  end if;
  return btrim(p_reason);
end;
$$;

-- For the few changes a stolen open session must not be able to make.
create function private.require_fresh_code()
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if not exists (
    select 1 from jsonb_array_elements(
        case when jsonb_typeof((select auth.jwt())->'amr') = 'array' then (select auth.jwt())->'amr' else '[]'::jsonb end) a
     where a->>'method' = 'totp'
       and (a->>'timestamp')::numeric > extract(epoch from now() - interval '5 minutes')) then
    raise exception 'code_required' using errcode = '42501';
  end if;
end;
$$;

-- A customer or store account, never a member of the team.
create function private.require_person(p_user_id uuid)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if not exists (select 1 from auth.users u where u.id = p_user_id and u.deleted_at is null) then
    raise exception 'account_not_found' using errcode = 'P0002';
  end if;
  if exists (select 1 from private.platform_staff s where s.user_id = p_user_id) then
    raise exception 'staff_account' using errcode = '42501';
  end if;
end;
$$;

-- ---------- Home ----------
create function public.admin_summary()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_staff();
  return jsonb_build_object(
    'pending_payments', (select count(*) from public.subscription_payment_requests where status = 'pending'),
    'oldest_payment_at', (select min(created_at) from public.subscription_payment_requests where status = 'pending'),
    'open_support', (select count(*) from public.account_service_requests where status in ('pending','in_progress')),
    'oldest_support_at', (select min(created_at) from public.account_service_requests where status in ('pending','in_progress')),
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

-- ---------- Support ----------
-- The answer itself, shared by the app's inbox and the panel.
create function private.apply_support_answer(p_request_id uuid, p_response text, p_close boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_request public.account_service_requests;
  v_text text := pg_catalog.btrim(coalesce(p_response, ''));
  v_response text;
begin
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

create or replace function public.support_answer(p_request_id uuid, p_response text, p_close boolean default true)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_support_agent((select auth.uid())) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  perform private.apply_support_answer(p_request_id, p_response, p_close);
end;
$$;

create function public.admin_support(p_closed boolean default false)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_staff(array['owner','support']);
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', r.id, 'user_id', r.user_id, 'kind', r.kind, 'status', r.status, 'message', r.message,
      'response', r.response, 'created_at', r.created_at, 'handled_at', r.handled_at,
      'name', private.person_name(r.user_id), 'phone', private.masked_phone(u.phone)) order by r.sort_at)
    from (
      select s.*, case when coalesce(p_closed, false)
          then -extract(epoch from s.updated_at) else extract(epoch from s.created_at) end as sort_at
        from public.account_service_requests s
       where (s.status in ('completed','cancelled')) = coalesce(p_closed, false)
       order by sort_at limit 100) r
    left join auth.users u on u.id = r.user_id), '[]'::jsonb);
end;
$$;

create function public.admin_support_answer(p_request_id uuid, p_response text, p_close boolean)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_staff(array['owner','support']);
  perform private.apply_support_answer(p_request_id, p_response, p_close);
  -- The words stay in the request, which its owner can delete; the record
  -- cannot be erased, so it does not copy them.
  perform private.log_admin_action(
    case when btrim(coalesce(p_response, '')) = '' then 'support.close' else 'support.reply' end,
    'support_request', p_request_id::text, null, null, jsonb_build_object('closed', coalesce(p_close, true)));
end;
$$;

-- ---------- Wallet payments ----------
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

  perform private.enqueue_notification(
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
      'workspace', 'merchant',
      'kind', case when p_approve then 'subscription_payment_approved' else 'subscription_payment_rejected' end,
      'plan_code', v_req.plan_code,
      'granted_until', v_req.granted_until
    )
  );

  return v_req;
end;
$$;

-- Pending: longest waiting first. Reviewed: latest first; pass the reviewed_at
-- of the last one shown to read further back.
create function public.admin_payments(p_pending boolean default true, p_before timestamptz default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_staff(array['owner','finance']);
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', r.id, 'user_id', r.user_id, 'name', private.person_name(r.user_id), 'phone', private.masked_phone(u.phone),
      'plan', r.plan_code, 'period', r.billing_period, 'method', m.name_ar, 'amount', r.amount,
      'currency', r.currency_code, 'expected_usd', r.expected_usd, 'reference', r.transfer_reference,
      'payer_note', r.payer_note, 'status', r.status, 'review_note', r.review_note,
      'granted_until', r.granted_until, 'created_at', r.created_at, 'reviewed_at', r.reviewed_at,
      'reviewer', a.actor_name, 'rate', a.new_data->'rate',
      'current_plan', sub.plan_code, 'current_until', sub.current_period_end,
      'approved_before', (select count(*) from public.subscription_payment_requests o
                           where o.user_id = r.user_id and o.status = 'approved' and o.id <> r.id),
      'rejected_before', (select count(*) from public.subscription_payment_requests o
                           where o.user_id = r.user_id and o.status = 'rejected' and o.id <> r.id)) order by r.sort_at)
    from (
      select x.*, case when coalesce(p_pending, true)
          then extract(epoch from x.created_at) else -extract(epoch from x.reviewed_at) end as sort_at
        from public.subscription_payment_requests x
       where case when coalesce(p_pending, true) then x.status = 'pending'
                  else x.status in ('approved','rejected') and (p_before is null or x.reviewed_at < p_before) end
       order by sort_at limit 50) r
    join public.subscription_payment_methods m on m.code = r.method_code
    left join auth.users u on u.id = r.user_id
    left join public.account_subscriptions sub on sub.user_id = r.user_id
    left join lateral (
      select l.actor_name, l.new_data from private.admin_actions l
       where l.target_type = 'payment' and l.target_id = r.id::text order by l.id desc limit 1) a on true), '[]'::jsonb);
end;
$$;

-- p_rate: how much of the transfer's currency one dollar was worth. p_note is
-- shown to the payer on rejection; on approval it stays in the record.
create function public.admin_review_payment(p_request_id uuid, p_approve boolean, p_rate numeric, p_note text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_req public.subscription_payment_requests;
  v_note text := nullif(btrim(coalesce(p_note, '')), '');
  v_rate numeric;
  v_usd numeric;
begin
  perform private.require_staff(array['owner','finance']);
  if p_approve is null then raise exception 'decision_required' using errcode = '22023'; end if;
  select * into v_req from public.subscription_payment_requests where id = p_request_id for update;
  if not found then raise exception 'payment_not_found' using errcode = 'P0002'; end if;
  if v_req.status <> 'pending' then raise exception 'already_reviewed' using errcode = '55000'; end if;

  if p_approve then
    v_rate := case when v_req.currency_code = 'USD' then 1 else p_rate end;
    if v_rate is null or v_rate <= 0 or v_rate > 1000000 then
      raise exception 'rate_required' using errcode = '22023';
    end if;
    v_usd := round(v_req.amount / v_rate, 2);
    -- Less than the price, beyond rounding: allowed, with the reason on record.
    if v_usd < v_req.expected_usd * 0.97 and char_length(coalesce(v_note, '')) < 3 then
      raise exception 'amount_short' using errcode = '22023';
    end if;
  else
    v_note := private.required_reason(p_note, 300);
  end if;

  v_req := public.service_review_subscription_payment(p_request_id, p_approve, case when p_approve then null else v_note end);
  perform private.log_admin_action(
    case when p_approve then 'payment.approve' else 'payment.reject' end, 'payment', p_request_id::text, v_note, null,
    jsonb_strip_nulls(jsonb_build_object('plan', v_req.plan_code, 'period', v_req.billing_period,
      'amount', v_req.amount, 'currency', v_req.currency_code, 'reference', v_req.transfer_reference,
      'rate', v_rate, 'usd', v_usd, 'expected_usd', v_req.expected_usd, 'until', v_req.granted_until)));
  return jsonb_build_object('status', v_req.status, 'granted_until', v_req.granted_until);
end;
$$;

-- ---------- Wallets ----------
create function public.admin_wallets()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_staff(array['owner','finance']);
  return (select coalesce(jsonb_agg(jsonb_build_object(
      'code', code, 'name', name_ar, 'account_name', account_name, 'account_number', account_number,
      'instructions', instructions_ar, 'active', is_active, 'updated_at', updated_at) order by sort_order), '[]'::jsonb)
    from public.subscription_payment_methods);
end;
$$;

-- Where every store sends its money: the owner only, with a code typed now.
create function public.admin_set_wallet(
  p_code text, p_account_name text, p_account_number text, p_instructions text, p_active boolean, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_old public.subscription_payment_methods;
  v_new public.subscription_payment_methods;
  v_reason text;
begin
  perform private.require_staff(array['owner']);
  perform private.require_fresh_code();
  v_reason := private.required_reason(p_reason);
  select * into v_old from public.subscription_payment_methods where code = p_code for update;
  if not found then raise exception 'wallet_not_found' using errcode = 'P0002'; end if;
  if coalesce(p_active, false) and (btrim(coalesce(p_account_name, '')) = '' or btrim(coalesce(p_account_number, '')) = '') then
    raise exception 'wallet_incomplete' using errcode = '22023';
  end if;
  if char_length(coalesce(p_account_name, '')) > 120 or char_length(coalesce(p_account_number, '')) > 60
     or char_length(coalesce(p_instructions, '')) > 500 then
    raise exception 'text_too_long' using errcode = '22023';
  end if;
  update public.subscription_payment_methods
     set account_name = nullif(btrim(p_account_name), ''), account_number = nullif(btrim(p_account_number), ''),
         instructions_ar = nullif(btrim(p_instructions), ''), is_active = coalesce(p_active, false), updated_at = now()
   where code = p_code returning * into v_new;
  perform private.log_admin_action('wallet.update', 'wallet', p_code, v_reason,
    jsonb_build_object('wallet', v_old.name_ar, 'account_name', v_old.account_name, 'account_number', v_old.account_number,
      'instructions', v_old.instructions_ar, 'active', v_old.is_active),
    jsonb_build_object('wallet', v_new.name_ar, 'account_name', v_new.account_name, 'account_number', v_new.account_number,
      'instructions', v_new.instructions_ar, 'active', v_new.is_active));
end;
$$;

-- ---------- Activation codes ----------
create function public.admin_code_batches()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_staff(array['owner','finance']);
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', b.id, 'plan', b.plan_code, 'days', b.duration_days, 'count', b.code_count, 'agent', b.agent_name,
      'note', b.note, 'redeem_before', b.redeem_before, 'created_at', b.created_at,
      'available', c.available, 'redeemed', c.redeemed, 'revoked', c.revoked) order by b.created_at desc)
    from (select * from private.activation_code_batches order by created_at desc limit 200) b
    cross join lateral (
      select count(*) filter (where k.status = 'available') as available,
             count(*) filter (where k.status = 'redeemed') as redeemed,
             count(*) filter (where k.status = 'revoked') as revoked
        from private.activation_codes k where k.batch_id = b.id) c), '[]'::jsonb);
end;
$$;

create function public.admin_batch_codes(p_batch_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_staff(array['owner','finance']);
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', c.id, 'last4', c.code_last4, 'status', c.status,
      'redeemed_at', c.redeemed_at, 'redeemed_by', private.person_name(c.redeemed_by)) order by c.status, c.code_last4)
      from private.activation_codes c where c.batch_id = p_batch_id), '[]'::jsonb);
end;
$$;

-- The only time the codes themselves are readable; the record keeps the batch.
create function public.admin_create_codes(
  p_plan text, p_days integer, p_count integer, p_agent text, p_note text default null, p_redeem_before timestamptz default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_role text := private.require_staff(array['owner','finance']);
  v_batch uuid;
  v_codes jsonb;
begin
  if p_days is null or p_days not between 1 and 1100 then raise exception 'invalid_days' using errcode = '22023'; end if;
  if p_count is null or p_count not between 1 and 500 then raise exception 'invalid_count' using errcode = '22023'; end if;
  if char_length(btrim(coalesce(p_agent, ''))) not between 2 and 120 then raise exception 'agent_required' using errcode = '22023'; end if;
  if char_length(coalesce(p_note, '')) > 500 then raise exception 'text_too_long' using errcode = '22023'; end if;
  if p_redeem_before is not null and p_redeem_before <= now() then raise exception 'date_passed' using errcode = '22023'; end if;
  if not exists (select 1 from public.subscription_plans where code = p_plan and is_public and code <> 'free') then
    raise exception 'invalid_plan' using errcode = '22023';
  end if;
  if v_role <> 'owner' then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('admin-codes:' || (select auth.uid())::text, 0));
    if p_count + coalesce((select sum((a.new_data->>'count')::integer) from private.admin_actions a
         where a.actor_user_id = (select auth.uid()) and a.action = 'codes.create'
           and a.created_at > now() - interval '24 hours'), 0) > 500 then
      raise exception 'daily_limit' using errcode = '54000';
    end if;
  end if;
  select (array_agg(c.batch_id))[1], jsonb_agg(c.code) into v_batch, v_codes
    from public.service_create_activation_codes(p_plan, p_days, p_count, p_agent, p_note, p_redeem_before) c;
  perform private.log_admin_action('codes.create', 'code_batch', v_batch::text, p_note, null,
    jsonb_strip_nulls(jsonb_build_object('plan', p_plan, 'days', p_days, 'count', p_count, 'agent', btrim(p_agent),
      'redeem_before', p_redeem_before)));
  return jsonb_build_object('batch_id', v_batch, 'codes', v_codes);
end;
$$;

-- One code, or with no code given every unused code of the batch.
create function public.admin_revoke_codes(p_batch_id uuid, p_code_id uuid, p_reason text)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_reason text;
  v_count integer;
begin
  perform private.require_staff(array['owner','finance']);
  v_reason := private.required_reason(p_reason);
  update private.activation_codes set status = 'revoked'
   where batch_id = p_batch_id and (p_code_id is null or id = p_code_id) and status = 'available';
  get diagnostics v_count = row_count;
  if v_count = 0 then raise exception 'nothing_to_revoke' using errcode = '55000'; end if;
  perform private.log_admin_action('codes.revoke', 'code_batch', p_batch_id::text, v_reason, null,
    (select jsonb_strip_nulls(jsonb_build_object('agent', b.agent_name, 'count', v_count,
        'last4', (select c.code_last4 from private.activation_codes c where c.id = p_code_id)))
       from private.activation_code_batches b where b.id = p_batch_id));
  return v_count;
end;
$$;

-- ---------- People ----------
-- By name, store name, or at least six digits of the phone.
create function public.admin_search(p_query text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_text text := lower(btrim(coalesce(p_query, '')));
  v_digits text := ltrim(regexp_replace(translate(v_text, '٠١٢٣٤٥٦٧٨٩', '0123456789'), '\D', '', 'g'), '0');
begin
  perform private.require_staff(array['owner','finance','support']);
  if char_length(v_text) < 2 then return '[]'::jsonb; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', f.id, 'name', private.person_name(f.id), 'phone', private.masked_phone(f.phone),
      'plan', private.effective_plan_code(f.id), 'created_at', f.created_at, 'last_sign_in_at', f.last_sign_in_at,
      'stores', (select coalesce(jsonb_agg(b.name order by b.created_at), '[]'::jsonb)
                   from public.businesses b where b.owner_user_id = f.id and b.status <> 'closed')) order by f.last_sign_in_at desc nulls last)
    from (
      select u.id, u.phone, u.created_at, u.last_sign_in_at from auth.users u
        left join public.profiles p on p.id = u.id
       where u.deleted_at is null
         and not exists (select 1 from private.platform_staff s where s.user_id = u.id)
         and (strpos(lower(coalesce(p.display_name, '')), v_text) > 0
           or strpos(lower(coalesce(p.customer_display_name, '')), v_text) > 0
           or exists (select 1 from public.businesses b where b.owner_user_id = u.id and strpos(lower(b.name), v_text) > 0)
           or (char_length(v_digits) >= 6 and strpos(coalesce(u.phone, ''), v_digits) > 0))
       order by u.last_sign_in_at desc nulls last limit 30) f), '[]'::jsonb);
end;
$$;

-- Opening a person shows the full number, so it is recorded. No balances.
create function public.admin_person(p_user_id uuid)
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
      'plan', private.effective_plan_code(u.id), 'subscribed_plan', a.plan_code, 'source', a.source,
      'until', a.current_period_end,
      'stores', (select coalesce(jsonb_agg(jsonb_build_object('name', b.name, 'city', b.city, 'status', b.status,
                    'created_at', b.created_at,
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

create function public.admin_sign_out_person(p_user_id uuid, p_reason text)
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_reason text;
  v_count integer;
begin
  perform private.require_staff(array['owner','support']);
  v_reason := private.required_reason(p_reason);
  perform private.require_person(p_user_id);
  v_count := public.service_revoke_user_sessions(p_user_id);
  perform private.log_admin_action('person.sign_out', 'person', p_user_id::text, v_reason, null,
    jsonb_build_object('count', v_count));
  return v_count;
end;
$$;

-- Sets the plan and its end date. Finance may only add: up to 90 days from
-- today, never ending or lowering what the person already has.
create function public.admin_grant_subscription(p_user_id uuid, p_plan text, p_until timestamptz, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_role text := private.require_staff(array['owner','finance']);
  v_reason text;
  v_old public.account_subscriptions;
  v_new public.account_subscriptions;
begin
  v_reason := private.required_reason(p_reason);
  perform private.require_person(p_user_id);
  if not exists (select 1 from public.subscription_plans where code = p_plan and is_public and code <> 'free') then
    raise exception 'invalid_plan' using errcode = '22023';
  end if;
  if p_until is null or p_until <= now() or p_until > now() + interval '1100 days' then
    raise exception 'invalid_date' using errcode = '22023';
  end if;
  select * into v_old from public.account_subscriptions where user_id = p_user_id for update;
  if v_role <> 'owner' and (
       p_until > now() + interval '91 days'
    or (v_old.user_id is not null and v_old.current_period_end is null and v_old.plan_code <> 'free')
    or (v_old.current_period_end > now() and (v_old.current_period_end > p_until
        or (select sort_order from public.subscription_plans where code = v_old.plan_code)
         > (select sort_order from public.subscription_plans where code = p_plan)))) then
    raise exception 'owner_only' using errcode = '42501';
  end if;
  v_new := public.service_grant_subscription(p_user_id, p_plan, p_until, 'manual', v_reason);
  perform private.log_admin_action('subscription.grant', 'person', p_user_id::text, v_reason,
    case when v_old.user_id is not null then jsonb_build_object('plan', v_old.plan_code, 'until', v_old.current_period_end) end,
    jsonb_build_object('plan', v_new.plan_code, 'until', v_new.current_period_end));
end;
$$;

-- ---------- The record, now with who it was about ----------
-- The name is looked up when read, so the record itself keeps no copy of it.
create or replace function public.admin_action_log(p_before bigint default null, p_limit integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_staff(array['owner','auditor']);
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', a.id, 'actor_name', a.actor_name, 'actor_role', a.actor_role, 'action', a.action,
      'target_type', a.target_type, 'target_id', a.target_id, 'reason', a.reason,
      'target_name', private.person_name(case a.target_type
        when 'person' then private.try_uuid(a.target_id)
        when 'payment' then (select r.user_id from public.subscription_payment_requests r where r.id = private.try_uuid(a.target_id))
        when 'support_request' then (select r.user_id from public.account_service_requests r where r.id = private.try_uuid(a.target_id))
      end),
      'old_data', a.old_data, 'new_data', a.new_data, 'created_at', a.created_at) order by a.id desc)
    from (select * from private.admin_actions
           where p_before is null or id < p_before
           order by id desc limit greatest(1, least(coalesce(p_limit, 50), 200))) a), '[]'::jsonb);
end;
$$;

-- ---------- Grants ----------
do $$
declare f regprocedure;
begin
  for f in select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'private' and p.proname in
              ('masked_phone','person_name','required_reason','require_fresh_code','require_person','apply_support_answer') loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
  for f in select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname in
              ('admin_summary','admin_support','admin_support_answer','admin_payments','admin_review_payment','admin_wallets',
               'admin_set_wallet','admin_code_batches','admin_batch_codes','admin_create_codes','admin_revoke_codes',
               'admin_search','admin_person','admin_sign_out_person','admin_grant_subscription') loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

notify pgrst, 'reload schema';
commit;
