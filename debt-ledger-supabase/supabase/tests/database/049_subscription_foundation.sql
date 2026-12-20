-- 049_subscription_foundation.sql
-- Plans count customers, statements, currencies and businesses, but only once
-- enforcement is on; recording entries is never limited, and archiving or
-- removing a currency always works.
begin;
select plan(20);

insert into auth.users (
  instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
  raw_app_meta_data,raw_user_meta_data,created_at,updated_at
) values
  ('00000000-0000-0000-0000-000000000000','a4911111-1111-1111-1111-111111111111','authenticated','authenticated','sub-merchant@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','a4922222-2222-2222-2222-222222222222','authenticated','authenticated','sub-customer-one@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','a4933333-3333-3333-3333-333333333333','authenticated','authenticated','sub-customer-two@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','a4944444-4444-4444-4444-444444444444','authenticated','authenticated','sub-customer-three@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now());

select set_config('test.c1',(select id::text from public.customers where user_id='a4922222-2222-2222-2222-222222222222'),true);
select set_config('test.c2',(select id::text from public.customers where user_id='a4933333-3333-3333-3333-333333333333'),true);
select set_config('test.c3',(select id::text from public.customers where user_id='a4944444-4444-4444-4444-444444444444'),true);

-- A tiny test plan: 1 customer (+1 grace), 1 statement a month, 2 currencies, 1 business.
insert into public.subscription_plans(code,name_ar,sort_order,is_public,limits)
values ('tiny_test','تجربة',99,false,'{"customers":1,"statements_per_month":1,"currencies":2,"businesses":1}');
update private.subscription_config set customer_grace_min = 1, customer_grace_percent = 0;

select is((select enforce_limits from private.subscription_config), false,
  'SUB-01: limits ship switched off');
select is((select signup_plan_code from private.subscription_config), 'founder',
  'SUB-02: new owners start as founders');

set local role authenticated;
select set_config('request.jwt.claim.sub','a4911111-1111-1111-1111-111111111111',true);
select set_config('test.biz',public.create_business('Subscription Store','retail','YER')::text,true);
reset role;

select is((select plan_code from public.account_subscriptions where user_id='a4911111-1111-1111-1111-111111111111'),
  'founder', 'SUB-03: the first business starts a founder subscription');
select is((select count(*)::int from private.subscription_events
            where user_id='a4911111-1111-1111-1111-111111111111' and event_type='created'),
  1, 'SUB-04: the start is recorded');

-- Put the owner on the tiny plan, still with enforcement off.
set local role service_role;
select public.service_grant_subscription('a4911111-1111-1111-1111-111111111111','tiny_test',now() + interval '30 days','manual','test');
reset role;

set local role authenticated;
select set_config('request.jwt.claim.sub','a4911111-1111-1111-1111-111111111111',true);
select set_config('test.bc1',public.add_business_customer(current_setting('test.biz')::uuid,current_setting('test.c1')::uuid,'Sub One',null)::text,true);
select set_config('test.bc2',public.add_business_customer(current_setting('test.biz')::uuid,current_setting('test.c2')::uuid,'Sub Two',null)::text,true);
select lives_ok($$select public.add_business_customer(current_setting('test.biz')::uuid,current_setting('test.c3')::uuid,'Sub Three',null)$$,
  'SUB-05: with enforcement off, a third customer is accepted past the limit');
reset role;

update public.business_customers set is_archived = true
 where business_id = current_setting('test.biz')::uuid and local_display_name = 'Sub Three';
update private.subscription_config set enforce_limits = true;

-- Customers: limit 1 + grace 1 = 2 active; a third is refused.
select throws_ok($$update public.business_customers set is_archived = false
                    where business_id = current_setting('test.biz')::uuid and local_display_name = 'Sub Three'$$,
  'PLN01', 'plan_limit_reached', 'SUB-06: restoring an archived customer past the limit is refused');

set local role authenticated;
select set_config('request.jwt.claim.sub','a4911111-1111-1111-1111-111111111111',true);

select lives_ok($$select public.create_ledger_entry(
  p_business_customer_id := current_setting('test.bc2')::uuid,
  p_entry_type := 'debt', p_amount := 25, p_description := 'Over the limit debt',
  p_client_request_id := 'a49aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaa1')$$,
  'SUB-07: debts are still recorded for a business at its limit');
select lives_ok($$select public.create_ledger_entry(
  p_business_customer_id := current_setting('test.bc2')::uuid,
  p_entry_type := 'payment', p_amount := 5, p_description := 'Over the limit payment',
  p_client_request_id := 'a49aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaa2')$$,
  'SUB-08: payments are still recorded for a business at its limit');
reset role;

select lives_ok($$update public.business_customers set is_archived = true
                   where id = current_setting('test.bc2')::uuid$$,
  'SUB-09: archiving always works');
select lives_ok($$update public.business_customers set is_archived = false
                   where id = current_setting('test.bc2')::uuid$$,
  'SUB-10: restoring within the limit works');

-- Statements: one a month for this business.
set local role authenticated;
select set_config('request.jwt.claim.sub','a4911111-1111-1111-1111-111111111111',true);
select lives_ok($$select public.create_statement(
  p_scope := 'business_customer', p_business_customer_id := current_setting('test.bc1')::uuid,
  p_period_from := now() - interval '30 days', p_period_to := now(), p_currency_code := 'YER')$$,
  'SUB-11: the first statement of the month is created');
select throws_ok($$select public.create_statement(
  p_scope := 'business_customer', p_business_customer_id := current_setting('test.bc1')::uuid,
  p_period_from := now() - interval '20 days', p_period_to := now(), p_currency_code := 'YER')$$,
  'PLN01', 'plan_limit_reached', 'SUB-12: a second statement in the month is refused');

-- Currencies: base + 1 allowed; growing to 3 is refused, shrinking works.
select lives_ok($$select public.update_business_currencies(current_setting('test.biz')::uuid, array['SAR'])$$,
  'SUB-13: a second currency fits the plan');
select throws_ok($$select public.update_business_currencies(current_setting('test.biz')::uuid, array['SAR','USD'])$$,
  'PLN01', 'plan_limit_reached', 'SUB-14: a third currency is refused');
select lives_ok($$select public.update_business_currencies(current_setting('test.biz')::uuid, array[]::text[])$$,
  'SUB-15: removing an unused currency always works');

-- Businesses: one active business.
select throws_ok($$select public.create_business('Second Store','retail','YER')$$,
  'PLN01', 'plan_limit_reached', 'SUB-16: a second business is refused');

select is((public.my_subscription()->>'plan_code'), 'tiny_test',
  'SUB-17: the owner reads their own plan');
select is((public.my_subscription()->'usage'->0->>'customers')::int, 2,
  'SUB-18: usage counts active customers only');
reset role;

-- An expired subscription past its grace period falls back to free.
update public.account_subscriptions
   set current_period_end = now() - interval '30 days', grace_days = 7
 where user_id = 'a4911111-1111-1111-1111-111111111111';
select is(private.effective_plan_code('a4911111-1111-1111-1111-111111111111'), 'free',
  'SUB-19: an expired subscription falls back to free');

set local role authenticated;
select throws_ok($$select public.service_grant_subscription('a4911111-1111-1111-1111-111111111111','pro',null)$$,
  '42501', null, 'SUB-20: a signed-in user cannot grant themselves a plan');
reset role;

select * from finish();
rollback;
