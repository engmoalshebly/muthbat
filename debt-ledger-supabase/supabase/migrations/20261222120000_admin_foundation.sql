-- Admin platform, phase 0: who the platform staff are, how the server knows
-- it is really them, and a record of what they did.
--
-- * private.platform_staff: one role per staff account. A staff account is
--   separate from a person's own store or customer account.
-- * private.admin_actions: append-only. Written in the same transaction as the
--   action, so an action that cannot be recorded does not happen.
-- * private.require_staff(): the first line of every admin_* function. It asks
--   for an active staff row, a second factor (aal2), a session that still
--   exists and is under 12 hours old, and the right role.
--
-- Admins never change balances or ledger entries; no function here does.
begin;

create table private.platform_staff (
  user_id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null check (char_length(btrim(display_name)) between 2 and 120),
  role text not null check (role in ('owner','finance','support','auditor')),
  is_active boolean not null default true,
  added_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table private.platform_staff enable row level security;
revoke all on private.platform_staff from public, anon, authenticated;

create table private.admin_actions (
  id bigint generated always as identity primary key,
  -- No foreign key: the record outlives the account. Null means the operator
  -- acted through the database, without a signed-in person.
  actor_user_id uuid,
  actor_name text,
  actor_role text not null,
  action text not null check (action ~ '^[a-z_.]{3,60}$'),
  target_type text,
  target_id text,
  reason text check (reason is null or char_length(reason) <= 500),
  old_data jsonb,
  new_data jsonb,
  created_at timestamptz not null default now()
);
create index idx_admin_actions_actor on private.admin_actions(actor_user_id, id desc);
create index idx_admin_actions_target on private.admin_actions(target_type, target_id, id desc);
alter table private.admin_actions enable row level security;
revoke all on private.admin_actions from public, anon, authenticated, service_role;
create trigger trg_admin_actions_immutable before update or delete on private.admin_actions
  for each row execute function private.prevent_update_delete();
create trigger trg_admin_actions_no_truncate before truncate on private.admin_actions
  for each statement execute function private.prevent_update_delete();

-- ---------- Guard ----------
create function private.require_staff(p_roles text[] default null)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_claims jsonb := coalesce((select auth.jwt()), '{}'::jsonb);
  v_role text;
  v_session_started timestamptz;
begin
  select s.role into v_role
    from private.platform_staff s
    join auth.users u on u.id = s.user_id
   where s.user_id = v_user and s.is_active
     and u.deleted_at is null
     and (u.banned_until is null or u.banned_until <= now());
  if v_role is null then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  if coalesce(v_claims->>'aal', '') <> 'aal2' then
    raise exception 'mfa_required' using errcode = '42501';
  end if;
  -- Access tokens outlive a sign-out by up to 15 minutes; the session row
  -- does not.
  select s.created_at into v_session_started
    from auth.sessions s
   where s.id = private.try_uuid(v_claims->>'session_id') and s.user_id = v_user;
  if v_session_started is null or v_session_started < now() - interval '12 hours' then
    raise exception 'session_expired' using errcode = '42501';
  end if;
  if p_roles is not null and not (v_role = any(p_roles)) then
    raise exception 'role_denied' using errcode = '42501';
  end if;
  return v_role;
end;
$$;

create function private.log_admin_action(
  p_action text,
  p_target_type text default null,
  p_target_id text default null,
  p_reason text default null,
  p_old jsonb default null,
  p_new jsonb default null
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_staff private.platform_staff;
  v_id bigint;
begin
  select * into v_staff from private.platform_staff where user_id = v_user;
  insert into private.admin_actions(actor_user_id, actor_name, actor_role, action, target_type, target_id, reason, old_data, new_data)
  values (v_user, v_staff.display_name, coalesce(v_staff.role, 'operator'), p_action, p_target_type, p_target_id,
          nullif(btrim(p_reason), ''), p_old, p_new)
  returning id into v_id;
  return v_id;
end;
$$;

-- ---------- Staff changes (shared by the panel and the operator) ----------
create function private.apply_staff_change(
  p_phone text,
  p_name text,
  p_role text,
  p_active boolean,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid;
  v_old private.platform_staff;
  v_new private.platform_staff;
begin
  if p_role is null or p_role not in ('owner','finance','support','auditor') then
    raise exception 'invalid_role' using errcode = '22023';
  end if;
  if char_length(btrim(coalesce(p_name, ''))) not between 2 and 120 then
    raise exception 'invalid_name' using errcode = '22023';
  end if;
  if char_length(btrim(coalesce(p_reason, ''))) not between 3 and 500 then
    raise exception 'reason_required' using errcode = '22023';
  end if;
  select u.id into v_user from auth.users u
   where u.phone = pg_catalog.regexp_replace(coalesce(p_phone, ''), '\D', '', 'g')
     and u.phone <> '' and u.deleted_at is null;
  if v_user is null then
    raise exception 'account_not_found' using errcode = 'P0002';
  end if;
  if v_user = (select auth.uid()) then
    raise exception 'own_role' using errcode = '42501';
  end if;

  select * into v_old from private.platform_staff where user_id = v_user for update;
  if coalesce(p_active, true) and (
       exists (select 1 from public.business_members m where m.user_id = v_user and m.status = 'active')
    or exists (select 1 from public.businesses b where b.owner_user_id = v_user and b.status <> 'closed')
    or exists (select 1 from public.customers c
                 join public.business_customers bc on bc.customer_id = c.id
                where c.user_id = v_user and bc.link_status = 'linked')) then
    raise exception 'personal_account' using errcode = '22023';
  end if;

  insert into private.platform_staff(user_id, display_name, role, is_active, added_by)
  values (v_user, btrim(p_name), p_role, coalesce(p_active, true), (select auth.uid()))
  on conflict (user_id) do update
    set display_name = excluded.display_name, role = excluded.role,
        is_active = excluded.is_active, updated_at = now()
  returning * into v_new;

  if not exists (select 1 from private.platform_staff where role = 'owner' and is_active) then
    raise exception 'last_owner' using errcode = '55000';
  end if;

  perform private.log_admin_action(
    case when v_old.user_id is null then 'staff.add' else 'staff.update' end,
    'staff', v_user::text, p_reason,
    case when v_old.user_id is null then null else
      jsonb_build_object('name', v_old.display_name, 'role', v_old.role, 'active', v_old.is_active) end,
    jsonb_build_object('name', v_new.display_name, 'role', v_new.role, 'active', v_new.is_active));
  return v_user;
end;
$$;

revoke all on function private.require_staff(text[]) from public, anon, authenticated;
revoke all on function private.log_admin_action(text, text, text, text, jsonb, jsonb) from public, anon, authenticated;
revoke all on function private.apply_staff_change(text, text, text, boolean, text) from public, anon, authenticated;

-- ---------- Panel functions ----------
-- Who is signed in. The only admin function that answers before the second
-- factor, so the page knows whether to ask for one.
create function public.admin_me()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select jsonb_build_object('staff', true, 'name', s.display_name, 'role', s.role,
             'mfa', coalesce((select auth.jwt())->>'aal', '') = 'aal2')
      from private.platform_staff s
     where s.user_id = (select auth.uid()) and s.is_active),
    jsonb_build_object('staff', false))
$$;

-- Called once the second factor is accepted; one record per session.
create function public.admin_start_session()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare v_session text := (select auth.jwt())->>'session_id';
begin
  perform private.require_staff();
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('admin-session:' || v_session, 0));
  if not exists (select 1 from private.admin_actions
                  where action = 'session.start' and target_type = 'session' and target_id = v_session) then
    perform private.log_admin_action('session.start', 'session', v_session);
  end if;
