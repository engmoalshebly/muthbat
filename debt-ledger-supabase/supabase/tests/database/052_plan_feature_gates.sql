-- 052_plan_feature_gates.sql
-- Automation, advanced accounting, the statement watermark and storage follow
-- the store owner's plan, but only once enforcement is on; any member can
-- read what the store's plan includes.
begin;
select plan(16);

insert into auth.users (
  instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
  raw_app_meta_data,raw_user_meta_data,created_at,updated_at
) values
  ('00000000-0000-0000-0000-000000000000','a5211111-1111-1111-1111-111111111111','authenticated','authenticated','gate-owner@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','a5222222-2222-2222-2222-222222222222','authenticated','authenticated','gate-accountant@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','a5233333-3333-3333-3333-333333333333','authenticated','authenticated','gate-stranger@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now());

set local role authenticated;
select set_config('request.jwt.claim.sub','a5211111-1111-1111-1111-111111111111',true);
select set_config('test.biz',public.create_business('Gate Store','retail','YER')::text,true);
reset role;

insert into public.business_members(business_id,user_id,role)
values (current_setting('test.biz')::uuid,'a5222222-2222-2222-2222-222222222222','accountant');

-- A small balanced manual journal, posted as the accountant.
create function pg_temp.post_journal(p_ref text) returns uuid language sql as $$
  select public.post_manual_journal(
    current_setting('test.biz')::uuid, current_date, 'Gate adjustment',
    jsonb_build_array(
      jsonb_build_object('account_id',(select id from public.chart_of_accounts where business_id=current_setting('test.biz')::uuid and account_code='1000'),'debit_amount',5,'credit_amount',0),
      jsonb_build_object('account_id',(select id from public.chart_of_accounts where business_id=current_setting('test.biz')::uuid and account_code='4000'),'debit_amount',0,'credit_amount',5)),
    p_ref)
$$;
grant execute on function pg_temp.post_journal(text) to authenticated;

-- Free plan for the owner, still with enforcement off.
set local role service_role;
select public.service_grant_subscription('a5211111-1111-1111-1111-111111111111','free',null,'manual','test');
reset role;

set local role authenticated;
select set_config('request.jwt.claim.sub','a5222222-2222-2222-2222-222222222222',true);
select is((public.business_plan(current_setting('test.biz')::uuid) ->> 'plan_code'), 'free',
  'GATE-01: a team member reads the owner''s plan for the store');
select is((public.business_plan(current_setting('test.biz')::uuid) -> 'features' ->> 'automation')::boolean, true,
  'GATE-02: with enforcement off, automation is open on the free plan');
select lives_ok($$select pg_temp.post_journal('GATE-OFF')$$,
  'GATE-03: with enforcement off, a manual journal posts on the free plan');
select set_config('request.jwt.claim.sub','a5233333-3333-3333-3333-333333333333',true);
select throws_ok($$select public.business_plan(current_setting('test.biz')::uuid)$$,
  '42501', null, 'GATE-04: a stranger cannot read the store''s plan');
reset role;

update private.subscription_config set enforce_limits = true;

set local role authenticated;
select set_config('request.jwt.claim.sub','a5222222-2222-2222-2222-222222222222',true);
select is((public.business_plan(current_setting('test.biz')::uuid) -> 'features' ->> 'automation')::boolean, false,
  'GATE-05: enforced, the free plan has no automatic reminders');
select is((public.business_plan(current_setting('test.biz')::uuid) -> 'features' ->> 'advanced_accounting')::boolean, false,
  'GATE-06: enforced, the free plan has no advanced accounting');
select is((public.business_plan(current_setting('test.biz')::uuid) -> 'required_plans' ->> 'automation'), 'merchant',
  'GATE-07: the cheapest plan with automation is merchant');
select is((public.business_plan(current_setting('test.biz')::uuid) -> 'required_plans' ->> 'advanced_accounting'), 'pro',
  'GATE-08: the cheapest plan with advanced accounting is pro');
select throws_ok($$select pg_temp.post_journal('GATE-ON')$$,
  'PLN01', 'plan_feature_unavailable', 'GATE-09: enforced, the free plan cannot post a manual journal');
select throws_ok($$select public.close_accounting_period(current_setting('test.biz')::uuid, date_trunc('month', current_date - interval '2 months')::date, (date_trunc('month', current_date - interval '1 month') - interval '1 day')::date)$$,
  'PLN01', 'plan_feature_unavailable', 'GATE-10: enforced, the free plan cannot close a period');
select ok((select count(*) from public.account_trial_balance where business_id = current_setting('test.biz')::uuid) > 0,
  'GATE-11: the trial balance stays readable on the free plan');
reset role;

set local role service_role;
select is((public.service_business_plan(current_setting('test.biz')::uuid) -> 'features' ->> 'statement_watermark')::boolean, true,
  'GATE-12: enforced, free statements carry the watermark');
-- Free allows 100 MB.
select lives_ok($$select public.service_assert_storage_capacity(current_setting('test.biz')::uuid, 50 * 1048576)$$,
  'GATE-13: an upload within the plan''s storage is accepted');
select throws_ok($$select public.service_assert_storage_capacity(current_setting('test.biz')::uuid, 101 * 1048576)$$,
  'PLN01', 'plan_limit_reached', 'GATE-14: an upload past the plan''s storage is refused');
select public.service_grant_subscription('a5211111-1111-1111-1111-111111111111','pro',now() + interval '30 days','manual','test');
reset role;

set local role authenticated;
select set_config('request.jwt.claim.sub','a5222222-2222-2222-2222-222222222222',true);
select lives_ok($$select pg_temp.post_journal('GATE-PRO')$$,
  'GATE-15: on pro, the manual journal posts again');
reset role;

select ok(not has_function_privilege('authenticated','public.service_business_plan(uuid)','execute')
      and not has_function_privilege('authenticated','public.service_assert_storage_capacity(uuid,bigint)','execute'),
  'GATE-16: the service functions are closed to app users');

select * from finish();
rollback;
