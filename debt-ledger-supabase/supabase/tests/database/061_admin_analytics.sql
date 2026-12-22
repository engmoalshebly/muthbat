-- 061_admin_analytics.sql
-- The home page's analytics: who may read them, that the parts add up, that a
-- day is Yemen's day, and that money is shown by role and by currency.
begin;
select plan(36);
update private.platform_staff set is_active = false;

insert into auth.users (instance_id,id,aud,role,phone,encrypted_password,phone_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
select '00000000-0000-0000-0000-000000000000', ('a61' || n || '1111-1111-1111-1111-111111111111')::uuid,
       'authenticated','authenticated','96770000061' || n,'not-used',now(),'{}','{}',now(),now()
  from generate_series(1, 5) n;
insert into auth.sessions(id, user_id, created_at, updated_at, aal)
select ('b61' || n || '1111-1111-1111-1111-111111111111')::uuid, ('a61' || n || '1111-1111-1111-1111-111111111111')::uuid, now(), now(), 'aal2'
  from generate_series(1, 5) n;
create function pg_temp.act_as(n int, p_aal text default 'aal2') returns void language sql as $$
  select set_config('request.jwt.claim.sub', 'a61' || n || '1111-1111-1111-1111-111111111111', true),
         set_config('request.jwt.claims', json_build_object(
           'sub', 'a61' || n || '1111-1111-1111-1111-111111111111', 'role', 'authenticated', 'aal', p_aal,
           'amr', json_build_array(json_build_object('method','totp','timestamp', floor(extract(epoch from now()))::bigint)),
           'session_id', 'b61' || n || '1111-1111-1111-1111-111111111111')::text, true);
$$;
-- 1 owner, 2 finance, 3 support, 4 auditor; 5 is a store owner.
select public.service_set_platform_staff('967700000611','Owner','owner');
select public.service_set_platform_staff('967700000612','Finance','finance');
select public.service_set_platform_staff('967700000613','Support','support');
select public.service_set_platform_staff('967700000614','Auditor','auditor');

-- Who may read
select ok(not has_function_privilege('anon','public.admin_analytics(integer)','execute'), 'ANA-1: not without signing in');
select pg_temp.act_as(5);
select throws_ok($$select public.admin_analytics(30)$$, '42501', 'Not authorized', 'ANA-2: not for a store owner');
select pg_temp.act_as(1, 'aal1');
select throws_ok($$select public.admin_analytics(30)$$, '42501', 'mfa_required', 'ANA-3: not before the second step');
select pg_temp.act_as(1);
select throws_ok($$select public.admin_analytics(31)$$, '22023', 'invalid_days', 'ANA-4: only the offered periods');
select throws_ok($$select public.admin_analytics(null)$$, '22023', 'invalid_days', 'ANA-5: and never without one');

-- Before anything is added: the database may already hold other people's work.
create temp table _a(name text primary key, a jsonb) on commit drop;
grant all on _a to public;
insert into _a select 'before', public.admin_analytics(7);
insert into _a select 'before30', public.admin_analytics(30);

select pg_temp.act_as(5);
do $$
declare b uuid; c uuid; bc uuid; e uuid;
        midnight timestamptz := ((now() at time zone 'Asia/Aden')::date - 2)::timestamp at time zone 'Asia/Aden';
begin
  insert into public.businesses(owner_user_id,name,business_type,currency_code,additional_currencies,city)
    values('a6151111-1111-1111-1111-111111111111','Numbers61','grocery','YER','{SAR}','City61') returning id into b;
  insert into public.business_members(business_id,user_id,role) values (b,'a6151111-1111-1111-1111-111111111111','owner');
  insert into public.customers default values returning id into c;
  insert into public.business_customers(business_id,customer_id,local_display_name,link_status,created_by_user_id)
    values(b,c,'Customer','unlinked','a6151111-1111-1111-1111-111111111111') returning id into bc;
  perform set_config('t.biz', b::text, true);
  -- Two debts either side of Yemen's midnight, a payment, another currency,
  -- an opening balance, a debt that is reversed, and one from the period before.
  insert into public.ledger_entries(business_id,business_customer_id,customer_id,entry_type,direction,amount,currency_code,description,client_request_id,created_by_user_id,created_at)
  values (b,bc,c,'debt','debit',100,'YER','late',gen_random_uuid(),'a6151111-1111-1111-1111-111111111111', midnight - interval '1 minute'),
         (b,bc,c,'debt','debit',200,'YER','early',gen_random_uuid(),'a6151111-1111-1111-1111-111111111111', midnight + interval '1 minute'),
         (b,bc,c,'payment','credit',50,'YER','paid',gen_random_uuid(),'a6151111-1111-1111-1111-111111111111', midnight + interval '10 hours'),
         (b,bc,c,'debt','debit',7,'SAR','riyal',gen_random_uuid(),'a6151111-1111-1111-1111-111111111111', midnight + interval '10 hours'),
         (b,bc,c,'opening_balance','debit',9000,'YER','old',gen_random_uuid(),'a6151111-1111-1111-1111-111111111111', midnight + interval '10 hours'),
         (b,bc,c,'debt','debit',30,'YER','last week',gen_random_uuid(),'a6151111-1111-1111-1111-111111111111', now() - interval '8 days');
  insert into public.ledger_entries(business_id,business_customer_id,customer_id,entry_type,direction,amount,currency_code,description,client_request_id,created_by_user_id,created_at)
  values (b,bc,c,'debt','debit',5000,'YER','mistake',gen_random_uuid(),'a6151111-1111-1111-1111-111111111111', midnight + interval '11 hours') returning id into e;
  insert into public.ledger_entries(business_id,business_customer_id,customer_id,entry_type,direction,amount,currency_code,description,client_request_id,created_by_user_id,reversal_of_entry_id)
  values (b,bc,c,'reversal','credit',5000,'YER','undo',gen_random_uuid(),'a6151111-1111-1111-1111-111111111111', e);
end $$;

select pg_temp.act_as(1);
insert into _a select 'after', public.admin_analytics(7);
insert into _a select 'after30', public.admin_analytics(30);
create function pg_temp.grew(p_path text[], p_period text default '') returns numeric language sql as $$
  select coalesce((select (a #>> p_path)::numeric from _a where name = 'after' || p_period), 0)
       - coalesce((select (a #>> p_path)::numeric from _a where name = 'before' || p_period), 0)
$$;
-- Day n of 7; the two days either side of midnight are 3 and 4.
select is(pg_temp.grew('{series,debt,now}'), 3::numeric, 'ANA-6: three debts count; the reversed one and the opening balance do not');
select is(pg_temp.grew('{series,payment,now}'), 1::numeric, 'ANA-7: one payment');
select is(pg_temp.grew('{series,debt,daily,3}'), 1::numeric, 'ANA-8: a minute before midnight in Yemen is the day before');
select is(pg_temp.grew('{series,debt,daily,4}'), 2::numeric, 'ANA-9: a minute after is the new day');
select is(pg_temp.grew('{series,debt,before}'), 1::numeric, 'ANA-10: eight days ago belongs to the week before');
select is(pg_temp.grew('{series,debt,now}','30'), 4::numeric, 'ANA-11: and to this month');
select is(pg_temp.grew('{series,stores,now}'), 1::numeric, 'ANA-12: a new store');
select is(pg_temp.grew('{series,customers,now}'), 1::numeric, 'ANA-13: a new customer');
select is(pg_temp.grew('{working_stores,now}'), 1::numeric, 'ANA-14: a store at work');
select is(pg_temp.grew('{working_stores,before}'), 1::numeric, 'ANA-15: which also worked the week before');
select is(pg_temp.grew('{journey,opened}'), 1::numeric, 'ANA-16: the journey: opened');
select is(pg_temp.grew('{journey,working}'), 1::numeric, 'ANA-17: the journey: at work');
select ok((select bool_and(jsonb_array_length(s.value->'daily') = 7
                       and (select sum(x::numeric) from jsonb_array_elements_text(s.value->'daily') x) = (s.value->>'now')::numeric)
             from _a, jsonb_each(a->'series') s where name = 'after'), 'ANA-18: seven days each, adding up to their total');
select ok((select bool_and(jsonb_array_length(s.value->'daily') = 30
                       and (select sum(x::numeric) from jsonb_array_elements_text(s.value->'daily') x) = (s.value->>'now')::numeric)
             from _a, jsonb_each(a->'series') s where name = 'after30'), 'ANA-19: and thirty');
select is((select sum((h->>2)::numeric) from _a, jsonb_array_elements(a->'hours') h where name = 'after'),
          (select (a#>>'{series,debt,now}')::numeric + (a#>>'{series,payment,now}')::numeric from _a where name = 'after'),
          'ANA-20: the hours add up to the entries');
select is(jsonb_array_length(public.admin_analytics(90)->'series'->'users'->'daily'), 90, 'ANA-21: ninety days');

-- Money
create function pg_temp.money(p_name text, p_currency text, p_field text) returns numeric language sql as $$
  select coalesce((select (m->>p_field)::numeric from _a, jsonb_array_elements(a->'ledger_money') m
                    where name = p_name and m->>'currency' = p_currency), 0)
$$;
select is(pg_temp.money('after','YER','debts') - pg_temp.money('before','YER','debts'), 300::numeric, 'ANA-22: debts in rials, without the reversed one');
select is(pg_temp.money('after','YER','payments') - pg_temp.money('before','YER','payments'), 50::numeric, 'ANA-23: payments in rials');
select is(pg_temp.money('after','SAR','debts') - pg_temp.money('before','SAR','debts'), 7::numeric, 'ANA-24: the other currency by itself');

-- People: staff are not customers of the app.
select is((select a#>>'{series,users,now}' from _a where name = 'after30')::numeric,
          (select count(*) from auth.users u where u.deleted_at is null
             and u.created_at >= ((now() at time zone 'Asia/Aden')::date - 29)::timestamp at time zone 'Asia/Aden'
             and not exists (select 1 from private.platform_staff s where s.user_id = u.id))::numeric,
          'ANA-25: new people without the staff');
select is((select sum(value::numeric) from _a, jsonb_each_text(a->'plans') where name = 'after'),
          (public.admin_summary()->>'users')::numeric, 'ANA-26: the plans add up to the people');
-- A paid plan held by staff, and one without an end held by a person.
insert into public.account_subscriptions(user_id,plan_code,source,current_period_end) values
  ('a6121111-1111-1111-1111-111111111111','pro','manual',now() + interval '30 days'), ('a6151111-1111-1111-1111-111111111111','pro','manual',null)
  on conflict (user_id) do update set plan_code = excluded.plan_code, current_period_end = excluded.current_period_end;
select is((public.admin_summary()->>'paid_subscriptions')::numeric - coalesce((select sum(value::numeric) from jsonb_each_text(public.admin_analytics(7)->'plans') where key not in ('free','founder')), 0),
          0::numeric, 'ANA-36: the home''s two counts of running subscriptions agree');
update public.account_subscriptions set plan_code = 'merchant', current_period_end = now() - interval '1 day'
 where user_id = 'a6151111-1111-1111-1111-111111111111';
select ok(coalesce((public.admin_analytics(7)#>>'{plans,merchant}')::numeric, 0) = coalesce((select (a#>>'{plans,merchant}')::numeric from _a where name = 'after'), 0),
          'ANA-27: a plan that ran out is not a paid one');
select ok((select a::text not like '%Numbers61%' and a::text not like '%' || current_setting('t.biz') || '%' from _a where name = 'after'),
          'ANA-28: no store is named');

-- By role
select pg_temp.act_as(2);
select ok(public.admin_analytics(7)->'ledger_money' = 'null'::jsonb, 'ANA-29: finance does not see the ledgers'' money');
select ok(jsonb_typeof(public.admin_analytics(7)->'income') = 'array', 'ANA-30: but sees the platform''s income');
select pg_temp.act_as(3);
select ok(public.admin_analytics(7)->'ledger_money' = 'null'::jsonb and public.admin_analytics(7)->'income' = 'null'::jsonb, 'ANA-31: support sees no money');
select pg_temp.act_as(4);
select ok(public.admin_analytics(7)->'ledger_money' = 'null'::jsonb and public.admin_analytics(7)->'income' = 'null'::jsonb, 'ANA-32: nor does the auditor');
select is(jsonb_array_length(public.admin_analytics(7)->'series'->'debt'->'daily'), 7, 'ANA-33: but the counts are there');

-- As the real signed-in role, not the database owner
set local role authenticated;
select lives_ok($$select public.admin_analytics(7)$$, 'ANA-34: works for the signed-in role itself');
select throws_ok($$select count(*) from private.platform_staff$$, '42501', null, 'ANA-35: which cannot read behind it');
reset role;

select * from finish();
rollback;
