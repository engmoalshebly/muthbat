-- 050_subscription_payments.sql
-- Codes are single-use, extend a running plan, and are never stored in plain
-- text; wallet transfers wait for an operator, cannot reuse a reference, and
-- founders cannot spend money or codes on a plan they already exceed.
begin;
select plan(24);

insert into auth.users (
  instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
  raw_app_meta_data,raw_user_meta_data,created_at,updated_at
) values
  ('00000000-0000-0000-0000-000000000000','a5011111-1111-1111-1111-111111111111','authenticated','authenticated','pay-owner@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','a5022222-2222-2222-2222-222222222222','authenticated','authenticated','pay-other@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','a5033333-3333-3333-3333-333333333333','authenticated','authenticated','pay-founder@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now());

-- Owners 1 and 2 start on free; owner 3 stays a founder.
insert into public.account_subscriptions(user_id, plan_code, source) values
  ('a5011111-1111-1111-1111-111111111111','free','manual'),
  ('a5022222-2222-2222-2222-222222222222','free','manual'),
  ('a5033333-3333-3333-3333-333333333333','founder','founder');

update public.subscription_payment_methods
   set account_name = 'Muthbat Test', account_number = '700000000', is_active = true
 where code = 'jaib';

-- ---------- Codes ----------
set local role service_role;
create temp table _codes as
  select * from public.service_create_activation_codes('merchant', 30, 3, 'Test agent', null, null);
reset role;

select is((select count(*)::int from _codes), 3, 'PAY-01: a batch returns its codes');
select ok((select bool_and(code ~ '^MTB-[A-HJKMNP-Z2-9]{4}-[A-HJKMNP-Z2-9]{4}-[A-HJKMNP-Z2-9]{4}$') from _codes),
  'PAY-02: codes use the unambiguous format');
select is((select count(*)::int from private.activation_codes c join _codes x on true
            where c.code_hash = x.code), 0, 'PAY-03: no code is stored in plain text');
grant select on _codes to authenticated;

set local role authenticated;
select set_config('request.jwt.claim.sub','a5011111-1111-1111-1111-111111111111',true);
select is(public.redeem_activation_code('MTB-AAAA-AAAA-AAAA')->>'error', 'invalid_code',
  'PAY-04: a wrong code is refused without raising');
select is(public.redeem_activation_code(lower(replace((select code from _codes order by code limit 1), '-', ' ')))->>'ok',
  'true', 'PAY-05: a code is accepted in lower case with spaces');
select is((select plan_code from public.account_subscriptions where user_id = auth.uid()), 'merchant',
  'PAY-06: the code switches the plan');
select ok((select current_period_end between now() + interval '29 days' and now() + interval '31 days'
             from public.account_subscriptions where user_id = auth.uid()),
  'PAY-07: the plan runs for the code''s 30 days');
select is(public.redeem_activation_code((select code from _codes order by code limit 1))->>'error',
  'already_redeemed_by_you', 'PAY-08: a code cannot be used twice');
select is(public.redeem_activation_code((select code from _codes order by code offset 1 limit 1))->>'ok',
  'true', 'PAY-09: a second code of the same plan is accepted');
select ok((select current_period_end between now() + interval '59 days' and now() + interval '61 days'
             from public.account_subscriptions where user_id = auth.uid()),
  'PAY-10: a second code extends from the current end, not from today');

select set_config('request.jwt.claim.sub','a5022222-2222-2222-2222-222222222222',true);
select is(public.redeem_activation_code((select code from _codes order by code limit 1))->>'error',
  'already_redeemed', 'PAY-11: another owner cannot reuse a redeemed code');

select set_config('request.jwt.claim.sub','a5033333-3333-3333-3333-333333333333',true);
select is(public.redeem_activation_code((select code from _codes order by code offset 2 limit 1))->>'error',
  'founder_active', 'PAY-12: a founder is not charged a code');
reset role;
select is((select status from private.activation_codes
            where code_hash = private.activation_code_hash((select code from _codes order by code offset 2 limit 1))),
  'available', 'PAY-13: the code a founder tried stays available');

set local role service_role;
select is(public.service_revoke_activation_code((select code from _codes order by code offset 2 limit 1)), true,
  'PAY-14: an unsold code can be revoked');
reset role;

-- ---------- Wallet transfers ----------
set local role authenticated;
select set_config('request.jwt.claim.sub','a5022222-2222-2222-2222-222222222222',true);
select set_config('test.pay', public.submit_subscription_payment(
  'pro','quarter','jaib',4500,'YER','TX-12345','a50aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaa1')::text, true);
select is(public.submit_subscription_payment(
  'pro','quarter','jaib',4500,'YER','TX-12345','a50aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaa1')::text,
  current_setting('test.pay'), 'PAY-15: a retried submission returns the same request');
select throws_ok($$select public.submit_subscription_payment(
  'pro','month','jaib',1500,'YER',' tx-12345 ','a50aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaa2')$$,
  '23505', null, 'PAY-16: a wallet reference cannot be claimed twice');
select throws_ok($$select public.submit_subscription_payment(
  'pro','month','kuraimi',1500,'YER','TX-999','a50aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaa3')$$,
  '22023', null, 'PAY-17: an inactive wallet is refused');
select is((select status from public.subscription_payment_requests where id = current_setting('test.pay')::uuid),
  'pending', 'PAY-18: the owner sees their pending request');
select is((select plan_code from public.account_subscriptions where user_id = auth.uid()), 'free',
  'PAY-19: nothing changes before review');
select throws_ok($$select public.service_review_subscription_payment(current_setting('test.pay')::uuid, true)$$,
  '42501', null, 'PAY-20: an owner cannot approve their own payment');

select set_config('request.jwt.claim.sub','a5011111-1111-1111-1111-111111111111',true);
select is((select count(*)::int from public.subscription_payment_requests), 0,
  'PAY-21: owners cannot see each other''s payments');
reset role;

set local role service_role;
select public.service_review_subscription_payment(current_setting('test.pay')::uuid, true, 'checked');
reset role;
select ok((select plan_code = 'pro' and current_period_end between now() + interval '90 days' and now() + interval '92 days'
             from public.account_subscriptions where user_id = 'a5022222-2222-2222-2222-222222222222'),
  'PAY-22: approval grants the paid quarter');
select throws_ok($$select public.service_review_subscription_payment(current_setting('test.pay')::uuid, false)$$,
  '55000', null, 'PAY-23: a reviewed payment cannot be reviewed again');

set local role authenticated;
select set_config('request.jwt.claim.sub','a5033333-3333-3333-3333-333333333333',true);
select throws_ok($$select public.submit_subscription_payment(
  'pro','month','jaib',1500,'YER','TX-777','a50aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaa4')$$,
  '55000', 'founder_active', 'PAY-24: a founder is not asked to pay');
reset role;

select * from finish();
rollback;
