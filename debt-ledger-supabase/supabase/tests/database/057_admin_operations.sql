-- 057_admin_operations.sql
-- The panel's daily work: who may do it, what it changes, and that each
-- change leaves one record.
begin;
select plan(60);

insert into auth.users (instance_id,id,aud,role,phone,encrypted_password,phone_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
select '00000000-0000-0000-0000-000000000000', ('a57' || n || '1111-1111-1111-1111-111111111111')::uuid,
       'authenticated','authenticated','96770000057' || n,'not-used',now(),'{}','{}',now(),now()
  from generate_series(1, 7) n;
insert into auth.sessions(id, user_id, created_at, updated_at, aal)
select ('b57' || n || '1111-1111-1111-1111-111111111111')::uuid, ('a57' || n || '1111-1111-1111-1111-111111111111')::uuid, now(), now(), 'aal2'
  from generate_series(1, 7) n;

create function pg_temp.act_as(n int, p_aal text default 'aal2', p_code_age int default 0) returns void language sql as $$
  select set_config('request.jwt.claim.sub', 'a57' || n || '1111-1111-1111-1111-111111111111', true),
         set_config('request.jwt.claims', json_build_object(
           'sub', 'a57' || n || '1111-1111-1111-1111-111111111111', 'role', 'authenticated', 'aal', p_aal,
           'amr', json_build_array(json_build_object('method','totp','timestamp', floor(extract(epoch from now()))::bigint - p_code_age)),
           'session_id', 'b57' || n || '1111-1111-1111-1111-111111111111')::text, true);
$$;
-- 1 owner, 2 finance, 3 support, 4 auditor; 5 is a store owner; 6 an ordinary user.
select public.service_set_platform_staff('967700000571','Owner','owner');
select public.service_set_platform_staff('967700000572','Finance','finance');
select public.service_set_platform_staff('967700000573','Support','support');
select public.service_set_platform_staff('967700000574','Auditor','auditor');
insert into public.businesses(owner_user_id,name,business_type,currency_code)
values ('a5751111-1111-1111-1111-111111111111','Zeta57 Market','grocery','YER');
update public.profiles set display_name = 'Payer Fiftyseven' where id = 'a5751111-1111-1111-1111-111111111111';
delete from public.account_subscriptions where user_id = 'a5751111-1111-1111-1111-111111111111';
insert into public.account_subscriptions(user_id, plan_code, source) values ('a5751111-1111-1111-1111-111111111111','free','manual');
update public.subscription_payment_methods set account_name='Test', account_number='1', is_active=true where code='jaib';
insert into public.subscription_payment_requests(id,user_id,plan_code,billing_period,method_code,amount,currency_code,expected_usd,transfer_reference,client_request_id)
values ('c5711111-1111-1111-1111-111111111111','a5751111-1111-1111-1111-111111111111','merchant','month','jaib',500,'YER',1,'T57-1',gen_random_uuid()),
       ('c5721111-1111-1111-1111-111111111111','a5751111-1111-1111-1111-111111111111','merchant','month','jaib',400,'YER',1,'T57-2',gen_random_uuid());
insert into public.account_service_requests(id,user_id,kind,message)
values ('d5711111-1111-1111-1111-111111111111','a5751111-1111-1111-1111-111111111111','support','help me');

-- Every panel function, with who may use it.
create temp table _fn(call text, roles int[]) on commit drop;
grant select on _fn to public;
insert into _fn values
  ('admin_summary()', '{1,2,3,4}'),
  ('admin_support()', '{1,3}'),
  ('admin_support_answer(null,null,null)', '{1,3}'),
  ('admin_payments()', '{1,2}'),
  ('admin_review_payment(null,true,1,null)', '{1,2}'),
  ('admin_wallets()', '{1,2}'),
  ('admin_set_wallet(null,null,null,null,false,null)', '{1}'),
  ('admin_code_batches()', '{1,2}'),
  ('admin_batch_codes(null)', '{1,2}'),
  ('admin_create_codes(null,null,null,null)', '{1,2}'),
  ('admin_revoke_codes(null,null,null)', '{1,2}'),
  ('admin_search(null)', '{1,2,3}'),
  ('admin_person(null)', '{1,2,3}'),
  ('admin_sign_out_person(null,null)', '{1,3}'),
  ('admin_grant_subscription(null,null,null,null)', '{1,2}');
create function pg_temp.refusal(p_call text) returns text language plpgsql as $$
begin
  execute 'select public.' || p_call;
  return 'allowed';
exception when others then
  return case when sqlstate = '42501' then sqlerrm else 'allowed' end;
end $$;

select is((select count(*)::int from pg_proc p join pg_namespace n on n.oid=p.pronamespace
            where n.nspname='public' and p.proname like 'admin\_%' and has_function_privilege('anon', p.oid, 'execute')),
  0, 'AOP-01: a visitor can call no admin function');
select is((select count(*)::int from pg_proc p join pg_namespace n on n.oid=p.pronamespace
            where n.nspname='public' and p.proname like 'admin\_%'),
  (select count(*)::int + 30 from _fn), 'AOP-02: every panel function is listed in this test or in 056, 059 to 062 and 074');
select is((select count(*)::int from pg_proc p join pg_namespace n on n.oid=p.pronamespace
            where n.nspname='private' and p.proname in ('masked_phone','person_name','required_reason','require_fresh_code','require_person','apply_support_answer')
              and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute'))),
  0, 'AOP-03: the helpers are not callable from outside');

set local role authenticated;
select pg_temp.act_as(6);
select is((select count(*)::int from _fn where pg_temp.refusal(call) <> 'Not authorized'), 0, 'AOP-04: an ordinary user is refused everywhere');
select pg_temp.act_as(1, 'aal1');
select is((select count(*)::int from _fn where pg_temp.refusal(call) <> 'mfa_required'), 0, 'AOP-05: staff without the second factor are refused everywhere');
select pg_temp.act_as(1);
select is((select string_agg(call, ',') from _fn where (pg_temp.refusal(call) = 'role_denied') = (1 = any(roles))), null, 'AOP-06: what the owner may use');
select pg_temp.act_as(2);
select is((select string_agg(call, ',') from _fn where (pg_temp.refusal(call) = 'role_denied') = (2 = any(roles))), null, 'AOP-07: what finance may use');
select pg_temp.act_as(3);
select is((select string_agg(call, ',') from _fn where (pg_temp.refusal(call) = 'role_denied') = (3 = any(roles))), null, 'AOP-08: what support may use');
select pg_temp.act_as(4);
select is((select string_agg(call, ',') from _fn where (pg_temp.refusal(call) = 'role_denied') = (4 = any(roles))), null, 'AOP-09: what the auditor may use');

-- Payments
select pg_temp.act_as(2);
select ok((public.admin_summary()->>'pending_payments')::int >= 2, 'AOP-10: the home counts what waits');
select is((select x->>'phone' from jsonb_array_elements(public.admin_payments()) x where x->>'reference'='T57-1'), '96770****575', 'AOP-11: the list hides part of the number');
select throws_ok($$select public.admin_review_payment('c5711111-1111-1111-1111-111111111111',true,null,null)$$, '22023', 'rate_required', 'AOP-12: a riyal transfer needs the rate');
select throws_ok($$select public.admin_review_payment('c5721111-1111-1111-1111-111111111111',true,500,null)$$, '22023', 'amount_short', 'AOP-13: too little needs a reason');
select throws_ok($$select public.admin_review_payment('c5721111-1111-1111-1111-111111111111',false,null,' ')$$, '22023', 'reason_required', 'AOP-14: a rejection needs a reason');
select throws_ok($$select public.admin_review_payment('c5721111-1111-1111-1111-111111111111',null,null,'x y z')$$, '22023', 'decision_required', 'AOP-15: a missing decision is not a rejection');
select is(public.admin_review_payment('c5711111-1111-1111-1111-111111111111',true,500,null)->>'status', 'approved', 'AOP-16: finance approves');
select throws_ok($$select public.admin_review_payment('c5711111-1111-1111-1111-111111111111',true,500,null)$$, '55000', 'already_reviewed', 'AOP-17: once only');
select is(public.admin_review_payment('c5721111-1111-1111-1111-111111111111',false,null,'not received')->>'status', 'rejected', 'AOP-18: finance rejects');
select is((select x->>'reviewer' || ':' || (x->>'rate') from jsonb_array_elements(public.admin_payments(false)) x where x->>'reference'='T57-1'),
  'Finance:500', 'AOP-19: who approved, and at what rate');
reset role;
select is((select plan_code from public.account_subscriptions where user_id='a5751111-1111-1111-1111-111111111111'), 'merchant', 'AOP-20: the plan is active');
select is((select count(*)::int from public.notifications n join private.notification_outbox o on o.notification_id=n.id
            where n.user_id='a5751111-1111-1111-1111-111111111111' and n.entity_type='subscription_payment_request'), 2, 'AOP-21: both results go to the phone');
select is((select string_agg(action, ',' order by id) from private.admin_actions where target_type='payment' and target_id like 'c57%'),
  'payment.approve,payment.reject', 'AOP-22: one record per decision');

-- Wallets
set local role authenticated;
select pg_temp.act_as(1, 'aal2', 600);
select throws_ok($$select public.admin_set_wallet('jaib','Name','777',null,true,'first setup')$$, '42501', 'code_required', 'AOP-23: an old code is not enough to change a wallet');
select pg_temp.act_as(1);
select throws_ok($$select public.admin_set_wallet('jaib','Name',' ',null,true,'first setup')$$, '22023', 'wallet_incomplete', 'AOP-24: an active wallet needs a number');
select throws_ok($$select public.admin_set_wallet('nope','Name','1',null,true,'first setup')$$, 'P0002', 'wallet_not_found', 'AOP-25: unknown wallet');
select lives_ok($$select public.admin_set_wallet('jaib','Name','777',null,true,'first setup')$$, 'AOP-26: the owner sets a wallet');
select is((select x->>'account_number' from jsonb_array_elements(public.admin_wallets()) x where x->>'code'='jaib'), '777', 'AOP-27: it is saved');
select is((select (x#>>'{old_data,account_number}') || '>' || (x#>>'{new_data,account_number}') from jsonb_array_elements(public.admin_action_log(null,1)) x),
  '1>777', 'AOP-28: the old and new numbers are recorded');

-- Codes
select pg_temp.act_as(2);
create temp table _made on commit drop as select public.admin_create_codes('merchant',30,5,'Agent57','first') r;
select is((select jsonb_array_length(r->'codes') from _made), 5, 'AOP-29: the codes are returned');
select throws_ok($$select public.admin_create_codes('merchant',30,496,'Agent57')$$, '54000', 'daily_limit', 'AOP-30: finance has a daily limit');
select throws_ok($$select public.admin_create_codes('founder',30,1,'Agent57')$$, '22023', 'invalid_plan', 'AOP-31: no codes for the founder plan');
select throws_ok($$select public.admin_create_codes('merchant',30,501,'Agent57')$$, '22023', 'invalid_count', 'AOP-32: at most 500');
select throws_ok($$select public.admin_create_codes('merchant',30,1,'Agent57',null,now()-interval '1 day')$$, '22023', 'date_passed', 'AOP-33: the last day is ahead');
select is((select x->>'available' from jsonb_array_elements(public.admin_code_batches()) x where x->>'agent'='Agent57'), '5', 'AOP-34: the batch is listed');
select pg_temp.act_as(5);
select is(public.redeem_activation_code((select r->'codes'->>0 from _made))->>'ok', 'true', 'AOP-35: a made code works in the app');
select pg_temp.act_as(2);
select is(public.admin_revoke_codes((select (r->>'batch_id')::uuid from _made),
  (select (x->>'id')::uuid from _made, jsonb_array_elements(public.admin_batch_codes((r->>'batch_id')::uuid)) x where x->>'status'='available' limit 1), 'lost code'), 1, 'AOP-36: one code is revoked');
select is(public.admin_revoke_codes((select (r->>'batch_id')::uuid from _made), null, 'agent left'), 3, 'AOP-37: then the rest, not the used one');
select throws_ok($$select public.admin_revoke_codes((select (r->>'batch_id')::uuid from _made), null, 'agent left')$$, '55000', 'nothing_to_revoke', 'AOP-38: nothing left');
reset role;
select is((select count(*)::int from private.admin_actions a, _made, jsonb_array_elements_text(r->'codes') c
            where strpos(coalesce(a.new_data::text,'') || coalesce(a.reason,''), c) > 0), 0, 'AOP-39: the record never holds a code');

-- Support
set local role authenticated;
select pg_temp.act_as(3);
select is((select x->>'name' from jsonb_array_elements(public.admin_support()) x where x->>'id' like 'd571%'), 'Payer Fiftyseven', 'AOP-40: the request is listed');
select lives_ok($$select public.admin_support_answer('d5711111-1111-1111-1111-111111111111','secret words',true)$$, 'AOP-41: support answers');
select is((select x->>'response' from jsonb_array_elements(public.admin_support(true)) x where x->>'id' like 'd571%'), 'secret words', 'AOP-42: the answer is kept');
select throws_ok($$select public.admin_support_answer('d5711111-1111-1111-1111-111111111111','again',true)$$, '55000', null, 'AOP-43: a closed request stays closed');
select throws_ok('select public.support_answer(null,null)', '42501', 'Not authorized', 'AOP-44: the app inbox still asks for its own list');
reset role;
select is((select count(*)::int from private.admin_actions where new_data::text || coalesce(reason,'') like '%secret words%'), 0, 'AOP-45: the record does not copy the words');

-- People
set local role authenticated;
select pg_temp.act_as(3);
select is((select count(*)::int from jsonb_array_elements(public.admin_search('zeta57'))), 1, 'AOP-46: found by store name');
select is((select x->>'phone' from jsonb_array_elements(public.admin_search('٠٧٠٠٠٠٠٥٧٥')) x), '96770****575', 'AOP-47: found by number, still partly hidden');
select is(jsonb_array_length(public.admin_search('575')), 0, 'AOP-48: a few digits find nobody');
select is(jsonb_array_length(public.admin_search('967700000571')), 0, 'AOP-49: staff are not in the search');
select is(public.admin_person('a5751111-1111-1111-1111-111111111111')->>'phone', '967700000575', 'AOP-50: the page shows the number');
select throws_ok($$select public.admin_person('a5711111-1111-1111-1111-111111111111')$$, '42501', 'staff_account', 'AOP-51: staff have no page');
select throws_ok($$select public.admin_sign_out_person('a5711111-1111-1111-1111-111111111111','because')$$, '42501', 'staff_account', 'AOP-52: support cannot sign out the owner');
select is(public.admin_sign_out_person('a5751111-1111-1111-1111-111111111111','lost phone'), 1, 'AOP-53: support signs a person out');
select pg_temp.act_as(2);
select throws_ok($$select public.admin_grant_subscription('a5751111-1111-1111-1111-111111111111','merchant',now()+interval '200 days','gift')$$, '42501', 'owner_only', 'AOP-54: finance cannot grant a long time');
select throws_ok($$select public.admin_grant_subscription('a5751111-1111-1111-1111-111111111111','merchant',now()+interval '1 day','gift')$$, '42501', 'owner_only', 'AOP-55: finance cannot shorten');
select lives_ok($$select public.admin_grant_subscription('a5751111-1111-1111-1111-111111111111','pro',now()+interval '80 days','outage')$$, 'AOP-56: finance adds time');
select pg_temp.act_as(1);
select throws_ok($$select public.admin_grant_subscription('a5751111-1111-1111-1111-111111111111','founder',now()+interval '80 days','gift')$$, '22023', 'invalid_plan', 'AOP-57: only plans on sale');
select lives_ok($$select public.admin_grant_subscription('a5751111-1111-1111-1111-111111111111','merchant',now()+interval '20 days','correction')$$, 'AOP-58: the owner may correct');
select pg_temp.act_as(4);
select is((select x->>'target_name' from jsonb_array_elements(public.admin_action_log(null,1)) x), 'Payer Fiftyseven', 'AOP-59: the record says who it was about');
reset role;
select is((select count(*)::int from private.admin_actions where action='person.view' and target_id like 'a575%'), 1, 'AOP-60: opening a page is recorded');

select * from finish();
rollback;
