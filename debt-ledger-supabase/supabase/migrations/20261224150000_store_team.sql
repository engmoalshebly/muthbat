-- Store staff, switched back on with a stricter design than the first one:
-- only the owner manages them, a person is invited by phone and accepts from
-- their own account, and the owner is never told whether a number is
-- registered. People suspended when teams were switched off stay suspended.
begin;

alter table public.business_member_invites
  alter column target_user_id drop not null,
  add column target_phone text check (target_phone ~ '^\+[1-9][0-9]{7,14}$'),
  add column invited_name text check (char_length(invited_name) between 2 and 80);
create unique index uq_pending_store_invite_phone
  on public.business_member_invites(business_id, target_phone) where status = 'pending';
create index idx_store_invites_phone
  on public.business_member_invites(target_phone) where status = 'pending';

-- A member reads their own active membership; the owner's list has its own function.
drop policy if exists business_members_select_owner_only on public.business_members;
drop policy if exists business_members_select_own on public.business_members;
create policy business_members_select_own on public.business_members for select to authenticated
using (user_id = (select auth.uid()) and status = 'active');

create function private.assert_store_owner(p_business_id uuid)
returns void
language plpgsql stable security definer set search_path = ''
as $$
begin
  if (select auth.uid()) is null or not exists (
    select 1 from public.businesses b
      join public.business_members m on m.business_id = b.id and m.user_id = b.owner_user_id
     where b.id = p_business_id and b.status = 'active'
       and b.owner_user_id = (select auth.uid()) and m.role = 'owner' and m.status = 'active') then
    raise exception 'Owner permission required' using errcode = '42501';
  end if;
end;
$$;

-- The confirmed phone of the signed-in account, as +digits.
create function private.my_confirmed_phone()
returns text
language sql stable security definer set search_path = ''
as $$
  select '+' || pg_catalog.ltrim(u.phone, '+') from auth.users u
   where u.id = (select auth.uid()) and u.phone_confirmed_at is not null
     and coalesce(u.phone, '') <> ''
$$;

-- One person works in one store at a time, their own or someone else's.
create function private.assert_free_to_join(p_user_id uuid, p_business_id uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('store-member:' || p_user_id::text, 0));
  if exists (select 1 from public.businesses where owner_user_id = p_user_id and status = 'active') then
    raise exception 'owns_a_store' using errcode = '55000';
  end if;
  if exists (select 1 from public.business_members m join public.businesses b on b.id = m.business_id
              where m.user_id = p_user_id and m.status = 'active' and b.status = 'active'
                and m.business_id <> p_business_id) then
    raise exception 'in_another_store' using errcode = '55000';
  end if;
end;
$$;

create function public.invite_store_member(p_business_id uuid, p_phone text, p_name text, p_role text)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_owner uuid := (select auth.uid());
  v_phone text := pg_catalog.btrim(coalesce(p_phone, ''));
  v_name text := pg_catalog.btrim(coalesce(p_name, ''));
  v_target uuid;
  v_store text;
  v_id uuid;
begin
  perform private.assert_store_owner(p_business_id);
  if p_role is null or p_role not in ('admin', 'accountant', 'cashier') then
    raise exception 'invalid_role' using errcode = '22023';
  end if;
  if v_phone !~ '^\+[1-9][0-9]{7,14}$' then raise exception 'invalid_phone' using errcode = '22023'; end if;
  if char_length(v_name) not between 2 and 80 then raise exception 'invalid_name' using errcode = '22023'; end if;
  if v_phone = private.my_confirmed_phone() then raise exception 'own_phone' using errcode = '22023'; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('store-team:' || p_business_id::text, 0));
  perform private.service_consume_rate_limit('store-invite', v_owner::text, 20, 86400);

  select u.id into v_target from auth.users u
   where u.phone in (v_phone, pg_catalog.substr(v_phone, 2)) and u.phone_confirmed_at is not null
   order by u.created_at limit 1;
  if v_target is not null and exists (
    select 1 from public.business_members
     where business_id = p_business_id and user_id = v_target and status in ('active', 'suspended')) then
    raise exception 'already_member' using errcode = '23505';
  end if;
  update public.business_member_invites set status = 'cancelled'
   where business_id = p_business_id and target_phone = v_phone and status = 'pending';
  if (select count(*) from public.business_members
       where business_id = p_business_id and role <> 'owner' and status in ('active', 'suspended'))
   + (select count(*) from public.business_member_invites
       where business_id = p_business_id and status = 'pending' and expires_at > pg_catalog.now()) >= 20 then
    raise exception 'team_full' using errcode = '54000';
  end if;
  insert into public.business_member_invites(business_id, target_phone, invited_name, role, invited_by_user_id, expires_at)
  values (p_business_id, v_phone, v_name, p_role::public.business_role, v_owner, pg_catalog.now() + interval '7 days')
  returning id into v_id;
  if v_target is not null then
    select name into v_store from public.businesses where id = p_business_id;
    perform private.enqueue_notification(v_target, 'system', 'دعوة للعمل في متجر',
      'دعاك متجر «' || v_store || '» للعمل فيه. افتح الدعوة لقبولها أو رفضها.',
      -- Every account has the customer inbox; the app shows no other workspace.
      'store_invite', v_id, pg_catalog.jsonb_build_object('workspace', 'customer'));
  end if;
  return v_id;
