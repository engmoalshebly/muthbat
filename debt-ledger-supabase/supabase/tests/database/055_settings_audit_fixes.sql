-- 055_settings_audit_fixes.sql
-- Support requests reach a team that can answer, reminder rules need at least
-- one day, and an admin's late-dispute alert stays in the merchant workspace.
begin;
select plan(22);

insert into auth.users (
  instance_id,id,aud,role,phone,encrypted_password,phone_confirmed_at,
  raw_app_meta_data,raw_user_meta_data,created_at,updated_at
) values
  ('00000000-0000-0000-0000-000000000000','a5511111-1111-1111-1111-111111111111','authenticated','authenticated','967700000551','not-used',now(),'{}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','a5522222-2222-2222-2222-222222222222','authenticated','authenticated','967700000552','not-used',now(),'{}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','a5533333-3333-3333-3333-333333333333','authenticated','authenticated','967700000553','not-used',now(),'{}','{}',now(),now());

select ok(not has_function_privilege('authenticated','public.service_set_support_agent(text,boolean)','execute'),
  'SET-01: users cannot add themselves to the support team');
select ok(not has_function_privilege('anon','public.support_inbox(boolean)','execute'), 'SET-02: the inbox needs a sign-in');

select public.service_set_support_agent('+967 700000551', true);

set local role authenticated;
select set_config('request.jwt.claim.sub','a5522222-2222-2222-2222-222222222222',true);
select is(public.is_support_agent(), false, 'SET-03: an ordinary account is not an agent');
select throws_ok('select public.support_inbox()', '42501', null, 'SET-04: an ordinary account cannot read the inbox');
select set_config('test.req', public.request_account_service('support','مشكلة في الكشف')::text, true);
select throws_ok(format('select public.support_answer(%L,%L)', current_setting('test.req'), 'x'), '42501', null,
  'SET-05: an ordinary account cannot answer');
select lives_ok(format('select public.request_account_service(%L,%L)', 'support', repeat('a',1900)), 'SET-06: a second long message is taken');
select lives_ok(format('select public.request_account_service(%L,%L)', 'support', repeat('b',1900)), 'SET-07: a third long message is taken');

select set_config('request.jwt.claim.sub','a5511111-1111-1111-1111-111111111111',true);
select is(public.is_support_agent(), true, 'SET-08: the agent is recognised');
select is((select count(*)::int from public.notifications where entity_type='support_inbox'), 3,
  'SET-09: the agent hears about each message');
select ok(not exists(select 1 from public.notifications where entity_type='support_inbox' and body like '%الكشف%'),
  'SET-10: the message text is not in the notification');
select ok((select bool_or(x->>'id' = current_setting('test.req') and x->>'person_phone' = '967700000552')
             from jsonb_array_elements(public.support_inbox()) x), 'SET-11: the inbox shows the request and who sent it');
select lives_ok(format('select public.support_answer(%L,%L)', current_setting('test.req'), 'تم الحل'), 'SET-12: the agent answers');
select throws_ok(format('select public.support_answer(%L,%L)', current_setting('test.req'), 'مرة أخرى'), '55000', null,
  'SET-13: a closed request is not answered twice');

select set_config('request.jwt.claim.sub','a5522222-2222-2222-2222-222222222222',true);
select is((select status || ':' || response from public.account_service_requests where id=current_setting('test.req')::uuid),
  'completed:تم الحل', 'SET-14: the person sees the answer');
select is((select data->>'workspace' from public.notifications where entity_type='support_request'),
  'customer', 'SET-15: the person is told where they will see it');
reset role;

select set_config('request.jwt.claim.sub','a5511111-1111-1111-1111-111111111111',true);
do $$
declare b uuid; c uuid; bc uuid; e uuid; d uuid; a uuid; r uuid;
begin
  insert into public.businesses(owner_user_id,name,business_type,currency_code)
    values('a5511111-1111-1111-1111-111111111111','Settings test','grocery','YER') returning id into b;
  insert into public.business_members(business_id,user_id,role) values
    (b,'a5511111-1111-1111-1111-111111111111','owner'),(b,'a5533333-3333-3333-3333-333333333333','admin');
  select id into c from public.customers where user_id='a5522222-2222-2222-2222-222222222222';
  insert into public.business_customers(business_id,customer_id,local_display_name,link_status,created_by_user_id)
    values(b,c,'Customer','linked','a5511111-1111-1111-1111-111111111111') returning id into bc;
  insert into public.ledger_entries(business_id,business_customer_id,customer_id,entry_type,direction,amount,currency_code,description,client_request_id,created_by_user_id)
    values(b,bc,c,'debt','debit',100,'YER','Debt',gen_random_uuid(),'a5511111-1111-1111-1111-111111111111') returning id into e;
  perform set_config('request.jwt.claim.sub','a5522222-2222-2222-2222-222222222222',true);
  insert into public.disputes(business_id,entry_id,customer_id,opened_by_user_id,reason,description)
    values(b,e,c,'a5522222-2222-2222-2222-222222222222','wrong_amount','المبلغ غير صحيح') returning id into d;
  select id into a from public.automation_rules where business_id=b and trigger_type='dispute_sla';
  insert into public.automation_runs(rule_id,run_key) values(a,'settings-055') returning id into r;
  perform public.service_dispatch_automation(r,'a5511111-1111-1111-1111-111111111111','system','late','late','dispute',d,'{}',true);
  perform set_config('test.run', r::text, true);
  perform set_config('test.biz', b::text, true);
end $$;
select is((select count(*)::int from public.notifications where data->>'automation_run_id'=current_setting('test.run') and data->>'workspace'='merchant'),
  2, 'SET-16: owner and admin get the late-dispute alert in the merchant workspace');
select throws_ok(format('update public.automation_rules set offset_days=0 where business_id=%L and trigger_type=%L', current_setting('test.biz'),'after_due'),
  '23514', null, 'SET-17: a late reminder cannot fall on the due day');
select lives_ok(format('update public.automation_rules set offset_days=1 where business_id=%L and trigger_type=%L', current_setting('test.biz'),'after_due'),
  'SET-18: one day after is fine');

set local role authenticated;
select set_config('request.jwt.claim.sub','a5533333-3333-3333-3333-333333333333',true);
select set_config('test.req2', public.request_account_service('support','سؤال آخر')::text, true);
select set_config('request.jwt.claim.sub','a5511111-1111-1111-1111-111111111111',true);
select throws_ok(format('select public.support_answer(%L,%L)', current_setting('test.req2'), ''), '22023', null,
  'SET-19: an unanswered request is not closed without a reply');
select lives_ok(format('select public.support_answer(%L,%L,false)', current_setting('test.req2'), repeat('r',4000)),
  'SET-20: the replies may fill the space');
select lives_ok(format('select public.support_answer(%L,%L)', current_setting('test.req2'), ''),
  'SET-21: a full request can still be closed');
select ok(not exists(select 1 from jsonb_array_elements(public.support_inbox()) x where x->>'id'=current_setting('test.req2')),
  'SET-22: it leaves the open list');
reset role;

select * from finish();
rollback;
