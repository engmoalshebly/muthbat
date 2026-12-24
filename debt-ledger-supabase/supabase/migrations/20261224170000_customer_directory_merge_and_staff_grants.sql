-- 1. Adding a phone that is already a customer of the store.
--
-- Two devices of one store can each add the same phone before either has
-- downloaded the other's customer, and a device that has just signed in knows
-- the customers it downloaded but not their numbers. The second request was
-- refused with an unclassified error, which the function answered with 500
-- and the app retried for ever, so every debt recorded for that customer on
-- that device never left it.
--
-- The request now gets the customer that already exists, untouched, and is
-- told so. The device puts what it recorded under that customer.
--
-- 2. Customer details through the table API.
--
-- Any member of a store could change a customer's name, note, credit limit,
-- due days and archive flag by updating the table directly, whatever their
-- role, although the app and the customer-profile function leave those to the
-- owner. Nothing in the app writes this table directly: every change goes
-- through a function that checks the role itself.
begin;

create or replace function public.complete_customer_directory(p_request_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_request private.customer_directory_receipts%rowtype; v_business uuid;
  v_customer uuid; v_bc uuid; v_link uuid; v_registered boolean; v_global text;
  v_existed boolean := false;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
  select * into v_request from private.customer_directory_receipts
    where user_id=auth.uid() and request_id=p_request_id for update;
  if not found then raise exception 'Preparation required' using errcode='42501'; end if;
  v_business := (v_request.payload->>'businessId')::uuid;
  if not private.is_business_member(v_business,array['owner','admin','accountant','cashier']::public.business_role[]) then
    raise exception 'Not authorized' using errcode='42501';
  end if;
  if v_request.result is not null then return v_request.result; end if;
  if length(trim(coalesce(v_request.payload->>'localDisplayName',''))) not between 2 and 120
    or length(coalesce(v_request.payload->>'localNote',''))>500
    or coalesce((v_request.payload->>'creditLimit')::numeric,0)<0
    or coalesce((v_request.payload->>'defaultDueDays')::integer,0) not between 0 and 3650 then
    raise exception 'Invalid customer details' using errcode='22023';
  end if;
  if v_request.contact->>'phone_hash' is not null then
    select customer_id into v_customer from public.service_resolve_customer_phone(
      v_request.contact->>'phone_hash',(v_request.contact->>'phone_ciphertext')::bytea,
      v_request.contact->>'phone_last4',(v_request.contact->>'key_version')::smallint);
    -- One request at a time per store and person, so two devices adding the
    -- same phone at the same moment cannot both find nothing.
    perform pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtextextended('store-customer:'||v_business::text||':'||v_customer::text,0));
    select id into v_bc from public.business_customers
      where business_id=v_business and customer_id=v_customer and not is_archived;
    v_existed := found;
    if not v_existed then
      v_bc:=public.add_business_customer(v_business,v_customer,v_request.payload->>'localDisplayName',
        (v_request.payload->>'creditLimit')::numeric,(v_request.payload->>'defaultDueDays')::smallint);
    end if;
  else
    v_bc:=private.command_create_business_customer_direct(v_business,v_request.payload->>'localDisplayName',
      (v_request.payload->>'creditLimit')::numeric,(v_request.payload->>'defaultDueDays')::smallint);
    select customer_id into v_customer from public.business_customers where id=v_bc;
  end if;
  -- The customer who was already there keeps the name, note, limit and link
  -- the store gave them first.
  if not v_existed then
    update public.business_customers set local_note=nullif(trim(v_request.payload->>'localNote'),'') where id=v_bc;
  end if;
  select user_id is not null,global_code into v_registered,v_global from public.customers where id=v_customer;
  if not v_existed and coalesce((v_request.payload->>'requestLink')::boolean,false) and v_registered then
    v_link:=public.request_customer_link(v_bc);
  end if;
  update private.customer_directory_receipts set result=jsonb_build_object(
    'businessCustomerId',v_bc,'linkRequestId',v_link,'isRegistered',v_registered,
    'phoneLast4',v_request.contact->>'phone_last4','globalCode',v_global,
    'alreadyExisted',v_existed)
    where user_id=auth.uid() and request_id=p_request_id returning result into v_request.result;
  return v_request.result;
end; $$;
revoke all on function public.complete_customer_directory(uuid) from public,anon;
grant execute on function public.complete_customer_directory(uuid) to authenticated;

drop policy if exists business_customers_update_staff on public.business_customers;
revoke update on public.business_customers from authenticated;
revoke update (local_display_name, local_note, credit_limit, default_due_days, is_archived)
  on public.business_customers from authenticated;

commit;
