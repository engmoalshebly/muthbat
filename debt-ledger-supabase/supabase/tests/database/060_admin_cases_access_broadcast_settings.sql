-- 060_admin_cases_access_broadcast_settings.sql
-- Escalations and reports, temporary access, broadcast and settings: who may
-- do each, that every reading is recorded, and that no balance ever moves.
begin;
select plan(64);
update private.platform_staff set is_active = false;

insert into auth.users (instance_id,id,aud,role,phone,encrypted_password,phone_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
select '00000000-0000-0000-0000-000000000000', ('a60' || n || '1111-1111-1111-1111-111111111111')::uuid,
       'authenticated','authenticated','96770000060' || n,'not-used',now(),'{}','{}',now(),now()
  from generate_series(1, 7) n;
insert into auth.sessions(id, user_id, created_at, updated_at, aal)
select ('b60' || n || '1111-1111-1111-1111-111111111111')::uuid, ('a60' || n || '1111-1111-1111-1111-111111111111')::uuid, now(), now(), 'aal2'
  from generate_series(1, 7) n;
create function pg_temp.act_as(n int, p_aal text default 'aal2', p_code_age int default 0) returns void language sql as $$
  select set_config('request.jwt.claim.sub', 'a60' || n || '1111-1111-1111-1111-111111111111', true),
         set_config('request.jwt.claims', json_build_object(
           'sub', 'a60' || n || '1111-1111-1111-1111-111111111111', 'role', 'authenticated', 'aal', p_aal,
           'amr', json_build_array(json_build_object('method','totp','timestamp', floor(extract(epoch from now()))::bigint - p_code_age)),
           'session_id', 'b60' || n || '1111-1111-1111-1111-111111111111')::text, true);
$$;
-- 1 owner, 2 finance, 3 support, 4 auditor; 5 is a store owner; 6 a customer; 7 a stranger.
select public.service_set_platform_staff('967700000601','Owner','owner');
select public.service_set_platform_staff('967700000602','Finance','finance');
select public.service_set_platform_staff('967700000603','Support','support');
select public.service_set_platform_staff('967700000604','Auditor','auditor');


select pg_temp.act_as(5);
do $$
declare b uuid; c uuid; bc uuid; e uuid; n int;
begin
  insert into public.businesses(owner_user_id,name,business_type,currency_code)
    values('a6051111-1111-1111-1111-111111111111','Cases60','grocery','YER') returning id into b;
  insert into public.business_members(business_id,user_id,role) values (b,'a6051111-1111-1111-1111-111111111111','owner');
  perform set_config('t.biz', b::text, true);
  for n in 1..2 loop
    if n = 1 then select id into c from public.customers where user_id='a6061111-1111-1111-1111-111111111111';
    else insert into public.customers default values returning id into c; end if;
    insert into public.business_customers(business_id,customer_id,local_display_name,link_status,created_by_user_id)
      values(b,c,'Customer '||n,(case when n=1 then 'linked' else 'unlinked' end)::public.customer_link_status,'a6051111-1111-1111-1111-111111111111') returning id into bc;
    perform set_config('t.bc'||n, bc::text, true);
  end loop;
  for n in 1..2 loop
    insert into public.ledger_entries(business_id,business_customer_id,customer_id,entry_type,direction,amount,currency_code,description,client_request_id,created_by_user_id)
      select b,x.id,x.customer_id,'debt','debit',100*n,'YER','Rice '||n,gen_random_uuid(),'a6051111-1111-1111-1111-111111111111'
        from public.business_customers x where x.id=current_setting('t.bc1')::uuid returning id into e;
    perform set_config('t.e'||n, e::text, true);
  end loop;
end $$;
select pg_temp.act_as(6);
select set_config('t.d1', public.open_dispute(current_setting('t.e1')::uuid,'wrong_amount','It was 70',gen_random_uuid())::text, true);
select set_config('t.d2', public.open_dispute(current_setting('t.e2')::uuid,'duplicate','Twice',gen_random_uuid())::text, true);
select pg_temp.act_as(5);
select public.resolve_dispute(current_setting('t.d1')::uuid,'rejected','No, it is 100',null,gen_random_uuid());

create temp table _fn(call text, roles int[]) on commit drop;
grant select on _fn to public;
insert into _fn values
  ('admin_cases()', '{1,3}'),
  ('admin_close_case(null,null)', '{1,3}'),
  ('admin_open_access(null,null)', '{1,3}'),
  ('admin_end_access(null)', '{1,3}'),
  ('admin_my_access()', '{1,3}'),
  ('admin_store_customers(null)', '{1,3}'),
  ('admin_customer_entries(null)', '{1,3}'),
  ('admin_dispute(null)', '{1,3}'),
  ('admin_broadcasts()', '{1}'),
  ('admin_send_broadcast(null,null,null)', '{1}'),
  ('admin_settings()', '{1}'),
  ('admin_update_signup(null,null,null,null)', '{1}'),
  ('admin_update_plan(null,null,null,null)', '{1}'),
  ('admin_end_founders(null,null)', '{1}');
create function pg_temp.refusal(p_call text) returns text language plpgsql as $$
begin
  execute 'select public.' || p_call;
  return 'allowed';
exception when others then
  return case when sqlstate = '42501' then sqlerrm else 'allowed' end;
end $$;

select is((select count(*)::int from pg_proc p join pg_namespace n on n.oid=p.pronamespace
            where n.nspname='private' and p.proname in ('dispute_side','dispute_escalation_from','notify_dispute_sides','scrub_closed_account_cases','require_access','broadcast_audience')
              and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute'))),
  0, 'CAS-01: the helpers are not callable from outside');
select is((select count(*)::int from pg_proc p join pg_namespace n on n.oid=p.pronamespace
            where n.nspname='public' and p.proname in ('escalate_dispute','dispute_escalation','report_abuse','my_reports') and has_function_privilege('anon', p.oid, 'execute')),
  0, 'CAS-02: a visitor can neither escalate nor report');
select is((select count(*)::int from _fn f where not exists (select 1 from pg_proc p where p.pronamespace='public'::regnamespace and p.proname=split_part(f.call,'(',1))), 0, 'CAS-03: every listed function exists');
set local role authenticated;
select pg_temp.act_as(7);
select is((select count(*)::int from _fn where pg_temp.refusal(call) <> 'Not authorized'), 0, 'CAS-04: an ordinary user is refused everywhere');
select pg_temp.act_as(1, 'aal1');
select is((select count(*)::int from _fn where pg_temp.refusal(call) <> 'mfa_required'), 0, 'CAS-05: no second factor, no access');
select pg_temp.act_as(1);
select is((select string_agg(call, ',') from _fn where (pg_temp.refusal(call) = 'role_denied') = (1 = any(roles))), null, 'CAS-06: what the owner may use');
select pg_temp.act_as(2);
select is((select string_agg(call, ',') from _fn where (pg_temp.refusal(call) = 'role_denied') = (2 = any(roles))), null, 'CAS-07: what finance may use');
select pg_temp.act_as(3);
select is((select string_agg(call, ',') from _fn where (pg_temp.refusal(call) = 'role_denied') = (3 = any(roles))), null, 'CAS-08: what support may use');
select pg_temp.act_as(4);
select is((select string_agg(call, ',') from _fn where (pg_temp.refusal(call) = 'role_denied') = (4 = any(roles))), null, 'CAS-09: what the auditor may use');

-- Escalation
select pg_temp.act_as(7);
select throws_ok($$select public.escalate_dispute(current_setting('t.d1')::uuid,'please look')$$, '42501', 'Not authorized', 'CAS-10: a stranger cannot escalate');
select throws_ok($$select public.dispute_escalation(current_setting('t.d1')::uuid)$$, '42501', 'Not authorized', 'CAS-11: nor read it');
select pg_temp.act_as(6);
select is(public.dispute_escalation(current_setting('t.d1')::uuid)->>'status', 'none', 'CAS-12: nothing yet');
select throws_ok($$select public.escalate_dispute(current_setting('t.d2')::uuid,'please look')$$, '55000', 'too_early', 'CAS-13: an undecided dispute waits three days');
select throws_ok($$select public.escalate_dispute(current_setting('t.d1')::uuid,'  ')$$, '22023', 'message_required', 'CAS-14: needs words');
select lives_ok($$select set_config('t.case', public.escalate_dispute(current_setting('t.d1')::uuid,'I have the receipt')::text, true)$$, 'CAS-15: the customer escalates a refusal');
select throws_ok($$select public.escalate_dispute(current_setting('t.d1')::uuid,'again please')$$, '55000', 'already_escalated', 'CAS-16: once per dispute');
select pg_temp.act_as(5);
select is(public.dispute_escalation(current_setting('t.d1')::uuid)->>'status', 'open', 'CAS-17: the store sees it is under review');
select ok(public.dispute_escalation(current_setting('t.d1')::uuid)::text not like '%receipt%', 'CAS-18: but not the other side''s message');

-- Reports
select throws_ok($$select public.report_abuse(current_setting('t.bc2')::uuid,'merchant','harassment','threatens me')$$, '22023', 'not_registered', 'CAS-19: a customer without an account cannot be reported');
select lives_ok($$select public.report_abuse(current_setting('t.bc1')::uuid,'merchant','harassment','threatens me')$$, 'CAS-20: the store reports its customer');
select throws_ok($$select public.report_abuse(current_setting('t.bc1')::uuid,'customer','harassment','threatens me')$$, '42501', 'Not authorized', 'CAS-21: not from the other side');
select pg_temp.act_as(6);
select throws_ok($$select public.report_abuse(current_setting('t.bc1')::uuid,'customer','nonsense','a fake debt')$$, '22023', 'reason_required', 'CAS-22: a known reason');
select lives_ok($$select public.report_abuse(current_setting('t.bc1')::uuid,'customer','fake_debt','a fake debt')$$, 'CAS-23: the customer reports the store');
select throws_ok($$select public.report_abuse(current_setting('t.bc1')::uuid,'customer','fake_debt','a fake debt')$$, '55000', 'already_reported', 'CAS-24: one open report at a time');
select is(jsonb_array_length(public.my_reports()), 1, 'CAS-25: each reads only their own');
select is(jsonb_array_length(public.export_my_data()->'reports'), 1, 'CAS-26: and it is in the copy of their data');

-- The platform's side
select pg_temp.act_as(3);
select is((select count(*)::int from jsonb_array_elements(public.admin_cases()) x where x->>'store_id'=current_setting('t.biz')), 3, 'CAS-27: support sees all three');
select ok((public.admin_summary()->>'open_cases')::int >= 3, 'CAS-28: the home counts them');
select throws_ok($$select public.admin_dispute(current_setting('t.d1')::uuid)$$, '42501', 'access_required', 'CAS-29: the dispute itself is closed to support');
select throws_ok($$select public.admin_store_customers(current_setting('t.biz')::uuid)$$, '42501', 'access_required', 'CAS-30: so is the ledger');
select throws_ok($$select public.admin_customer_entries(current_setting('t.bc1')::uuid)$$, '42501', 'access_required', 'CAS-31: and the entries');
select throws_ok($$select public.admin_open_access(current_setting('t.biz')::uuid,' ')$$, '22023', 'reason_required', 'CAS-32: access needs a reason');
select pg_temp.act_as(3, 'aal2', 600);
select throws_ok($$select public.admin_open_access(current_setting('t.biz')::uuid,'escalation')$$, '42501', 'code_required', 'CAS-33: and a fresh code');
select pg_temp.act_as(3);
select ok(public.admin_open_access(current_setting('t.biz')::uuid,'escalation',current_setting('t.case')::uuid) = now() + interval '30 minutes', 'CAS-34: half an hour');
select is(public.admin_dispute(current_setting('t.d1')::uuid)#>>'{entry,amount}', '100.0000', 'CAS-35: the dispute can be read');
select is(jsonb_array_length(public.admin_store_customers(current_setting('t.biz')::uuid,'customer 1')), 1, 'CAS-36: the customers can be searched');
select is(jsonb_array_length(public.admin_customer_entries(current_setting('t.bc1')::uuid)), 2, 'CAS-37: the entries can be read');
select is(jsonb_array_length(public.admin_my_access()), 1, 'CAS-38: the open access is shown');
select pg_temp.act_as(1);
select throws_ok($$select public.admin_store_customers(current_setting('t.biz')::uuid)$$, '42501', 'access_required', 'CAS-39: it belongs to one person, not to the team');
select pg_temp.act_as(3);
select lives_ok($$select public.admin_end_access(current_setting('t.biz')::uuid)$$, 'CAS-40: it can be ended early');
select throws_ok($$select public.admin_customer_entries(current_setting('t.bc1')::uuid)$$, '42501', 'access_required', 'CAS-41: and then nothing is readable');
select lives_ok($$select public.admin_close_case(current_setting('t.case')::uuid,'The receipt matches 100')$$, 'CAS-42: support writes the outcome');
select throws_ok($$select public.admin_close_case(current_setting('t.case')::uuid,'Another outcome')$$, '55000', 'already_reviewed', 'CAS-43: once');
select pg_temp.act_as(5);
select is(public.dispute_escalation(current_setting('t.d1')::uuid)->>'outcome', 'The receipt matches 100', 'CAS-44: both sides read the outcome');
reset role;
select is((select string_agg(action, ',' order by id) from private.admin_actions where target_type='store' and target_id=current_setting('t.biz')),
  'access.open,access.read,access.read,access.read,access.end', 'CAS-45: opening, each reading and the end are recorded');
select is((select count(*)::int from public.notifications where entity_type='store_access' and user_id='a6051111-1111-1111-1111-111111111111'), 1, 'CAS-46: the store owner is told');
select is((select count(*)::int from public.notifications where entity_type='dispute' and title='نتيجة مراجعة الاعتراض' and entity_id=current_setting('t.d1')::uuid), 2, 'CAS-47: both sides are told the result');
select is((select current_balance from public.customer_currency_balances where business_customer_id=current_setting('t.bc1')::uuid and currency_code='YER'), 300::numeric, 'CAS-48: no balance moved');
select is((select status::text from public.dispute_state where dispute_id=current_setting('t.d1')::uuid), 'rejected', 'CAS-49: nor the store''s decision');

-- Broadcast
delete from private.broadcasts;
set local role authenticated;
select pg_temp.act_as(1, 'aal2', 600);
select throws_ok($$select public.admin_send_broadcast('all','Maintenance','Tonight at ten')$$, '42501', 'code_required', 'CAS-50: needs a fresh code');
select pg_temp.act_as(1);
select throws_ok($$select public.admin_send_broadcast('everyone','Maintenance','Tonight at ten')$$, '22023', 'audience_required', 'CAS-51: a known audience');
select is(public.admin_send_broadcast('merchants','Maintenance','Tonight at ten'), (public.admin_broadcasts()#>>'{counts,merchants}')::int, 'CAS-52: it reaches as many as the screen said');
select throws_ok($$select public.admin_send_broadcast('all','Maintenance','Tonight at ten')$$, '54000', 'daily_limit', 'CAS-53: one a day');
reset role;
select is((select string_agg(distinct data->>'workspace', ',') from public.notifications where entity_type='broadcast'), 'merchant', 'CAS-54: merchants only, in their own workspace');
select is((select count(*)::int from public.notifications n join private.platform_staff s on s.user_id=n.user_id where n.entity_type='broadcast'), 0, 'CAS-55: not to staff');

-- Settings
set local role authenticated;
select throws_ok($$select public.admin_update_signup(false,'nothing',null,'a reason')$$, '22023', 'invalid_plan', 'CAS-56: a known plan');
select lives_ok($$select public.admin_update_signup(false,'free',null,'after launch')$$, 'CAS-57: the sign-up plan changes');
select throws_ok($$select public.admin_update_plan('merchant','{"customers":5}','{}','a reason')$$, '22023', 'invalid_number', 'CAS-58: limits keep their keys');
select throws_ok($$select public.admin_update_plan('merchant',(select x->'limits' from jsonb_array_elements(public.admin_settings()->'plans') x where x->>'code'='merchant'),'{"USD":{"month":-1,"quarter":3,"year":10}}','a reason')$$, '22023', 'invalid_number', 'CAS-59: no negative price');
select lives_ok($$select public.admin_update_plan('merchant',(select x->'limits' || '{"customers":400}' from jsonb_array_elements(public.admin_settings()->'plans') x where x->>'code'='merchant'),'{"USD":{"month":2,"quarter":5,"year":18}}','new prices')$$, 'CAS-60: a plan changes');
select throws_ok($$select public.admin_end_founders(now()+interval '5 days','too soon')$$, '22023', 'invalid_date', 'CAS-61: founders get at least a month');
reset role;
update public.subscription_payment_methods set is_active=false;
set local role authenticated;
select throws_ok($$select public.admin_update_signup(true,'free',null,'start limits')$$, '55000', 'wallet_required', 'CAS-62: no limits without a way to pay');
reset role;
update public.profiles set status='closed' where id='a6061111-1111-1111-1111-111111111111';
select is((select string_agg(distinct message, '|') from private.platform_cases where opened_by='a6061111-1111-1111-1111-111111111111'), '', 'CAS-63: a closed account keeps none of its words');
select is((select count(*)::int from private.platform_cases where opened_by='a6061111-1111-1111-1111-111111111111' and handled_at is null), 0, 'CAS-64: nor an open case');

select * from finish();
rollback;