end;
$$;

create function public.cancel_store_invite(p_invite_id uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
declare v_invite public.business_member_invites%rowtype;
begin
  select * into v_invite from public.business_member_invites where id = p_invite_id for update;
  if not found then raise exception 'Owner permission required' using errcode = '42501'; end if;
  perform private.assert_store_owner(v_invite.business_id);
  if v_invite.status = 'pending' then
    update public.business_member_invites set status = 'cancelled' where id = p_invite_id;
  elsif v_invite.status = 'accepted' then
    raise exception 'invite_accepted' using errcode = '55000';
  end if;
end;
$$;

create function public.store_team(p_business_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform private.assert_store_owner(p_business_id);
  return pg_catalog.jsonb_build_object(
    'members', coalesce((
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
          'user_id', m.user_id, 'role', m.role, 'status', m.status, 'since', m.created_at,
          'name', coalesce(i.invited_name, p.display_name), 'phone', i.target_phone)
        order by m.status, m.created_at)
        from public.business_members m
        join public.profiles p on p.id = m.user_id
        left join lateral (
          select x.invited_name, x.target_phone from public.business_member_invites x
           where x.business_id = m.business_id and x.target_user_id = m.user_id and x.status = 'accepted'
           order by x.responded_at desc limit 1) i on true
       where m.business_id = p_business_id and m.role <> 'owner' and m.status in ('active', 'suspended')), '[]'::jsonb),
    'invites', coalesce((
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
          'id', i.id, 'role', i.role, 'name', i.invited_name, 'phone', i.target_phone, 'expires_at', i.expires_at)
        order by i.created_at desc)
        from public.business_member_invites i
       where i.business_id = p_business_id and i.status = 'pending' and i.target_phone is not null
         and i.expires_at > pg_catalog.now()), '[]'::jsonb));
end;
$$;

create function public.my_store_invites()
returns table(id uuid, store_name text, role text, expires_at timestamptz)
language sql stable security definer set search_path = ''
as $$
  select i.id, b.name, i.role::text, i.expires_at
    from public.business_member_invites i
    join public.businesses b on b.id = i.business_id and b.status = 'active'
   where i.target_phone = (select private.my_confirmed_phone())
     and i.status = 'pending' and i.expires_at > pg_catalog.now()
   order by i.created_at desc
$$;

create function public.respond_store_invite(p_invite_id uuid, p_accept boolean)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_invite public.business_member_invites%rowtype;
  v_owner uuid;
