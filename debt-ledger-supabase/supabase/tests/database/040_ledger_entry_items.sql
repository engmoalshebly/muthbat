-- 040_ledger_entry_items.sql
-- Itemized debt entries: the server recomputes line totals with the currency
-- scale, requires them to sum to the entry amount, keeps items immutable and
-- gives them exactly the visibility of the parent entry. Requests without
-- items behave as before, and replays never touch items.
begin;
select plan(26);

-- Structure and boundary -----------------------------------------------------
select has_table('public','ledger_entry_items','LI-01: ledger_entry_items exists');
select is(
  (select relrowsecurity from pg_class where oid = 'public.ledger_entry_items'::regclass),
  true, 'LI-02: row level security is enabled');
select ok(
  not has_table_privilege('authenticated','public.ledger_entry_items','INSERT')
  and not has_table_privilege('authenticated','public.ledger_entry_items','UPDATE')
  and not has_table_privilege('authenticated','public.ledger_entry_items','DELETE'),
  'LI-03: clients cannot write items directly');
select ok(
  not has_function_privilege('anon',
    'public.create_ledger_entry(uuid,public.ledger_entry_type,numeric,text,text,text,text,text,text,timestamptz,date,text,uuid,uuid,varchar,jsonb)',
    'EXECUTE'),
  'LI-04: anon cannot create entries');

