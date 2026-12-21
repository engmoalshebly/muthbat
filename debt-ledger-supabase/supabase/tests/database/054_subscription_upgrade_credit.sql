-- 054_subscription_upgrade_credit.sql
-- Upgrading keeps the value of paid days, a lower plan can't replace a running
-- higher one, wallet requests record the USD price, and the owner hears back
-- when a payment is reviewed.
begin;
select plan(9);

insert into auth.users (
  instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
  raw_app_meta_data,raw_user_meta_data,created_at,updated_at
) values
  ('00000000-0000-0000-0000-000000000000','a5411111-1111-1111-1111-111111111111','authenticated','authenticated','credit-owner@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now());

update public.subscription_payment_methods
   set account_name = 'Muthbat', account_number = '777000111', is_active = true
 where code = 'jaib';

set local role service_role;
select public.service_grant_subscription('a5411111-1111-1111-1111-111111111111','merchant',now() + interval '90 days','manual','test');
reset role;

set local role authenticated;
select set_config('request.jwt.claim.sub','a5411111-1111-1111-1111-111111111111',true);
select set_config('test.req1',public.submit_subscription_payment(
  'merchant','month','jaib',600,'YER','TX-CREDIT-1','b5400000-0000-4000-8000-000000000001','test')::text,true);
select set_config('test.req2',public.submit_subscription_payment(
  'merchant','month','jaib',600,'YER','TX-CREDIT-2','b5400000-0000-4000-8000-000000000002','test')::text,true);
reset role;

select is((select expected_usd from public.subscription_payment_requests where id=current_setting('test.req1')::uuid),
  (select (prices #>> '{USD,month}')::numeric(14,2) from public.subscription_plans where code='merchant'),
  'CREDIT-01: a wallet request records the plan''s USD price');

select public.service_review_subscription_payment(current_setting('test.req1')::uuid, true, 'verified');
select public.service_review_subscription_payment(current_setting('test.req2')::uuid, false, 'المبلغ ناقص');

select is((select data ->> 'kind' from public.notifications where entity_id=current_setting('test.req1')::uuid),
  'subscription_payment_approved', 'CREDIT-02: the owner is told the payment was approved');
select ok((select body like '%المبلغ ناقص%' and data ->> 'kind' = 'subscription_payment_rejected'
             from public.notifications where entity_id=current_setting('test.req2')::uuid),
  'CREDIT-03: the owner is told why the payment was rejected');

-- Merchant now runs about 120 days; upgrading to pro for 30 converts them.
select set_config('test.left_days',
  (extract(epoch from (current_period_end - now())) / 86400.0)::text, true)
  from public.account_subscriptions where user_id='a5411111-1111-1111-1111-111111111111';
select set_config('test.pro_end',
  (private.extend_subscription('a5411111-1111-1111-1111-111111111111','pro',30,'manual','changed','upgrade')).current_period_end::text,
  true);

select ok(abs(extract(epoch from (current_setting('test.pro_end')::timestamptz - now())) / 86400.0
              - (30 + ceil(current_setting('test.left_days')::numeric
                     * (select (prices #>> '{USD,month}')::numeric from public.subscription_plans where code='merchant')
                     / (select (prices #>> '{USD,month}')::numeric from public.subscription_plans where code='pro')))) < 1,
  'CREDIT-04: upgrading converts the paid days left by price');
select ok((select note like '%upgrade_credit_days=%' from private.subscription_events
            where user_id='a5411111-1111-1111-1111-111111111111' and to_plan='pro'
            order by created_at desc limit 1),
  'CREDIT-05: the upgrade records the days it credited');

set local role service_role;
select set_config('test.code',(select code from public.service_create_activation_codes('merchant',30,1)),true);
reset role;

set local role authenticated;
select set_config('request.jwt.claim.sub','a5411111-1111-1111-1111-111111111111',true);
select is(public.redeem_activation_code(current_setting('test.code')) ->> 'error', 'higher_plan_active',
  'CREDIT-06: a merchant code cannot replace a running pro plan');
select throws_ok($$select public.submit_subscription_payment('merchant','month','jaib',600,'YER','TX-CREDIT-3','b5400000-0000-4000-8000-000000000003',null)$$,
  '55000', 'higher_plan_active', 'CREDIT-07: nor can a merchant wallet request');
reset role;

select is((select status from private.activation_codes
            where code_hash = private.activation_code_hash(current_setting('test.code'))),
  'available', 'CREDIT-08: the refused code stays unused');
select is((select plan_code from public.account_subscriptions where user_id='a5411111-1111-1111-1111-111111111111'),
  'pro', 'CREDIT-09: the owner stays on pro');

select * from finish();
rollback;
