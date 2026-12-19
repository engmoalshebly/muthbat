-- 045_incremental_merchant_snapshot.sql
-- A device that asks for changes only receives the customers and balances
-- that differ from what it last acknowledged; older callers and devices with
-- a mismatched cache still receive the complete set.
begin;
select plan(14);

insert into auth.users (
  instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
  raw_app_meta_data,raw_user_meta_data,created_at,updated_at
) values
  ('00000000-0000-0000-0000-000000000000','a4511111-1111-1111-1111-111111111111','authenticated','authenticated','ims-merchant@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','a4522222-2222-2222-2222-222222222222','authenticated','authenticated','ims-customer-one@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','a4533333-3333-3333-3333-333333333333','authenticated','authenticated','ims-customer-two@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now());

select set_config('test.c1',(select id::text from public.customers where user_id='a4522222-2222-2222-2222-222222222222'),true);
select set_config('test.c2',(select id::text from public.customers where user_id='a4533333-3333-3333-3333-333333333333'),true);
select set_config('test.device','a45dddd0-0000-4000-8000-000000000001',true);

set local role authenticated;
select set_config('request.jwt.claim.sub','a4511111-1111-1111-1111-111111111111',true);
select set_config('test.biz',public.create_business('Incremental Store','retail','YER')::text,true);
select set_config('test.bc1',public.add_business_customer(current_setting('test.biz')::uuid,current_setting('test.c1')::uuid,'IMS One',null)::text,true);
select set_config('test.bc2',public.add_business_customer(current_setting('test.biz')::uuid,current_setting('test.c2')::uuid,'IMS Two',null)::text,true);
select public.create_ledger_entry(
  p_business_customer_id := current_setting('test.bc1')::uuid,
  p_entry_type := 'debt', p_amount := 100, p_description := 'First debt one',
  p_client_request_id := 'a45aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaa1');
select public.create_ledger_entry(
  p_business_customer_id := current_setting('test.bc2')::uuid,
  p_entry_type := 'debt', p_amount := 40, p_description := 'First debt two',
  p_client_request_id := 'a45aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaa2');

create function pg_temp.items(p_snapshot jsonb, p_kind text) returns bigint
language sql as $$
  select count(*) from public.read_merchant_sync_snapshot((p_snapshot->>'snapshot_id')::uuid,0,500)
  where kind=p_kind
$$;

-- 1. An older caller (no p_changes_only) receives everything.
select set_config('test.s1',public.begin_merchant_sync_snapshot(
  p_business_id := current_setting('test.biz')::uuid,
  p_device_id := current_setting('test.device')::uuid)::text,true);
select is((current_setting('test.s1')::jsonb->>'complete')::boolean,true,
  'IMS-01: an older caller is told the set is complete');
select is(pg_temp.items(current_setting('test.s1')::jsonb,'customer'),2::bigint,
  'IMS-02: an older caller receives every customer');
select is(pg_temp.items(current_setting('test.s1')::jsonb,'balance'),2::bigint,
  'IMS-03: an older caller receives every balance');
select public.release_merchant_sync_snapshot((current_setting('test.s1')::jsonb->>'snapshot_id')::uuid);

-- 2. Nothing changed: a changes-only snapshot carries no customers or balances.
select set_config('test.s2',public.begin_merchant_sync_snapshot(
  p_business_id := current_setting('test.biz')::uuid,
  p_device_id := current_setting('test.device')::uuid,
  p_previous_snapshot_id := (current_setting('test.s1')::jsonb->>'snapshot_id')::uuid,
  p_changes_only := true)::text,true);
select is((current_setting('test.s2')::jsonb->>'complete')::boolean,false,
  'IMS-04: a filtered set is not reported as complete');
select is(pg_temp.items(current_setting('test.s2')::jsonb,'customer'),0::bigint,
  'IMS-05: unchanged customers are left out');
select is(pg_temp.items(current_setting('test.s2')::jsonb,'balance'),0::bigint,
  'IMS-06: unchanged balances are left out');
select public.release_merchant_sync_snapshot((current_setting('test.s2')::jsonb->>'snapshot_id')::uuid);

-- 3. A new debt for one customer: only that customer and balance come back.
select public.create_ledger_entry(
  p_business_customer_id := current_setting('test.bc1')::uuid,
  p_entry_type := 'debt', p_amount := 25, p_description := 'Second debt one',
  p_client_request_id := 'a45aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaa3');
select set_config('test.s3',public.begin_merchant_sync_snapshot(
  p_business_id := current_setting('test.biz')::uuid,
  p_device_id := current_setting('test.device')::uuid,
  p_previous_snapshot_id := (current_setting('test.s2')::jsonb->>'snapshot_id')::uuid,
  p_changes_only := true)::text,true);
select is(
  (select array_agg(payload->>'id') from public.read_merchant_sync_snapshot(
    (current_setting('test.s3')::jsonb->>'snapshot_id')::uuid,0,500) where kind='customer'),
  array[current_setting('test.bc1')],
  'IMS-07: only the customer whose balance changed is sent');
select is(
  (select array_agg((payload->>'current_balance')::numeric) from public.read_merchant_sync_snapshot(
    (current_setting('test.s3')::jsonb->>'snapshot_id')::uuid,0,500) where kind='balance'),
  array[125.0000::numeric],
  'IMS-08: only the changed balance is sent, with its new amount');
select is(pg_temp.items(current_setting('test.s3')::jsonb,'entry'),1::bigint,
  'IMS-09: the new entry is sent as before');
select public.release_merchant_sync_snapshot((current_setting('test.s3')::jsonb->>'snapshot_id')::uuid);

-- 4. A cache that does not match the last released snapshot gets everything.
select set_config('test.s4',public.begin_merchant_sync_snapshot(
  p_business_id := current_setting('test.biz')::uuid,
  p_device_id := current_setting('test.device')::uuid,
  p_previous_snapshot_id := (current_setting('test.s1')::jsonb->>'snapshot_id')::uuid,
  p_changes_only := true)::text,true);
select is((current_setting('test.s4')::jsonb->>'complete')::boolean,true,
  'IMS-10: a mismatched cache is told the set is complete');
select is(pg_temp.items(current_setting('test.s4')::jsonb,'customer'),2::bigint,
  'IMS-11: a mismatched cache receives every customer');
select is(pg_temp.items(current_setting('test.s4')::jsonb,'balance'),2::bigint,
  'IMS-12: a mismatched cache receives every balance');
select public.release_merchant_sync_snapshot((current_setting('test.s4')::jsonb->>'snapshot_id')::uuid);

reset role;
select is(
  (select count(*) from private.merchant_sync_row_acks
    where user_id='a4511111-1111-1111-1111-111111111111'),
  4::bigint, 'IMS-13: acknowledgments are kept per customer and balance');
delete from private.merchant_sync_devices where user_id='a4511111-1111-1111-1111-111111111111';
select is(
  (select count(*) from private.merchant_sync_row_acks
    where user_id='a4511111-1111-1111-1111-111111111111'),
  0::bigint, 'IMS-14: removing the device removes its acknowledgments');

select * from finish();
rollback;