end;
$$;

create function public.admin_list_staff()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_staff(array['owner']);
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'user_id', s.user_id, 'name', s.display_name, 'role', s.role, 'active', s.is_active,
      'phone', u.phone, 'created_at', s.created_at, 'last_sign_in_at', u.last_sign_in_at,
      'mfa', exists (select 1 from auth.mfa_factors f where f.user_id = s.user_id and f.status = 'verified'),
      'is_me', s.user_id = (select auth.uid())) order by s.is_active desc, s.created_at)
    from private.platform_staff s join auth.users u on u.id = s.user_id), '[]'::jsonb);
end;
$$;

create function public.admin_set_staff(p_phone text, p_name text, p_role text, p_active boolean, p_reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- One change at a time: two owners cannot remove each other at once, and a
  -- removed owner waiting here is checked again after the wait.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('platform-staff', 0));
  perform private.require_staff(array['owner']);
  perform private.apply_staff_change(p_phone, p_name, p_role, p_active, p_reason);
end;
$$;

-- Newest first. Pass the smallest id already shown to read further back.
create function public.admin_action_log(p_before bigint default null, p_limit integer default 50)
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
      'old_data', a.old_data, 'new_data', a.new_data, 'created_at', a.created_at) order by a.id desc)
    from (select * from private.admin_actions
           where p_before is null or id < p_before
           order by id desc limit greatest(1, least(coalesce(p_limit, 50), 200))) a), '[]'::jsonb);
end;
$$;

-- ---------- Operator: the first owner, and recovery ----------
create function public.service_set_platform_staff(
  p_phone text, p_name text, p_role text, p_active boolean default true, p_reason text default 'operator')
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('platform-staff', 0));
  return private.apply_staff_change(p_phone, p_name, p_role, p_active, p_reason);
end;
$$;

revoke all on function public.admin_me() from public, anon;
revoke all on function public.admin_start_session() from public, anon;
revoke all on function public.admin_list_staff() from public, anon;
revoke all on function public.admin_set_staff(text, text, text, boolean, text) from public, anon;
revoke all on function public.admin_action_log(bigint, integer) from public, anon;
revoke all on function public.service_set_platform_staff(text, text, text, boolean, text) from public, anon, authenticated;
grant execute on function public.admin_me() to authenticated;
grant execute on function public.admin_start_session() to authenticated;
grant execute on function public.admin_list_staff() to authenticated;
grant execute on function public.admin_set_staff(text, text, text, boolean, text) to authenticated;
grant execute on function public.admin_action_log(bigint, integer) to authenticated;
grant execute on function public.service_set_platform_staff(text, text, text, boolean, text) to service_role;

notify pgrst, 'reload schema';
commit;
