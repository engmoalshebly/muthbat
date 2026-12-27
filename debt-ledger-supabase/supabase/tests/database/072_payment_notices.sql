-- 072_payment_notices.sql
-- A customer's payment notice moves no money until the store records it, and
-- is recorded once however many times or by however many members.
begin;
select plan(31);

insert into auth.users (instance_id,id,aud,role,phone,encrypted_password,phone_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
select '00000000-0000-0000-0000-000000000000', ('a72' || n || '1111-1111-1111-1111-111111111111')::uuid,
       'authenticated','authenticated','96770000072' || n,'not-used',now(),'{}','{}',now(),now()
  from generate_series(1, 5) n;
create function pg_temp.act_as(n int) returns void language sql as $$
  select set_config('request.jwt.claim.sub', 'a72' || n || '1111-1111-1111-1111-111111111111', true),
         set_config('request.jwt.claims', json_build_object('sub', 'a72' || n || '1111-1111-1111-1111-111111111111', 'role', 'authenticated')::text, true);
$$;
create function pg_temp.send(p_request text, p_amount numeric, p_currency text default 'YER', p_method text default 'cash')
returns uuid language sql as $$
  select public.submit_payment_notice(p_request::uuid, current_setting('t.bc')::uuid, p_amount, p_currency, p_method, ' 123 ', '', true)
$$;

-- 1 owns the store, 4 is its cashier, 3 its linked customer; 2 owns another
-- store; 5 is a stranger.
select pg_temp.act_as(1);
do $$
declare b1 uuid; b2 uuid; c uuid; bc uuid;
begin
  insert into public.businesses(owner_user_id,name,business_type,currency_code)
    values('a7211111-1111-1111-1111-111111111111','Shop72','grocery','YER') returning id into b1;
  insert into public.businesses(owner_user_id,name,business_type,currency_code)
    values('a7221111-1111-1111-1111-111111111111','Other72','grocery','YER') returning id into b2;
  insert into public.business_members(business_id,user_id,role) values
    (b1,'a7211111-1111-1111-1111-111111111111','owner'), (b1,'a7241111-1111-1111-1111-111111111111','cashier'),
    (b2,'a7221111-1111-1111-1111-111111111111','owner');
  select id into c from public.customers where user_id = 'a7231111-1111-1111-1111-111111111111';
  if c is null then
    insert into public.customers(user_id) values ('a7231111-1111-1111-1111-111111111111') returning id into c;
  end if;
  insert into public.business_customers(business_id,customer_id,local_display_name,link_status,created_by_user_id)
    values(b1,c,'Salem','linked','a7211111-1111-1111-1111-111111111111') returning id into bc;
  perform public.create_ledger_entry(p_business_customer_id := bc, p_entry_type := 'debt', p_amount := 500, p_description := 'Goods');
  perform set_config('t.bc', bc::text, true);
end $$;

set local role authenticated;
select pg_temp.act_as(5);
select throws_ok($$select pg_temp.send('72000000-0000-4000-8000-000000000001', 100)$$, '42501', null, 'PN-01: a stranger cannot send one');
select pg_temp.act_as(1);
select throws_ok($$select pg_temp.send('72000000-0000-4000-8000-000000000001', 100)$$, '42501', null, 'PN-02: nor the store itself');

select pg_temp.act_as(3);
select throws_ok($$select pg_temp.send('72000000-0000-4000-8000-000000000001', 0)$$, '22023', null, 'PN-03: an amount is required');
select throws_ok($$select pg_temp.send('72000000-0000-4000-8000-000000000001', 1.00001)$$, '22023', null, 'PN-04: in the currency''s own units');
select throws_ok($$select pg_temp.send('72000000-0000-4000-8000-000000000001', 100, 'USD')$$, '22023', null, 'PN-05: in a currency the store uses');
select throws_ok($$select pg_temp.send('72000000-0000-4000-8000-000000000001', 100, 'YER', 'offset')$$, '22023', null, 'PN-06: by a known method');
select set_config('t.n1', pg_temp.send('72000000-0000-4000-8000-000000000001', 200)::text, true);
select is(pg_temp.send('72000000-0000-4000-8000-000000000001', 200), current_setting('t.n1')::uuid, 'PN-07: sending again is the same notice');
select is((select amount || ' ' || status || ' ' || reference_number || ' ' || coalesce(note, 'none') || ' ' || has_receipt from public.payment_notices),
  '200.0000 pending 123 none true', 'PN-08: the customer sees it waiting');
select is((select current_balance from public.customer_currency_balances where business_customer_id = current_setting('t.bc')::uuid),
  500::numeric, 'PN-09: and still owes the same');
select throws_ok($$insert into public.payment_notices(business_id) values (gen_random_uuid())$$, '42501', null, 'PN-10: only through the command');
select throws_ok($$update public.payment_notices set status = 'confirmed'$$, '42501', null, 'PN-11: and cannot confirm it');
select throws_ok(format('select public.reject_payment_notice(%L, ''not mine'')', current_setting('t.n1')), '42501', null, 'PN-12: or refuse it');

reset role;
select is((select count(*)::int from public.notifications where entity_type = 'payment_notice' and data->>'workspace' = 'merchant'
    and user_id in ('a7211111-1111-1111-1111-111111111111','a7241111-1111-1111-1111-111111111111')), 2, 'PN-13: owner and cashier are told, once each');
select is((select count(*)::int from public.notifications where entity_type = 'payment_notice'), 2, 'PN-14: and nobody else');

set local role authenticated;
select pg_temp.act_as(2);
select is((select count(*)::int from public.payment_notices), 0, 'PN-15: another store sees nothing');
select throws_ok(format('select public.reject_payment_notice(%L, ''no'')', current_setting('t.n1')), '42501', null, 'PN-16: and cannot refuse it');

-- The cashier records it; the owner's phone then sends the same confirmation.
select pg_temp.act_as(4);
select is((select count(*)::int from public.payment_notices), 1, 'PN-17: the cashier sees it');
select set_config('t.e1', public.create_ledger_entry(p_business_customer_id := current_setting('t.bc')::uuid, p_entry_type := 'payment',
  p_amount := 200, p_description := 'Notice', p_client_request_id := current_setting('t.n1')::uuid)::text, true);
select pg_temp.act_as(1);
select is(public.create_ledger_entry(p_business_customer_id := current_setting('t.bc')::uuid, p_entry_type := 'payment',
  p_amount := 200, p_description := 'Notice', p_client_request_id := current_setting('t.n1')::uuid),
  current_setting('t.e1')::uuid, 'PN-18: a second confirmation is the same payment');
select is((select current_balance from public.customer_currency_balances where business_customer_id = current_setting('t.bc')::uuid),
  300::numeric, 'PN-19: taken off the balance once');
select is((select status || ' ' || (ledger_entry_id = current_setting('t.e1')::uuid) || ' ' || decided_by_user_id from public.payment_notices),
  'confirmed true a7241111-1111-1111-1111-111111111111', 'PN-20: the notice names the payment and who took it');
select throws_ok(format('select public.reject_payment_notice(%L, ''too late'')', current_setting('t.n1')), '55000', null, 'PN-21: and cannot be refused any more');

-- Refusing
select pg_temp.act_as(3);
select set_config('t.n2', pg_temp.send('72000000-0000-4000-8000-000000000002', 50)::text, true);
select pg_temp.act_as(4);
select throws_ok(format('select public.reject_payment_notice(%L, '' '')', current_setting('t.n2')), '22023', null, 'PN-22: a refusal needs a reason');
select lives_ok(format('select public.reject_payment_notice(%L, ''Nothing arrived'')', current_setting('t.n2')), 'PN-23: the cashier refuses one');
select pg_temp.act_as(3);
select is((select status || ': ' || reject_reason from public.payment_notices where id = current_setting('t.n2')::uuid),
  'rejected: Nothing arrived', 'PN-24: the customer reads why');
select is((select count(*)::int from public.notifications where entity_type = 'payment_notice' and data->>'workspace' = 'customer'), 1, 'PN-25: and is told');
select pg_temp.act_as(1);
select lives_ok(format('select public.create_ledger_entry(p_business_customer_id := %L, p_entry_type := ''payment'', p_amount := 50, p_description := ''Notice'', p_client_request_id := %L)',
  current_setting('t.bc'), current_setting('t.n2')), 'PN-26: a payment recorded offline before the refusal still lands');
select is((select status from public.payment_notices where id = current_setting('t.n2')::uuid), 'confirmed', 'PN-27: and the notice follows the books');

-- Limits and unlinking
select pg_temp.act_as(3);
select pg_temp.send(('72000000-0000-4000-8000-00000000001' || n), 1) from generate_series(1, 5) n;
select throws_ok($$select pg_temp.send('72000000-0000-4000-8000-000000000020', 1)$$, '54000', null, 'PN-28: five may wait at a time');
reset role;
update public.business_customers set link_status = 'unlinked' where id = current_setting('t.bc')::uuid;
set local role authenticated;
select is((select count(*)::int from public.payment_notices), 0, 'PN-29: an unlinked customer no longer reads them');
reset role;
select lives_ok($$insert into public.upload_sessions(user_id,entity_type,entity_id,object_path,original_filename,mime_type,expected_size_bytes)
  values('a7231111-1111-1111-1111-111111111111','payment_notice',gen_random_uuid(),'payment_notice/x','x.jpg','image/jpeg',10)$$, 'PN-30: a receipt can be uploaded for one');

insert into public.files(id,business_id,bucket_id,object_path,original_filename,mime_type,size_bytes,uploaded_by_user_id)
  select 'f7200000-0000-4000-8000-000000000001', business_id, 'ledger-documents', 'payment_notice/r72', 'r.jpg', 'image/jpeg', 10, customer_user_id
    from public.payment_notices where id = current_setting('t.n1')::uuid;
update public.payment_notices set receipt_file_id = 'f7200000-0000-4000-8000-000000000001' where id = current_setting('t.n1')::uuid;
select is((select entry_id from public.ledger_entry_files where file_id = 'f7200000-0000-4000-8000-000000000001'),
  current_setting('t.e1')::uuid, 'PN-31: a receipt that arrives late joins the payment');

select * from finish();
rollback;
