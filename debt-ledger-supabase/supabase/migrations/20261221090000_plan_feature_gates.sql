-- Plan feature gates: automatic customer reminders, advanced accounting,
-- the statement watermark and document storage now follow the store owner's
-- plan, alongside the four count limits of 20261220090000.
--
-- As with the count limits, nothing changes while
-- private.subscription_config.enforce_limits is off: every check below
-- allows everything until enforcement is turned on.
--
-- * Automation: the rules stay editable, but process-automation-rules skips
--   customer reminders for stores whose plan lacks "automation" (it asks
--   service_business_plan). Internal alerts such as dispute_sla still run.
--   Writes are not refused, because default rules are installed when a store
--   is created and that must keep working on every plan.
-- * Advanced accounting: post_manual_journal and close_accounting_period
--   refuse with PLN01 when the plan lacks "advanced_accounting". Reading the
--   trial balance stays open: it is the store's own data.
-- * Watermark and storage: read by generate-statement and
--   signed-document-upload through service_business_plan and
--   service_assert_storage_capacity.
-- * business_plan(business) lets every member of a store (not only the
--   owner) see what the store's plan includes, so the app can lock a feature
--   and name the cheapest plan that opens it.

-- ---------- Helpers ----------

-- True when the owner's plan includes a boolean feature. A missing key counts
-- as included; enforcement off allows everything.
create function private.plan_allows(p_owner_user_id uuid, p_feature text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select not coalesce((select enforce_limits from private.subscription_config), false)
      or coalesce((select (p.limits ->> p_feature)::boolean
                     from public.subscription_plans p
                    where p.code = private.effective_plan_code(p_owner_user_id)
                      and jsonb_typeof(p.limits -> p_feature) = 'boolean'), true)
$$;

-- The cheapest public plan whose limits include a boolean feature.
create function private.cheapest_plan_with(p_feature text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select p.code from public.subscription_plans p
   where p.is_public
     and coalesce((p.limits ->> p_feature)::boolean, true)
   order by p.sort_order
   limit 1
$$;

-- Raises plan_feature_unavailable (SQLSTATE PLN01, like the count limits) when
-- the store owner's plan lacks the feature.
create function private.assert_business_feature(p_business_id uuid, p_feature text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_owner uuid;
begin
  select b.owner_user_id into v_owner from public.businesses b where b.id = p_business_id;
  if v_owner is null or private.plan_allows(v_owner, p_feature) then
    return;
  end if;
  raise exception 'plan_feature_unavailable'
    using errcode = 'PLN01',
          detail = jsonb_build_object(
            'feature', p_feature,
            'plan', private.effective_plan_code(v_owner),
            'required_plan', private.cheapest_plan_with(p_feature))::text,
          hint = 'upgrade_plan';
end;
$$;

-- What a store's plan includes. Shared by business_plan and
-- service_business_plan.
create function private.business_plan_info(p_business_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'business_id', b.id,
    'plan_code', v.plan,
    'plan_name_ar', p.name_ar,
    'enforced', coalesce((select enforce_limits from private.subscription_config), false),
    'limits', p.limits,
    'features', jsonb_build_object(
      'automation', private.plan_allows(b.owner_user_id, 'automation'),
      'advanced_accounting', private.plan_allows(b.owner_user_id, 'advanced_accounting'),
      -- The watermark is a cost of the plan, so "allowed" here means the plan
      -- shows it while limits are enforced.
      'statement_watermark',
        coalesce((select enforce_limits from private.subscription_config), false)
        and coalesce((p.limits ->> 'statement_watermark')::boolean, false)),
    'required_plans', jsonb_build_object(
      'automation', private.cheapest_plan_with('automation'),
      'advanced_accounting', private.cheapest_plan_with('advanced_accounting'))
  )
  from public.businesses b
  cross join lateral (select private.effective_plan_code(b.owner_user_id) as plan) v
  join public.subscription_plans p on p.code = v.plan
  where b.id = p_business_id
$$;

-- ---------- For the app ----------

-- Any active member of the store may read what its plan includes.
create function public.business_plan(p_business_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  if not private.is_business_member(p_business_id, null) then
    raise exception 'Not a member of this business' using errcode = '42501';
  end if;
  return private.business_plan_info(p_business_id);
end;
$$;

-- ---------- For Edge Functions (service_role only) ----------

create function public.service_business_plan(p_business_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$ select private.business_plan_info(p_business_id) $$;

-- Raises PLN01 (metric storage_mb) when adding p_new_bytes would take the
-- store past its plan's storage.
create function public.service_assert_storage_capacity(p_business_id uuid, p_new_bytes bigint)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_owner uuid;
  v_used bigint;
begin
  select b.owner_user_id into v_owner from public.businesses b where b.id = p_business_id;
  if v_owner is null then
    return;
  end if;
  select coalesce(sum(f.size_bytes), 0) into v_used
    from public.files f where f.business_id = p_business_id;
  perform private.assert_plan_capacity(
    v_owner, 'storage_mb',
    ceil((v_used + greatest(p_new_bytes, 0)) / 1048576.0)::integer);
end;
$$;

-- ---------- Advanced accounting ----------

create or replace function public.post_manual_journal(
  p_business_id uuid, p_entry_date date, p_description text, p_lines jsonb,
  p_source_reference text default null, p_client_request_id uuid default null,
  p_currency_code text default null)
returns uuid
language plpgsql
set search_path to ''
as $$
begin
  perform private.assert_business_feature(p_business_id, 'advanced_accounting');
  return private.command_post_manual_journal(
    p_business_id, p_entry_date, p_description, p_lines,
    p_source_reference, p_client_request_id, p_currency_code);
end;
$$;

create or replace function public.close_accounting_period(
  p_business_id uuid, p_period_start date, p_period_end date)
returns uuid
language plpgsql
set search_path to ''
as $$
begin
  perform private.assert_business_feature(p_business_id, 'advanced_accounting');
  return private.command_close_accounting_period(p_business_id, p_period_start, p_period_end);
end;
$$;

-- ---------- Grants ----------

revoke all on function private.plan_allows(uuid, text) from public, anon, authenticated;
revoke all on function private.cheapest_plan_with(text) from public, anon, authenticated;
revoke all on function private.business_plan_info(uuid) from public, anon, authenticated;
-- The accounting wrappers are SECURITY INVOKER, so callers need this one.
revoke all on function private.assert_business_feature(uuid, text) from public, anon;
grant execute on function private.assert_business_feature(uuid, text) to authenticated, service_role;

revoke all on function public.business_plan(uuid) from public, anon;
grant execute on function public.business_plan(uuid) to authenticated;

revoke all on function public.service_business_plan(uuid) from public, anon, authenticated;
grant execute on function public.service_business_plan(uuid) to service_role;
revoke all on function public.service_assert_storage_capacity(uuid, bigint) from public, anon, authenticated;
grant execute on function public.service_assert_storage_capacity(uuid, bigint) to service_role;
