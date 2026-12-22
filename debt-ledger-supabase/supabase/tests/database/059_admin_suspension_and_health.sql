-- 059_admin_suspension_and_health.sql
-- A suspended store cannot add debt but can correct it, its customers see
-- everything, and the health screen tells the truth.
begin;
select plan(56);
update private.platform_staff set is_active = false;

insert into auth.users (instance_id,id,aud,role,phone,encrypted_password,phone_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
select '00000000-0000-0000-0000-000000000000', ('a59' || n || '1111-1111-1111-1111-111111111111')::uuid,
       'authenticated','authenticated','96770000059' || n,'not-used',now(),'{}','{}',now(),now()
  from generate_series(1, 7) n;
insert into auth.sessions(id, user_id, created_at, updated_at, aal)
select ('b59' || n || '1111-1111-1111-1111-111111111111')::uuid, ('a59' || n || '1111-1111-1111-1111-111111111111')::uuid, now(), now(), 'aal2'
  from generate_series(1, 7) n;
create function pg_temp.act_as(n int, p_aal text default 'aal2', p_code_age int default 0) returns void language sql as $$
  select set_config('request.jwt.claim.sub', 'a59' || n || '1111-1111-1111-1111-111111111111', true),
         set_config('request.jwt.claims', json_build_object(
           'sub', 'a59' || n || '1111-1111-1111-1111-111111111111', 'role', 'authenticated', 'aal', p_aal,
           'amr', json_build_array(json_build_object('method','totp','timestamp', floor(extract(epoch from now()))::bigint - p_code_age)),
           'session_id', 'b59' || n || '1111-1111-1111-1111-111111111111')::text, true);
$$;
-- 1 owner, 2 finance, 3 support, 4 auditor; 5 is a store owner; 6 a customer; 7 a stranger.
select public.service_set_platform_staff('967700000591','Owner','owner');
select public.service_set_platform_staff('967700000592','Finance','finance');
select public.service_set_platform_staff('967700000593','Support','support');
select public.service_set_platform_staff('967700000594','Auditor','auditor');

select pg_temp.act_as(5);
do $$
declare b uuid; c uuid; bc uuid; e uuid; n int;
begin
  insert into public.businesses(owner_user_id,name,business_type,currency_code)
    values('a5951111-1111-1111-1111-111111111111','Suspended59','grocery','YER') returning id into b;
  insert into public.business_members(business_id,user_id,role) values (b,'a5951111-1111-1111-1111-111111111111','owner');
  perform set_config('t.biz', b::text, true);
  -- 1 is the registered customer; 2 to 5 exist in the store's book only.
  for n in 1..5 loop
    if n = 1 then select id into c from public.customers where user_id='a5961111-1111-1111-1111-111111111111';
    else insert into public.customers default values returning id into c; end if;
    insert into public.business_customers(business_id,customer_id,local_display_name,link_status,created_by_user_id)
      values(b,c,'Customer '||n,(case when n=1 then 'linked' else 'unlinked' end)::public.customer_link_status,'a5951111-1111-1111-1111-111111111111') returning id into bc;
    -- Written before today's transaction, like any real old debt.
    insert into public.ledger_entries(business_id,business_customer_id,customer_id,entry_type,direction,amount,currency_code,description,client_request_id,created_by_user_id,created_at,occurred_at)
      values(b,bc,c,'debt','debit',100,'YER','Old debt',('e59'||n||'1111-1111-1111-1111-111111111111')::uuid,'a5951111-1111-1111-1111-111111111111',now()-interval '2 days',now()-interval '2 days') returning id into e;
    perform set_config('t.bc'||n, bc::text, true);
    perform set_config('t.e'||n, e::text, true);
  end loop;
end $$;

create temp table _fn(call text, roles int[]) on commit drop;
grant select on _fn to public;
insert into _fn values
  ('admin_suspend_store(null,null,null)', '{1}'),
  ('admin_lift_store_suspension(null,null)', '{1}'),
  ('admin_suspend_person(null,null)', '{1}'),
  ('admin_lift_person_suspension(null,null)', '{1}'),
  ('admin_suspended()', '{1,2,3}'),
  ('admin_health()', '{1,4}'),
  ('admin_retry_notifications()', '{1}');
create function pg_temp.refusal(p_call text) returns text language plpgsql as $$
begin
  execute 'select public.' || p_call;
  return 'allowed';
exception when others then
  return case when sqlstate = '42501' then sqlerrm else 'allowed' end;
end $$;
create function pg_temp.debt(n int, p_amount numeric, p_type text, p_request text) returns uuid language sql as $$
  select public.create_ledger_entry(p_business_customer_id := current_setting('t.bc'||n)::uuid, p_entry_type := p_type::public.ledger_entry_type,
    p_amount := p_amount, p_description := 'Entry', p_client_request_id := p_request::uuid, p_currency_code := 'YER')
$$;
create function pg_temp.amend(n int, p_amount numeric) returns jsonb language sql as $$
  select public.amend_ledger_entry(current_setting('t.e'||n)::uuid, p_amount, 'Edited', gen_random_uuid(), gen_random_uuid(), 'wrong amount',
    ('e59'||n||'1111-1111-1111-1111-111111111111')::uuid)
$$;

select is((select count(*)::int from pg_proc p join pg_namespace n on n.oid=p.pronamespace
            where n.nspname='private' and p.proname in ('is_store_suspended','guard_suspended_store_entry','guard_suspended_owner_store',
              'notify_platform_staff','scheduled_jobs','check_admin_alerts','alert_wallet_change')
              and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute'))),
  0, 'SUS-01: the helpers are not callable from outside');
select ok(not has_function_privilege('anon','public.store_suspension(uuid)','execute'), 'SUS-02: a visitor cannot ask about a store');

set local role authenticated;
select pg_temp.act_as(7);
select is((select count(*)::int from _fn where pg_temp.refusal(call) <> 'Not authorized'), 0, 'SUS-03: an ordinary user is refused everywhere');
select pg_temp.act_as(1, 'aal1');
select is((select count(*)::int from _fn where pg_temp.refusal(call) <> 'mfa_required'), 0, 'SUS-04: no second factor, no access');
select pg_temp.act_as(1);
select is((select string_agg(call, ',') from _fn where (pg_temp.refusal(call) = 'role_denied') = (1 = any(roles))), null, 'SUS-05: what the owner may use');
select pg_temp.act_as(2);
select is((select string_agg(call, ',') from _fn where (pg_temp.refusal(call) = 'role_denied') = (2 = any(roles))), null, 'SUS-06: what finance may use');
select pg_temp.act_as(3);
select is((select string_agg(call, ',') from _fn where (pg_temp.refusal(call) = 'role_denied') = (3 = any(roles))), null, 'SUS-07: what support may use');
select pg_temp.act_as(4);
select is((select string_agg(call, ',') from _fn where (pg_temp.refusal(call) = 'role_denied') = (4 = any(roles))), null, 'SUS-08: what the auditor may use');

-- Suspending
select pg_temp.act_as(1, 'aal2', 600);
select throws_ok($$select public.admin_suspend_store(current_setting('t.biz')::uuid,'reported fraud','Under review')$$, '42501', 'code_required', 'SUS-09: needs a fresh code');
select pg_temp.act_as(1);
select throws_ok($$select public.admin_suspend_store(current_setting('t.biz')::uuid,' ','Under review')$$, '22023', 'reason_required', 'SUS-10: needs a reason');
select throws_ok($$select public.admin_suspend_store(current_setting('t.biz')::uuid,'reported fraud','')$$, '22023', 'message_required', 'SUS-11: needs words for the store');
select throws_ok($$select public.admin_suspend_store(gen_random_uuid(),'reported fraud','Under review')$$, 'P0002', 'store_not_found', 'SUS-12: an unknown store');
select lives_ok($$select public.admin_suspend_store(current_setting('t.biz')::uuid,'reported fraud','Under review')$$, 'SUS-13: the owner suspends');
select throws_ok($$select public.admin_suspend_store(current_setting('t.biz')::uuid,'reported fraud','Under review')$$, '55000', 'already_suspended', 'SUS-14: once');
select is((select x->>'store' from jsonb_array_elements(public.admin_suspended()) x where x->>'person_id'='a5951111-1111-1111-1111-111111111111'), 'Suspended59', 'SUS-15: it is listed');
select is(public.admin_person('a5951111-1111-1111-1111-111111111111')#>>'{stores,0,suspension,reason}', 'reported fraud', 'SUS-16: the person page shows why');

-- The store
select pg_temp.act_as(5);
select is(public.store_suspension(current_setting('t.biz')::uuid)->>'message', 'Under review', 'SUS-17: the store reads its message');
select ok(not (public.store_suspension(current_setting('t.biz')::uuid) ? 'reason'), 'SUS-18: but not the internal reason');
select is((select status::text from public.businesses where id=current_setting('t.biz')::uuid), 'active', 'SUS-19: the store stays visible');
select throws_ok($$select pg_temp.debt(2,50,'debt','f5911111-1111-1111-1111-111111111111')$$, '55000', 'store_suspended', 'SUS-20: no new debt');
select throws_ok($$select pg_temp.debt(2,50,'opening_balance','f5921111-1111-1111-1111-111111111111')$$, '55000', 'store_suspended', 'SUS-21: no opening balance');
select lives_ok($$select pg_temp.debt(2,30,'payment','f5931111-1111-1111-1111-111111111111')$$, 'SUS-22: a payment is recorded');
select lives_ok($$select public.apply_customer_discount(current_setting('t.bc2')::uuid, 5, 'Discount', now(), gen_random_uuid(), 'YER')$$, 'SUS-23: a discount is recorded');
select throws_ok($$select pg_temp.amend(3,1000)$$, '55000', 'store_suspended', 'SUS-24: an edit cannot raise a debt');
select lives_ok($$select pg_temp.amend(3,60)$$, 'SUS-25: an edit can lower it');
select lives_ok($$select public.reverse_ledger_entry(current_setting('t.e4')::uuid,'mistake',gen_random_uuid())$$, 'SUS-26: an entry can be reversed');
select is((select current_balance from public.customer_currency_balances where business_customer_id=current_setting('t.bc3')::uuid and currency_code='YER'), 60::numeric, 'SUS-27: the balance follows the edit');
select throws_ok($$select private.command_create_business('Second','grocery','YER')$$, '55000', 'store_suspended', 'SUS-28: no second store through the command');
select throws_ok($$insert into public.businesses(owner_user_id,name,business_type,currency_code) values('a5951111-1111-1111-1111-111111111111','Second59','grocery','YER')$$, null, null, 'SUS-29: nor is the table');
reset role;
select throws_ok($$insert into public.businesses(owner_user_id,name,business_type,currency_code) values('a5951111-1111-1111-1111-111111111111','Second59','grocery','YER')$$, '55000', 'store_suspended', 'SUS-30: no second store meanwhile');

-- Its customer
set local role authenticated;
select pg_temp.act_as(6);
select is(public.store_suspension(current_setting('t.biz')::uuid), null, 'SUS-31: the customer is not told');
select is((select count(*)::int from public.businesses where id=current_setting('t.biz')::uuid), 1, 'SUS-32: the customer still sees the store');
select ok((public.begin_customer_read_snapshot('ledger', current_setting('t.bc1')::uuid, 'YER')->>'item_count')::int >= 3, 'SUS-33: and the balance and the entries');
select lives_ok($$select set_config('t.d', public.open_dispute(current_setting('t.e1')::uuid,'wrong_amount','It was 70',gen_random_uuid())::text, true)$$, 'SUS-34: and can dispute');
select pg_temp.act_as(5);
select lives_ok($$select public.resolve_dispute(current_setting('t.d')::uuid,'partially_accepted','Right, 70',70,gen_random_uuid())$$, 'SUS-35: the store can accept part of it');
select is((select current_balance from public.customer_currency_balances where business_customer_id=current_setting('t.bc1')::uuid and currency_code='YER'), 70::numeric, 'SUS-36: the balance is corrected');

-- Lifting: the refused entry goes through with its original request id.
select pg_temp.act_as(1);
select lives_ok($$select public.admin_lift_store_suspension(current_setting('t.biz')::uuid,'reviewed, fine')$$, 'SUS-37: the owner lifts it');
select throws_ok($$select public.admin_lift_store_suspension(current_setting('t.biz')::uuid,'again')$$, '55000', 'not_suspended', 'SUS-38: once');
select pg_temp.act_as(5);
select lives_ok($$select pg_temp.debt(2,50,'debt','f5911111-1111-1111-1111-111111111111')$$, 'SUS-39: the refused entry is accepted when sent again');
reset role;
select is((select string_agg(action, ',' order by id) from private.admin_actions where target_type='store' and target_id=current_setting('t.biz')), 'store.suspend,store.resume', 'SUS-40: one record each');
select is((select count(*)::int from public.notifications n join private.notification_outbox o on o.notification_id=n.id
            where n.user_id='a5951111-1111-1111-1111-111111111111' and n.entity_type='store_suspension'), 2, 'SUS-41: the store owner is told both times');

-- Accounts
set local role authenticated;
select pg_temp.act_as(1);
select throws_ok($$select public.admin_suspend_person('a5921111-1111-1111-1111-111111111111','some reason')$$, '42501', 'staff_account', 'SUS-42: not a member of staff');
select lives_ok($$select public.admin_suspend_person('a5971111-1111-1111-1111-111111111111','abusive messages')$$, 'SUS-43: the owner suspends an account');
select is(public.admin_person('a5971111-1111-1111-1111-111111111111')#>>'{suspension,reason}', 'abusive messages', 'SUS-44: the page shows it');
reset role;
select is((select count(*)::int from auth.sessions where user_id='a5971111-1111-1111-1111-111111111111'), 0, 'SUS-45: signed out everywhere');
select ok((select banned_until > now() + interval '1 year' from auth.users where id='a5971111-1111-1111-1111-111111111111'), 'SUS-46: and cannot sign in');
set local role authenticated;
select lives_ok($$select public.admin_lift_person_suspension('a5971111-1111-1111-1111-111111111111','appealed')$$, 'SUS-47: it can be lifted');

-- Health
select pg_temp.act_as(4);
select ok(public.admin_health() ?& array['checked_at','alerts','integrity','notifications','failed','jobs','database_bytes','storage_bytes','files'], 'SUS-48: the auditor reads the health screen');
select ok(exists(select 1 from jsonb_array_elements(public.admin_health()->'jobs') j where j->>'name'='admin-alerts-quarter-hour'), 'SUS-49: the alert job is scheduled');
reset role;
update private.dead_letter_jobs set resolved_at=now() where resolved_at is null;
update private.notification_outbox set processed_at=now() where processed_at is null;
delete from private.admin_alerts;
insert into private.dead_letter_jobs(job_type,source_id,error) values('balance_drift','test-059','drift');
select private.check_admin_alerts();
select is((select count(*)::int from public.notifications where user_id='a5911111-1111-1111-1111-111111111111' and entity_type='admin_alert' and title like 'خلل%'), 1, 'SUS-50: a balance problem reaches the owner');
select private.check_admin_alerts();
select is((select count(*)::int from public.notifications where user_id='a5911111-1111-1111-1111-111111111111' and entity_type='admin_alert' and title like 'خلل%'), 1, 'SUS-51: once, not every quarter of an hour');
update private.dead_letter_jobs set resolved_at=now() where source_id='test-059';
select private.check_admin_alerts();
select ok(not (select is_open from private.admin_alerts where kind='integrity'), 'SUS-52: it closes by itself');

-- Failed notifications
do $$
declare v_id uuid;
begin
  v_id := private.enqueue_notification('a5961111-1111-1111-1111-111111111111','system','T59','B');
  update private.notification_outbox set attempt_count=8 where notification_id=v_id;
  perform private.service_fail_notification((select id from private.notification_outbox where notification_id=v_id),'no route');
  perform set_config('t.n', v_id::text, true);
end $$;
insert into private.dead_letter_jobs(job_type,source_id,error,created_at) values('notification','-59','old',now()-interval '5 days');
set local role authenticated;
select pg_temp.act_as(1);
select is(public.admin_health()#>>'{failed,count}', '2', 'SUS-53: failures are counted');
select is(public.admin_retry_notifications(), '{"retried":1,"closed":1}'::jsonb, 'SUS-54: the recent one is sent again, the old one closed');
reset role;
select ok((select processed_at is null and attempt_count=0 from private.notification_outbox where notification_id=current_setting('t.n')::uuid), 'SUS-55: it waits in the queue');
update public.subscription_payment_methods set account_number='059' where code='jaib';
select is((select count(*)::int from public.notifications where user_id='a5911111-1111-1111-1111-111111111111' and entity_type='admin_alert' and title like '%محفظة%'), 1, 'SUS-56: a changed wallet alerts the owner, however it was changed');

select * from finish();
rollback;
