-- A customer may let the stores linked to them see the name, photo and city of
-- their account. One answer covers every linked store, it is off until given,
-- and the server alone applies it.
begin;

create table private.customer_profile_sharing (
  user_id uuid primary key references auth.users(id) on delete cascade,
  shared boolean not null,
  granted_at timestamptz,
  withdrawn_at timestamptz,
  text_version text not null check (char_length(btrim(text_version)) between 1 and 20),
  -- When the person chose, which may be long before a phone could send it.
  decided_at timestamptz not null,
  updated_at timestamptz not null default now()
);
alter table private.customer_profile_sharing enable row level security;
revoke all on private.customer_profile_sharing from public, anon, authenticated;

create function public.my_profile_sharing()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_user uuid := (select auth.uid());
  v_shared boolean;
begin
  if v_user is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  select s.shared into v_shared from private.customer_profile_sharing s where s.user_id = v_user;
  return pg_catalog.jsonb_build_object('answered', v_shared is not null, 'shared', coalesce(v_shared, false));
end;
$$;

-- [p_seconds_ago] is how long the choice waited on the phone. A choice older
-- than the stored one is passed over. Returns what holds now.
create function public.set_profile_sharing(p_shared boolean, p_text_version text, p_seconds_ago integer default 0)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := (select auth.uid());
  v_decided timestamptz := pg_catalog.now()
    - pg_catalog.make_interval(secs => greatest(coalesce(p_seconds_ago, 0), 0));
begin
  if v_user is null
     or not exists (select 1 from public.profiles p where p.id = v_user and p.status = 'active')
     or private.current_customer_id() is null then
    raise exception 'An active customer account is required' using errcode = '42501';
  end if;
  if p_shared is null or p_text_version is null
     or char_length(pg_catalog.btrim(p_text_version)) not between 1 and 20 then
    raise exception 'An answer and its text version are required' using errcode = '22023';
  end if;
  insert into private.customer_profile_sharing as s (user_id, shared, granted_at, text_version, decided_at)
  values (v_user, p_shared, case when p_shared then v_decided end, pg_catalog.btrim(p_text_version), v_decided)
  on conflict (user_id) do update
     set shared = excluded.shared,
         granted_at = case when excluded.shared and not s.shared then v_decided else s.granted_at end,
         withdrawn_at = case when excluded.shared then null
                             when s.shared then v_decided else s.withdrawn_at end,
         text_version = case when s.shared <> excluded.shared then excluded.text_version else s.text_version end,
         decided_at = excluded.decided_at,
         updated_at = pg_catalog.now()
   where excluded.decided_at >= s.decided_at;
  return (select s.shared from private.customer_profile_sharing s where s.user_id = v_user);
end;
$$;

-- The account behind a store's customer, only while every condition holds.
create function private.shared_customer_user(p_business_customer_id uuid)
returns uuid language sql stable security definer set search_path = '' as $$
  select c.user_id
    from public.business_customers bc
    join public.businesses b on b.id = bc.business_id
    join public.customers c on c.id = bc.customer_id
    join public.profiles p on p.id = c.user_id
    join private.customer_profile_sharing s on s.user_id = c.user_id
   where bc.id = p_business_customer_id
     and bc.link_status = 'linked' and not bc.is_archived
     and b.status = 'active' and c.status = 'active' and p.status = 'active'
     and s.shared
$$;

create function public.store_customer_profile(p_business_customer_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_business uuid;
  v_user uuid;
begin
  select bc.business_id into v_business from public.business_customers bc where bc.id = p_business_customer_id;
  if v_business is null or not private.is_business_member(v_business) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  v_user := private.shared_customer_user(p_business_customer_id);
  if v_user is null then
    return pg_catalog.jsonb_build_object('shared', false);
  end if;
  return (select pg_catalog.jsonb_build_object(
      'shared', true,
      'account_name', coalesce(p.customer_display_name, p.display_name),
      'city', p.customer_city,
      'avatar_path', p.avatar_path)
    from public.profiles p where p.id = v_user);
end;
$$;

-- Only the photo in use now, not the person's other files.
create function private.can_view_shared_avatar(p_name text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1
      from public.profiles p
      join public.customers c on c.user_id = p.id
      join public.business_customers bc on bc.customer_id = c.id
     where p.id = private.try_uuid(pg_catalog.split_part(p_name, '/', 1))
       and p.avatar_path = p_name
       and private.is_business_member(bc.business_id)
       and private.shared_customer_user(bc.id) = p.id)
$$;
create policy avatars_linked_store_select on storage.objects
for select to authenticated
using (bucket_id = 'avatars' and private.can_view_shared_avatar(name));

-- Closing an account keeps the auth row, so the cascade alone is not enough.
create function private.clear_closed_account_sharing()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  delete from private.customer_profile_sharing where user_id = new.user_id;
  return new;
end;
$$;
create trigger trg_closed_account_sharing after insert on private.account_deletions
for each row execute function private.clear_closed_account_sharing();

revoke all on function public.my_profile_sharing() from public, anon, authenticated;
revoke all on function public.set_profile_sharing(boolean, text, integer) from public, anon, authenticated;
revoke all on function public.store_customer_profile(uuid) from public, anon, authenticated;
revoke all on function private.shared_customer_user(uuid) from public, anon, authenticated;
revoke all on function private.can_view_shared_avatar(text) from public, anon, authenticated;
revoke all on function private.clear_closed_account_sharing() from public, anon, authenticated;
grant execute on function public.my_profile_sharing() to authenticated;
grant execute on function public.set_profile_sharing(boolean, text, integer) to authenticated;
grant execute on function public.store_customer_profile(uuid) to authenticated;
grant execute on function private.can_view_shared_avatar(text) to authenticated;

-- The person's copy of their data includes this permission.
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
    'profile_sharing', (
      select pg_catalog.jsonb_build_object(
        'shared', ps.shared, 'granted_at', ps.granted_at, 'withdrawn_at', ps.withdrawn_at)
      from private.customer_profile_sharing ps where ps.user_id = v_user),
    'notification_preferences', (
      select pg_catalog.to_jsonb(np) - 'user_id'
      from public.notification_preferences np where np.user_id = v_user)
  ) into v_result;
  return v_result;
end;
$function$;

commit;