-- Fixture: merchant, linked customer, unrelated user -----------------------
insert into auth.users (
  instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
  raw_app_meta_data,raw_user_meta_data,created_at,updated_at
) values
  ('00000000-0000-0000-0000-000000000000','b4011111-1111-1111-1111-111111111111','authenticated','authenticated','li-merchant@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','b4022222-2222-2222-2222-222222222222','authenticated','authenticated','li-customer@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','b4033333-3333-3333-3333-333333333333','authenticated','authenticated','li-stranger@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now());

select set_config('test.customer_id',(select id::text from public.customers where user_id='b4022222-2222-2222-2222-222222222222'),true);

set local role authenticated;
select set_config('request.jwt.claim.sub','b4011111-1111-1111-1111-111111111111',true);
select set_config('test.biz',public.create_business('Items Store','retail','YER')::text,true);
select set_config('test.bc',public.add_business_customer(current_setting('test.biz')::uuid,current_setting('test.customer_id')::uuid,'Items Customer',null)::text,true);
select set_config('test.link',public.request_customer_link(current_setting('test.bc')::uuid)::text,true);
select set_config('request.jwt.claim.sub','b4022222-2222-2222-2222-222222222222',true);
select public.respond_link_request(current_setting('test.link')::uuid,true);
select set_config('request.jwt.claim.sub','b4011111-1111-1111-1111-111111111111',true);

-- Happy path -------------------------------------------------------------------
select set_config('test.e1',public.create_ledger_entry(
  p_business_customer_id := current_setting('test.bc')::uuid,
  p_entry_type := 'debt', p_amount := 52000,
  p_description := 'Groceries',
  p_client_request_id := 'b40aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaa01',
  p_items := '[{"name":"Sugar","unit":"bag","quantity":2,"unit_price":"15000"},
               {"name":"Rice","quantity":"1","unit_price":22000}]'::jsonb)::text,true);

select is(
  (select count(*)::integer from public.ledger_entry_items where entry_id = current_setting('test.e1')::uuid),
  2, 'LI-05: both items are stored and visible to the merchant');
select is(
  (select array_agg(line_total order by line_no) from public.ledger_entry_items where entry_id = current_setting('test.e1')::uuid),
  array[30000,22000]::numeric[], 'LI-06: line totals are computed by the server');
select is(
  (select array_agg(coalesce(unit,'-') order by line_no) from public.ledger_entry_items where entry_id = current_setting('test.e1')::uuid),
  array['bag','-'], 'LI-07: the optional unit is kept, and stays null when absent');
select is(
  (select amount from public.ledger_entries where id = current_setting('test.e1')::uuid),
  52000::numeric, 'LI-08: the entry amount is the items total');

-- Generated description --------------------------------------------------------
select set_config('test.e2',public.create_ledger_entry(
  p_business_customer_id := current_setting('test.bc')::uuid,
  p_entry_type := 'debt', p_amount := 3500,
  p_description := '',
  p_client_request_id := 'b40aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaa02',
  p_items := '[{"name":"سكر","quantity":2,"unit_price":"1000"},
               {"name":"أرز","quantity":"1.5","unit_price":1000}]'::jsonb)::text,true);
select is(
  (select description from public.ledger_entries where id = current_setting('test.e2')::uuid),
  'سكر ×2، أرز ×1.5', 'LI-09: a blank description is generated from the items');

-- Rounding to the currency scale (YER = 2) --------------------------------------
select set_config('test.e3',public.create_ledger_entry(
  p_business_customer_id := current_setting('test.bc')::uuid,
  p_entry_type := 'debt', p_amount := 500,
  p_description := 'Rounded line',
  p_client_request_id := 'b40aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaa03',
  p_items := '[{"name":"Oil","quantity":"1.5","unit_price":"333.33"}]'::jsonb)::text,true);
select is(
  (select line_total from public.ledger_entry_items where entry_id = current_setting('test.e3')::uuid),
  500.00::numeric, 'LI-10: 1.5 × 333.33 = 499.995 rounds half away from zero to 500.00');

-- Rejections -------------------------------------------------------------------
select throws_like(format(
  'select public.create_ledger_entry(p_business_customer_id := %L::uuid, p_entry_type := ''debt'', p_amount := 50000, p_description := ''Wrong total'', p_client_request_id := ''b40aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaa04'', p_items := %L::jsonb)',
  current_setting('test.bc'),
  '[{"name":"Sugar","quantity":2,"unit_price":15000},{"name":"Rice","quantity":1,"unit_price":22000}]'),
  '%does not match amount%',
  'LI-11: an items total that differs from the amount is rejected');
select is(
  (select count(*)::integer from public.ledger_entries where client_request_id = 'b40aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaa04'),
  0, 'LI-12: a rejected itemized entry leaves no ledger entry behind');

select throws_like(format(
  'select public.create_ledger_entry(p_business_customer_id := %L::uuid, p_entry_type := ''payment'', p_amount := 10, p_description := ''Payment'', p_items := %L::jsonb)',
  current_setting('test.bc'), '[{"name":"Sugar","quantity":1,"unit_price":10}]'),
  '%only allowed on debt entries%',
  'LI-13: items on a payment are rejected');

select throws_like(format(
  'select public.create_ledger_entry(p_business_customer_id := %L::uuid, p_entry_type := ''debt'', p_amount := 10, p_description := ''Zero qty'', p_items := %L::jsonb)',
  current_setting('test.bc'), '[{"name":"Sugar","quantity":0,"unit_price":10}]'),
  '%Invalid item quantity%',
  'LI-14: a zero quantity is rejected');

select throws_like(format(
  'select public.create_ledger_entry(p_business_customer_id := %L::uuid, p_entry_type := ''debt'', p_amount := 10, p_description := ''Bad qty'', p_items := %L::jsonb)',
  current_setting('test.bc'), '[{"name":"Sugar","quantity":"1.2345","unit_price":10}]'),
  '%Invalid item quantity%',
  'LI-15: a quantity with more than 3 decimals is rejected');

select throws_like(format(
  'select public.create_ledger_entry(p_business_customer_id := %L::uuid, p_entry_type := ''debt'', p_amount := 10, p_description := ''Bad price'', p_items := %L::jsonb)',
  current_setting('test.bc'), '[{"name":"Sugar","quantity":1,"unit_price":"abc"}]'),
  '%Invalid item unit price%',
  'LI-16: a non-numeric unit price is rejected');

select throws_like(format(
  'select public.create_ledger_entry(p_business_customer_id := %L::uuid, p_entry_type := ''debt'', p_amount := 10, p_description := ''Negative price'', p_items := %L::jsonb)',
  current_setting('test.bc'), '[{"name":"Sugar","quantity":1,"unit_price":-10}]'),
  '%Invalid item unit price%',
  'LI-17: a negative unit price is rejected');

select throws_like(format(
  'select public.create_ledger_entry(p_business_customer_id := %L::uuid, p_entry_type := ''debt'', p_amount := 10, p_description := ''No name'', p_items := %L::jsonb)',
  current_setting('test.bc'), '[{"name":"   ","quantity":1,"unit_price":10}]'),
  '%Item name is required%',
  'LI-18: a blank item name is rejected');

select throws_like(format(
  'select public.create_ledger_entry(p_business_customer_id := %L::uuid, p_entry_type := ''debt'', p_amount := 51, p_description := ''Too many'', p_items := %L::jsonb)',
  current_setting('test.bc'),
  (select jsonb_agg(jsonb_build_object('name','Item '||g,'quantity',1,'unit_price',1))::text from generate_series(1,51) g)),
  '%Too many items%',
  'LI-19: more than 50 items are rejected');

-- Idempotent replay -------------------------------------------------------------
select is(
  public.create_ledger_entry(
    p_business_customer_id := current_setting('test.bc')::uuid,
    p_entry_type := 'debt', p_amount := 52000,
    p_description := 'Groceries (replayed with different items)',
    p_client_request_id := 'b40aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaa01',
    p_items := '[{"name":"Flour","quantity":1,"unit_price":52000}]'::jsonb)::text,
  current_setting('test.e1'), 'LI-20: a replay returns the original entry');
select is(
  (select array_agg(item_name order by line_no) from public.ledger_entry_items where entry_id = current_setting('test.e1')::uuid),
  array['Sugar','Rice'], 'LI-21: a replay never changes or duplicates items');

-- Backward compatibility ----------------------------------------------------------
select set_config('test.e4',public.create_ledger_entry(
  p_business_customer_id := current_setting('test.bc')::uuid,
  p_entry_type := 'debt', p_amount := 700,
  p_description := 'Plain debt, old client',
  p_client_request_id := 'b40aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaa05')::text,true);
select set_config('test.e5',public.create_ledger_entry(
  p_business_customer_id := current_setting('test.bc')::uuid,
  p_entry_type := 'debt', p_amount := 800,
  p_description := 'Toggle off sends an empty list',
  p_client_request_id := 'b40aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaa06',
  p_items := '[]'::jsonb)::text,true);
select is(
  (select count(*)::integer from public.ledger_entry_items
    where entry_id in (current_setting('test.e4')::uuid, current_setting('test.e5')::uuid)),
  0, 'LI-22: entries without items (missing or empty list) work as before');

-- Visibility ----------------------------------------------------------------------
select throws_ok(format(
  'insert into public.ledger_entry_items(entry_id,line_no,item_name,quantity,unit_price,line_total) values (%L::uuid,9,''Forged'',1,1,1)',
  current_setting('test.e4')),
  '42501', null, 'LI-23: even the merchant cannot insert items directly');

select set_config('request.jwt.claim.sub','b4022222-2222-2222-2222-222222222222',true);
select is(
  (select count(*)::integer from public.ledger_entry_items where entry_id = current_setting('test.e1')::uuid),
  2, 'LI-24: the linked customer sees the items of their entry');

select set_config('request.jwt.claim.sub','b4033333-3333-3333-3333-333333333333',true);
select is(
  (select count(*)::integer from public.ledger_entry_items),
  0, 'LI-25: an unrelated user sees no items');

-- Immutability (even for the table owner) -----------------------------------------
reset role;
select throws_ok(format(
  'update public.ledger_entry_items set quantity = 9 where entry_id = %L::uuid',
  current_setting('test.e1')),
  '55000', null, 'LI-26: items are immutable');

select * from finish();
rollback;
