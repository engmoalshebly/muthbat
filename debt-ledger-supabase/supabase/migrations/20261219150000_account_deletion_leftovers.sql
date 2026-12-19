-- Account deletion left the person's support and export request texts.
--
-- service_close_user_account (20261217100000) now also empties those requests
-- and cancels open ones. Avatar and store-logo files are removed from Storage
-- by the delete-account Edge Function, which can call the Storage API.
-- The body is otherwise unchanged.

begin;

create or replace function public.service_close_user_account(p_user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_businesses integer := 0;
  v_links integer := 0;
  v_customer_id uuid;
begin
  if p_user_id is null then
    raise exception 'user id is required' using errcode = '22023';
  end if;

  -- Serialise concurrent requests for the same account.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('account-deletion:' || p_user_id::text, 0));

  if exists (select 1 from private.account_deletions where user_id = p_user_id) then
    return pg_catalog.jsonb_build_object('status', 'already_closed');
  end if;
  if not exists (select 1 from public.profiles where id = p_user_id) then
    raise exception 'account not found' using errcode = 'P0002';
  end if;

  update public.businesses
     set status = 'closed', contact_phone_display = null, address = null, logo_path = null
   where owner_user_id = p_user_id and status <> 'closed';
  get diagnostics v_businesses = row_count;

  update public.business_members
     set status = 'removed'
   where user_id = p_user_id and status <> 'removed';

  select id into v_customer_id from public.customers where user_id = p_user_id;
  if v_customer_id is not null then
    update public.customer_link_requests r
       set status = 'cancelled'
      from public.business_customers bc
     where r.business_customer_id = bc.id and bc.customer_id = v_customer_id
       and r.status = 'pending';

    update public.business_customers
       set link_status = 'unlinked'
     where customer_id = v_customer_id and link_status in ('linked', 'pending');
    get diagnostics v_links = row_count;

    update public.customers set user_id = null where id = v_customer_id;

    if exists (select 1 from public.business_customers where customer_id = v_customer_id) then
      -- A store still keeps this customer in its own books: keep the store's
      -- contact entry but drop the person's proof of ownership.
      update private.customer_contacts set verified_at = null where customer_id = v_customer_id;
    else
      delete from private.customer_contacts where customer_id = v_customer_id;
      update public.customers set status = 'closed' where id = v_customer_id;
    end if;
  end if;

  delete from public.device_push_tokens where user_id = p_user_id;
  delete from public.notifications where user_id = p_user_id;
  delete from public.notification_preferences where user_id = p_user_id;
  delete from public.sync_checkpoints where user_id = p_user_id;
  delete from public.upload_sessions where user_id = p_user_id;
  delete from public.device_installations where user_id = p_user_id;
  delete from private.customer_read_snapshots where user_id = p_user_id;
  delete from private.merchant_sync_entry_acks where user_id = p_user_id;
  delete from private.merchant_sync_devices where user_id = p_user_id;
  delete from private.merchant_sync_snapshots where user_id = p_user_id;
  delete from private.local_notebook_contact_preparations where user_id = p_user_id;

  -- Support and export requests hold the person's own words; keep only the
  -- fact that they existed, and close any that were still open.
  update public.account_service_requests
     set message = '',
         response = null,
         status = case when status in ('pending', 'in_progress') then 'cancelled' else status end,
         handled_at = coalesce(handled_at, pg_catalog.now())
   where user_id = p_user_id;

  update public.profiles
     set display_name = 'حساب محذوف', avatar_path = null, city = null, status = 'closed',
         customer_display_name = null, customer_city = null
   where id = p_user_id;

  insert into private.account_deletions (user_id, closed_business_count, unlinked_customer_count)
  values (p_user_id, v_businesses, v_links);

  return pg_catalog.jsonb_build_object(
    'status', 'closed',
    'closed_businesses', v_businesses,
    'unlinked_stores', v_links
  );
end;
$$;

revoke all on function public.service_close_user_account(uuid) from public, anon, authenticated;
grant execute on function public.service_close_user_account(uuid) to service_role;

-- Accounts already closed before this migration.
update public.account_service_requests s
   set message = '',
       response = null,
       status = case when s.status in ('pending', 'in_progress') then 'cancelled' else s.status end,
       handled_at = coalesce(s.handled_at, pg_catalog.now())
  from private.account_deletions d
 where d.user_id = s.user_id
   and (s.message <> '' or s.response is not null or s.status in ('pending', 'in_progress'));

commit;
