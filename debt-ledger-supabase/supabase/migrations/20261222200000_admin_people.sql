-- Everyone who uses the app, page by page, for the owner only. Others still
-- have to search for a person. Numbers stay partly hidden, as in the search.
begin;

create function public.admin_people(p_sort text default 'newest', p_page integer default 1)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_size constant integer := 25;
begin
  perform private.require_staff(array['owner']);
  if p_sort is null or p_sort not in ('newest','oldest','name','seen') or p_page is null or p_page not between 1 and 100000 then
    raise exception 'invalid_number' using errcode = '22023';
  end if;
  return (
    with people as (
      select u.id, u.phone, u.created_at, u.last_sign_in_at, u.banned_until, private.person_name(u.id) as name
        from auth.users u
       where u.deleted_at is null and not exists (select 1 from private.platform_staff s where s.user_id = u.id)),
    shown as (
      select p.*, row_number() over (order by
               case when p_sort = 'newest' then p.created_at end desc,
               case when p_sort = 'oldest' then p.created_at end,
               case when p_sort = 'name' then lower(p.name) end nulls last,
               case when p_sort = 'seen' then p.last_sign_in_at end desc nulls last,
               p.created_at desc, p.id) as place
        from people p order by place limit v_size offset (p_page - 1) * v_size)
    select jsonb_build_object('total', (select count(*) from people), 'size', v_size, 'rows', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', s.id, 'name', s.name, 'phone', private.masked_phone(s.phone), 'plan', private.effective_plan_code(s.id),
        'created_at', s.created_at, 'last_sign_in_at', s.last_sign_in_at,
        'suspended', coalesce(s.banned_until > now(), false),
        'kind', case when exists (select 1 from public.businesses b where b.owner_user_id = s.id and b.status <> 'closed') then 'merchant'
                     when exists (select 1 from public.business_members m join public.businesses b on b.id = m.business_id
                                   where m.user_id = s.id and b.owner_user_id <> s.id and b.status <> 'closed') then 'worker'
                     else 'customer' end,
        'stores', (select coalesce(jsonb_agg(b.name order by b.created_at), '[]'::jsonb)
                     from public.businesses b where b.owner_user_id = s.id and b.status <> 'closed')) order by s.place)
      from shown s), '[]'::jsonb)));
end;
$$;

revoke all on function public.admin_people(text, integer) from public, anon;
grant execute on function public.admin_people(text, integer) to authenticated;

notify pgrst, 'reload schema';
commit;
