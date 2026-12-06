-- 038_account_deletion.sql
-- Closing an account removes the person's identity and access while the
-- immutable financial records of the stores stay intact.
begin;
select plan(17);

insert into auth.users (
  instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
  raw_app_meta_data,raw_user_meta_data,created_at,updated_at
) values
  ('00000000-0000-0000-0000-000000000000','a8111111-1111-1111-1111-111111111111','authenticated','authenticated','ad-merchant@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','a8222222-2222-2222-2222-222222222222','authenticated','authenticated','ad-customer@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','a8333333-3333-3333-3333-333333333333','authenticated','authenticated','ad-loner@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now());

select set_config('test.customer_id',(select id::text from public.customers where user_id='a8222222-2222-2222-2222-222222222222'),true);
select set_config('test.loner_id',(select id::text from public.customers where user_id='a8333333-3333-3333-3333-333333333333'),true);

set local role authenticated;
select set_config('request.jwt.claim.sub','a8111111-1111-1111-1111-111111111111',true);
select set_config('test.biz',public.create_business('Deletion Store','retail','YER')::text,true);
select set_config('test.bc',public.add_business_customer(current_setting('test.biz')::uuid,current_setting('test.customer_id')::uuid,'AD Customer',null)::text,true);
select set_config('test.link',public.request_customer_link(current_setting('test.bc')::uuid)::text,true);
select set_config('request.jwt.claim.sub','a8222222-2222-2222-2222-222222222222',true);
select public.respond_link_request(current_setting('test.link')::uuid,true);
select set_config('request.jwt.claim.sub','a8111111-1111-1111-1111-111111111111',true);
select public.create_ledger_entry(
  p_business_customer_id := current_setting('test.bc')::uuid,
  p_entry_type := 'debt', p_amount := 100,
  p_description := 'Debt kept after deletion',
  p_client_request_id := 'a8aaaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaa1');

select throws_ok(
  $$select public.service_close_user_account('a8222222-2222-2222-2222-222222222222')$$,
  '42501', null, 'AD-01: a signed-in user cannot call the service function');
reset role;
set local role anon;
select throws_ok(
  $$select public.service_close_user_account('a8222222-2222-2222-2222-222222222222')$$,
  '42501', null, 'AD-02: an anonymous caller cannot call the service function');
reset role;

insert into public.device_installations (user_id, device_id, platform)
values ('a8222222-2222-2222-2222-222222222222','a8dddddd-dddd-4ddd-8ddd-dddddddddddd','android');
insert into public.device_push_tokens (user_id, device_id, platform, push_token)
values ('a8222222-2222-2222-2222-222222222222','a8dddddd-dddd-4ddd-8ddd-dddddddddddd','android','ad-test-token');

-- ---------- customer closes their account ----------
set local role service_role;
select is(
  public.service_close_user_account('a8222222-2222-2222-2222-222222222222')->>'status',
  'closed', 'AD-03: the service role closes a customer account');
select is(
  public.service_close_user_account('a8222222-2222-2222-2222-222222222222')->>'status',
  'already_closed', 'AD-04: closing twice is idempotent');
reset role;

select is(
  (select status::text || '/' || display_name from public.profiles where id='a8222222-2222-2222-2222-222222222222'),
  'closed/حساب محذوف', 'AD-05: the profile is anonymised and closed');
select is(
  (select user_id from public.customers where id=current_setting('test.customer_id')::uuid),
  null, 'AD-06: the customer identity is detached from the person');
select is(
  (select link_status::text from public.business_customers where id=current_setting('test.bc')::uuid),
  'unlinked', 'AD-07: the store keeps its customer, now unlinked');
select is(
  (select count(*) from public.device_push_tokens where user_id='a8222222-2222-2222-2222-222222222222')
  + (select count(*) from public.device_installations where user_id='a8222222-2222-2222-2222-222222222222'),
  0::bigint, 'AD-08: devices and push tokens are deleted');
select is(
  (select sum(case when direction='debit' then amount else -amount end) from public.ledger_entries
    where business_customer_id=current_setting('test.bc')::uuid),
  100.0000::numeric, 'AD-09: the store ledger is untouched');

set local role authenticated;
select set_config('request.jwt.claim.sub','a8222222-2222-2222-2222-222222222222',true);
select is(
  (select count(*) from public.ledger_entries),
  0::bigint, 'AD-10: a still-valid token of the closed account reads no ledger rows');
reset role;

-- ---------- a person no store knows ----------
set local role service_role;
select lives_ok(
  $$select public.service_close_user_account('a8333333-3333-3333-3333-333333333333')$$,
  'AD-11: an account without any store relation closes');
reset role;
select is(
  (select status::text from public.customers where id=current_setting('test.loner_id')::uuid),
  'closed', 'AD-12: an unreferenced customer identity is closed');

-- ---------- merchant closes their account ----------
set local role service_role;
select is(
  (public.service_close_user_account('a8111111-1111-1111-1111-111111111111')->>'closed_businesses')::int,
  1, 'AD-13: closing the owner closes the owned store');
reset role;
select is(
  (select status::text from public.businesses where id=current_setting('test.biz')::uuid),
  'closed', 'AD-14: the store is closed');
select is(
  (select count(*) from public.business_members where user_id='a8111111-1111-1111-1111-111111111111' and status='active'),
  0::bigint, 'AD-15: no active membership remains');
select is(
  (select count(*) from public.ledger_entries where business_id=current_setting('test.biz')::uuid),
  1::bigint, 'AD-16: ledger rows survive the owner deletion');

set local role authenticated;
select set_config('request.jwt.claim.sub','a8111111-1111-1111-1111-111111111111',true);
select throws_ok(format(
  'select public.create_ledger_entry(p_business_customer_id := %L::uuid, p_entry_type := ''debt'', p_amount := 5, p_description := ''After deletion'', p_client_request_id := ''a8aaaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaa2'')',
  current_setting('test.bc')),
  null, null, 'AD-17: a closed account can no longer post entries');
reset role;

select * from finish();
rollback;
