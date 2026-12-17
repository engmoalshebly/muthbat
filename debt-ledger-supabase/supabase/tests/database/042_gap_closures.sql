-- 042_gap_closures.sql
-- Verifies customer read access to ledger_entry_amendments, preservation and
-- replacement of ledger_entry_items during amend_ledger_entry, and removal of
-- anon execute privileges on public RPCs.
begin;
select plan(10);

select ok(
  not has_function_privilege('anon',
    'public.amend_ledger_entry(uuid,numeric,text,uuid,uuid,text,uuid,jsonb)',
    'EXECUTE'),
  'GC-01: anon cannot execute amend_ledger_entry');

select is(
  (select count(*)::integer
     from pg_catalog.pg_proc p
     join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.prokind = 'f'
      and p.prorettype <> 'pg_catalog.event_trigger'::pg_catalog.regtype
      and has_function_privilege('anon', p.oid, 'EXECUTE')),
  0, 'GC-01b: anon cannot execute any public RPC (including via PUBLIC)');

select ok(
  has_function_privilege('authenticated', 'public.create_business(text,text,character varying,character varying,text,text,text[])', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.open_dispute(uuid,public.dispute_reason,text,uuid)', 'EXECUTE'),
  'GC-01c: authenticated keeps execute on RPCs that relied on the PUBLIC grant');

insert into auth.users (
  instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
  raw_app_meta_data,raw_user_meta_data,created_at,updated_at
) values
  ('00000000-0000-0000-0000-000000000000','c4211111-1111-1111-1111-111111111111','authenticated','authenticated','gc-merchant@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','c4222222-2222-2222-2222-222222222222','authenticated','authenticated','gc-customer@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','c4233333-3333-3333-3333-333333333333','authenticated','authenticated','gc-stranger@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now());

select set_config('test.customer_id',(select id::text from public.customers where user_id='c4222222-2222-2222-2222-222222222222'),true);

set local role authenticated;
select set_config('request.jwt.claim.sub','c4211111-1111-1111-1111-111111111111',true);
select set_config('test.biz',public.create_business('Gap Store','retail','YER')::text,true);
select set_config('test.bc',public.add_business_customer(current_setting('test.biz')::uuid,current_setting('test.customer_id')::uuid,'Gap Customer',null)::text,true);
select set_config('test.link',public.request_customer_link(current_setting('test.bc')::uuid)::text,true);
select set_config('request.jwt.claim.sub','c4222222-2222-2222-2222-222222222222',true);
select public.respond_link_request(current_setting('test.link')::uuid,true);
select set_config('request.jwt.claim.sub','c4211111-1111-1111-1111-111111111111',true);

-- Create an itemized debt
select set_config('test.e1',public.create_ledger_entry(
  p_business_customer_id := current_setting('test.bc')::uuid,
  p_entry_type := 'debt', p_amount := 3000,
  p_description := 'فاتورة اولى',
  p_client_request_id := 'c42aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaa01',
  p_items := '[{"name":"سكر","unit":"كيس","quantity":2,"unit_price":1500}]'::jsonb
)::text,true);

-- 1) Description-only amendment preserves existing items
select set_config('test.amend1', (public.amend_ledger_entry(
  p_entry_id := current_setting('test.e1')::uuid,
  p_amount := 3000,
  p_description := 'فاتورة معدلة الوصف',
  p_request_id := 'c42bbbbb-bbbb-4bbb-bbbb-bbbbbbbbbb01',
  p_reversal_request_id := 'c42ccccc-cccc-4ccc-cccc-cccccccccc01',
  p_reason := 'توضيح البيان',
  p_expected_request_id := 'c42aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaa01'
)->>'replacement_id'), true);

select is(
  (select count(*)::integer from public.ledger_entry_items where entry_id = current_setting('test.amend1')::uuid),
  1, 'GC-02: description-only amendment preserves items on replacement entry');
select is(
  (select item_name from public.ledger_entry_items where entry_id = current_setting('test.amend1')::uuid limit 1),
  'سكر', 'GC-03: preserved item name matches');

-- 2) Amendment with new p_items replaces items and recalculates line totals
select set_config('test.amend2', (public.amend_ledger_entry(
  p_entry_id := current_setting('test.amend1')::uuid,
  p_amount := 4500,
  p_description := 'فاتورة محدثة الأصناف',
  p_request_id := 'c42bbbbb-bbbb-4bbb-bbbb-bbbbbbbbbb02',
  p_reversal_request_id := 'c42ccccc-cccc-4ccc-cccc-cccccccccc02',
  p_reason := 'تعديل الكمية',
  p_expected_request_id := 'c42bbbbb-bbbb-4bbb-bbbb-bbbbbbbbbb01',
  p_items := '[{"name":"سكر","unit":"كيس","quantity":3,"unit_price":1500}]'::jsonb
)->>'replacement_id'), true);

select is(
  (select line_total from public.ledger_entry_items where entry_id = current_setting('test.amend2')::uuid limit 1),
  4500::numeric, 'GC-04: amended entry stores updated line_total');

-- 3) Linked customer sees amendment audit rows; unrelated user cannot
select set_config('request.jwt.claim.sub','c4222222-2222-2222-2222-222222222222',true);
select is(
  (select count(*)::integer from public.ledger_entry_amendments where original_entry_id = current_setting('test.e1')::uuid),
  1, 'GC-05: linked customer can read ledger_entry_amendments');
select is(
  (select count(*)::integer from public.ledger_entry_items where entry_id = current_setting('test.amend2')::uuid),
  1, 'GC-06: linked customer can read amended entry items');

select set_config('request.jwt.claim.sub','c4233333-3333-3333-3333-333333333333',true);
select is(
  (select count(*)::integer from public.ledger_entry_amendments where original_entry_id = current_setting('test.e1')::uuid),
  0, 'GC-07: unrelated user cannot read ledger_entry_amendments');
select is(
  (select count(*)::integer from public.ledger_entry_items where entry_id = current_setting('test.amend2')::uuid),
  0, 'GC-08: unrelated user cannot read amended entry items');

select * from finish();
rollback;
