-- What a customer sees about a store: its public details once linked, and who
-- is asking (logo and activity, no phone or address) while a request waits.
begin;

create function public.customer_store_profile(p_business_customer_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_result jsonb;
begin
  select pg_catalog.jsonb_build_object(
      'name', b.name, 'business_type', b.business_type, 'city', b.city,
      'address', b.address, 'contact_phone', b.contact_phone_display,
      'logo_path', b.logo_path, 'since', bc.created_at,
      'disputes_waiting_store', d.waiting_store, 'disputes_waiting_me', d.waiting_me)
    into v_result
    from public.business_customers bc
    join public.businesses b on b.id = bc.business_id
    cross join lateral (
      select count(*) filter (where ds.status in ('awaiting_merchant', 'open', 'escalated')) as waiting_store,
             count(*) filter (where ds.status = 'awaiting_customer') as waiting_me
        from public.disputes x
        join public.dispute_state ds on ds.dispute_id = x.id
        join public.ledger_entries e on e.id = x.entry_id
       where e.business_customer_id = bc.id) d
   where bc.id = p_business_customer_id
     and bc.customer_id = private.current_customer_id()
     and bc.link_status = 'linked' and not bc.is_archived and b.status = 'active';
  if v_result is null then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  return v_result;
end;
$$;
revoke all on function public.customer_store_profile(uuid) from public, anon, authenticated;
grant execute on function public.customer_store_profile(uuid) to authenticated;

-- Two columns at the end; the snapshot reads whole rows and carries them along.
drop function public.customer_pending_link_requests();
create function public.customer_pending_link_requests()
returns table(id uuid,status text,created_at timestamptz,business_name text,business_city text,
              business_type text,business_logo_path text)
language sql stable security definer set search_path='' as $$
  select r.id,r.status::text,r.created_at,b.name,b.city,b.business_type,b.logo_path
  from public.customer_link_requests r
  join public.customers c on c.id=r.target_customer_id
  join public.business_customers bc on bc.id=r.business_customer_id
  join public.businesses b on b.id=bc.business_id
  where c.user_id=auth.uid() and c.status='active' and r.status='pending'
    and r.expires_at>now() and not bc.is_archived and b.status='active'
  order by r.created_at desc
$$;
revoke all on function public.customer_pending_link_requests() from public,anon;
grant execute on function public.customer_pending_link_requests() to authenticated;

commit;