begin
  select * into v_invite from public.business_member_invites where id = p_invite_id for update;
  if v_user is null or not found
     or v_invite.target_phone is distinct from private.my_confirmed_phone() then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  if v_invite.status = 'accepted' and v_invite.target_user_id = v_user and p_accept then
    return v_invite.business_id;
  end if;
  select owner_user_id into v_owner from public.businesses
   where businesses.id = v_invite.business_id and status = 'active' for share;
  if v_invite.status <> 'pending' or v_invite.expires_at <= pg_catalog.now() or v_owner is null then
    raise exception 'invite_expired' using errcode = '55000';
  end if;
  if coalesce(p_accept, false) then
    perform private.assert_free_to_join(v_user, v_invite.business_id);
    insert into public.business_members as m(business_id, user_id, role, status, invited_by_user_id)
    values (v_invite.business_id, v_user, v_invite.role, 'active', v_invite.invited_by_user_id)
    on conflict (business_id, user_id) do update
      set role = excluded.role, status = 'active', invited_by_user_id = excluded.invited_by_user_id
      where m.role <> 'owner';
  end if;
  update public.business_member_invites
     set status = case when p_accept then 'accepted' else 'rejected' end::public.member_invite_status,
         target_user_id = v_user, responded_at = pg_catalog.now()
   where id = p_invite_id;
  perform private.enqueue_notification(v_owner, 'system',
    case when p_accept then 'انضم موظف إلى متجرك' else 'رُفضت دعوة موظف' end,
    v_invite.invited_name || case when p_accept then ' قبل الدعوة ويمكنه العمل الآن.' else ' رفض الدعوة.' end,
    'store_team', v_invite.business_id, pg_catalog.jsonb_build_object('workspace', 'merchant'));
  return case when p_accept then v_invite.business_id end;
end;
$$;

create function public.update_store_member(p_business_id uuid, p_user_id uuid, p_role text, p_status text)
returns void
language plpgsql security definer set search_path = ''
as $$
declare v_member public.business_members%rowtype;
begin
  perform private.assert_store_owner(p_business_id);
  if p_role is null or p_role not in ('admin', 'accountant', 'cashier') then
    raise exception 'invalid_role' using errcode = '22023';
  end if;
  if p_status is null or p_status not in ('active', 'suspended', 'removed') then
    raise exception 'invalid_status' using errcode = '22023';
  end if;
  select * into v_member from public.business_members
   where business_id = p_business_id and user_id = p_user_id for update;
  -- Someone who was removed comes back only by accepting a new invitation.
  if not found or v_member.role = 'owner' or v_member.status = 'removed' then
    raise exception 'member_not_found' using errcode = 'P0002';
  end if;
  if p_status = 'active' and v_member.status <> 'active' then
    perform private.assert_free_to_join(p_user_id, p_business_id);
  end if;
  update public.business_members
     set role = p_role::public.business_role, status = p_status::public.member_status
   where id = v_member.id;
end;
$$;

revoke all on function private.assert_store_owner(uuid) from public, anon, authenticated;
revoke all on function private.my_confirmed_phone() from public, anon, authenticated;
revoke all on function private.assert_free_to_join(uuid, uuid) from public, anon, authenticated;
revoke all on function public.invite_store_member(uuid,text,text,text) from public, anon, authenticated;
revoke all on function public.cancel_store_invite(uuid) from public, anon, authenticated;
revoke all on function public.store_team(uuid) from public, anon, authenticated;
revoke all on function public.my_store_invites() from public, anon, authenticated;
revoke all on function public.respond_store_invite(uuid,boolean) from public, anon, authenticated;
revoke all on function public.update_store_member(uuid,uuid,text,text) from public, anon, authenticated;
grant execute on function public.invite_store_member(uuid,text,text,text) to authenticated;
grant execute on function public.cancel_store_invite(uuid) to authenticated;
grant execute on function public.store_team(uuid) to authenticated;
grant execute on function public.my_store_invites() to authenticated;
grant execute on function public.respond_store_invite(uuid,boolean) to authenticated;
grant execute on function public.update_store_member(uuid,uuid,text,text) to authenticated;

-- A closed account leaves no open invitation and no phone number behind.
create function private.clear_closed_account_invites()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  update public.business_member_invites set status = 'cancelled'
   where invited_by_user_id = new.user_id and status = 'pending';
  update public.business_member_invites
     set target_phone = null, invited_name = null,
         status = case when status = 'pending' then 'cancelled' else status end
   where target_user_id = new.user_id
      or target_phone = (select '+' || pg_catalog.ltrim(u.phone, '+') from auth.users u where u.id = new.user_id);
  return new;
end;
$$;
revoke all on function private.clear_closed_account_invites() from public, anon, authenticated;
create trigger trg_closed_account_invites after insert on private.account_deletions
for each row execute function private.clear_closed_account_invites();

commit;
