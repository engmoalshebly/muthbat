-- 056_admin_foundation.sql
-- Every admin function refuses everyone but active staff with a second factor,
-- a live session and the right role, and every change leaves one record.
begin;
select plan(39);

-- The checks below count owners, so real staff step aside until the rollback.
update private.platform_staff set is_active = false;

insert into auth.users (
  instance_id,id,aud,role,phone,encrypted_password,phone_confirmed_at,
  raw_app_meta_data,raw_user_meta_data,created_at,updated_at
)
select '00000000-0000-0000-0000-000000000000', ('a56' || n || '1111-1111-1111-1111-111111111111')::uuid,
       'authenticated','authenticated','96770000056' || n,'not-used',now(),'{}','{}',now(),now()
  from generate_series(1, 6) n;
-- Session n belongs to user n; session 9 is an old one of user 1.
insert into auth.sessions(id, user_id, created_at, updated_at, aal)
select ('b56' || n || '1111-1111-1111-1111-111111111111')::uuid, ('a56' || n || '1111-1111-1111-1111-111111111111')::uuid, now(), now(), 'aal2'
  from generate_series(1, 6) n;
insert into auth.sessions(id, user_id, created_at, updated_at, aal)
values ('b5691111-1111-1111-1111-111111111111','a5611111-1111-1111-1111-111111111111', now() - interval '13 hours', now(), 'aal2');

create function pg_temp.act_as(n int, p_aal text default 'aal2', p_session int default null) returns void language sql as $$
  select set_config('request.jwt.claim.sub', 'a56' || n || '1111-1111-1111-1111-111111111111', true),
         set_config('request.jwt.claims', json_build_object(
           'sub', 'a56' || n || '1111-1111-1111-1111-111111111111', 'role', 'authenticated', 'aal', p_aal,
           'session_id', 'b56' || coalesce(p_session, n) || '1111-1111-1111-1111-111111111111')::text, true);
$$;

-- User 6 runs a store.
insert into public.businesses(owner_user_id,name,business_type,currency_code)
values ('a5661111-1111-1111-1111-111111111111','Admin test','grocery','YER');

-- Grants
select is((select count(*)::int from pg_proc p join pg_namespace n on n.oid=p.pronamespace
            where n.nspname='public' and p.proname like 'admin\_%' and has_function_privilege('anon', p.oid, 'execute')),
  0, 'ADM-01: a visitor can call no admin function');
select ok(not has_function_privilege('authenticated','public.service_set_platform_staff(text,text,text,boolean,text)','execute'),
  'ADM-02: users cannot make themselves staff');
select is((select count(*)::int from pg_proc p join pg_namespace n on n.oid=p.pronamespace
            where n.nspname='private' and p.proname in ('require_staff','log_admin_action','apply_staff_change')
              and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute'))),
  0, 'ADM-03: the helpers are not callable from outside');
select ok(not has_table_privilege('authenticated','private.platform_staff','select')
      and not has_table_privilege('authenticated','private.admin_actions','select'), 'ADM-04: the tables are not readable directly');
select ok(not has_table_privilege('service_role','private.admin_actions','insert,update,delete,truncate'),
  'ADM-05: the service key cannot write or erase the record');

-- Operator
select throws_ok($$select public.service_set_platform_staff('967700000569','x y','owner')$$, 'P0002', 'account_not_found', 'ADM-06: the account must exist');
select throws_ok($$select public.service_set_platform_staff('967700000566','Store owner','owner')$$, '22023', 'personal_account', 'ADM-07: a store account cannot be a staff account');
select lives_ok($$select public.service_set_platform_staff('+967 700000561','Owner One','owner')$$, 'ADM-08: the operator adds the first owner');
select is((select actor_role || ':' || action from private.admin_actions order by id desc limit 1), 'operator:staff.add', 'ADM-09: the operator''s change is recorded');

-- Refusals, for every guarded function
set local role authenticated;
select pg_temp.act_as(5);
select is(public.admin_me(), '{"staff": false}'::jsonb, 'ADM-10: an ordinary user is told nothing more');
select throws_ok('select public.admin_start_session()', '42501', 'Not authorized', 'ADM-11: ordinary user, start session');
select throws_ok('select public.admin_list_staff()', '42501', 'Not authorized', 'ADM-12: ordinary user, staff list');
select throws_ok($$select public.admin_set_staff('967700000565','Me Now','owner',true,'because')$$, '42501', 'Not authorized', 'ADM-13: ordinary user, staff change');
select throws_ok('select public.admin_action_log()', '42501', 'Not authorized', 'ADM-14: ordinary user, record');

select pg_temp.act_as(1, 'aal1');
select is(public.admin_me()->>'mfa', 'false', 'ADM-15: staff without the second factor are asked for it');
select throws_ok('select public.admin_start_session()', '42501', 'mfa_required', 'ADM-16: no second factor, start session');
select throws_ok('select public.admin_list_staff()', '42501', 'mfa_required', 'ADM-17: no second factor, staff list');
select throws_ok($$select public.admin_set_staff('967700000562','Two','owner',true,'because')$$, '42501', 'mfa_required', 'ADM-18: no second factor, staff change');
select throws_ok('select public.admin_action_log()', '42501', 'mfa_required', 'ADM-19: no second factor, record');

select pg_temp.act_as(1, 'aal2', 9);
select throws_ok('select public.admin_list_staff()', '42501', 'session_expired', 'ADM-20: a session over 12 hours old is refused');
select pg_temp.act_as(1, 'aal2', 8);
select throws_ok('select public.admin_list_staff()', '42501', 'session_expired', 'ADM-21: a signed-out session is refused');
select pg_temp.act_as(1, 'aal2', 2);
select throws_ok('select public.admin_list_staff()', '42501', 'session_expired', 'ADM-22: another person''s session is refused');

-- Owner
select pg_temp.act_as(1);
select lives_ok('select public.admin_start_session()', 'ADM-23: the owner enters');
select lives_ok('select public.admin_start_session()', 'ADM-24: entering again is harmless');
select is((select count(*)::int from jsonb_array_elements(public.admin_action_log()) x where x->>'action'='session.start' and (x->>'created_at')::timestamptz = now()), 1, 'ADM-25: one record per session');
select throws_ok($$select public.admin_set_staff('967700000561','Owner One','auditor',true,'because')$$, '42501', 'own_role', 'ADM-26: nobody changes their own role');
select throws_ok($$select public.admin_set_staff('967700000562','Finance','finance',true,'  ')$$, '22023', 'reason_required', 'ADM-27: a reason is required');
select throws_ok($$select public.admin_set_staff('967700000562','Finance','god',true,'because')$$, '22023', 'invalid_role', 'ADM-28: unknown role');
select lives_ok($$select public.admin_set_staff('967700000562','Finance','finance',true,'new hire')$$, 'ADM-29: the owner adds staff');
select lives_ok($$select public.admin_set_staff('967700000563','Auditor','auditor',true,'new hire')$$, 'ADM-30: the owner adds an auditor');
select is((select x->>'actor_name' || ':' || (x->>'reason') || ':' || (x#>>'{new_data,role}')
             from jsonb_array_elements(public.admin_action_log(null,1)) x), 'Owner One:new hire:auditor', 'ADM-31: the record says who, why and what');

-- Wrong role
select pg_temp.act_as(2);
select throws_ok('select public.admin_list_staff()', '42501', 'role_denied', 'ADM-32: finance cannot see the staff list');
select throws_ok('select public.admin_action_log()', '42501', 'role_denied', 'ADM-33: finance cannot read the record');
select pg_temp.act_as(3);
select lives_ok('select public.admin_action_log()', 'ADM-34: the auditor reads the record');
select throws_ok($$select public.admin_set_staff('967700000564','Four','owner',true,'because')$$, '42501', 'role_denied', 'ADM-35: the auditor changes nothing');

-- Stopped staff lose access at once
select pg_temp.act_as(1);
select public.admin_set_staff('967700000563','Auditor','auditor',false,'left the team');
select pg_temp.act_as(3);
select throws_ok('select public.admin_action_log()', '42501', 'Not authorized', 'ADM-36: a stopped member is refused at once');
reset role;

select set_config('request.jwt.claim.sub','',true), set_config('request.jwt.claims','',true);
select throws_ok($$select public.service_set_platform_staff('967700000561','Owner One','owner',false)$$, '55000', 'last_owner', 'ADM-37: the last owner stays');
select throws_ok('update private.admin_actions set reason=''x''', '55000', null, 'ADM-38: the record cannot be edited');
select throws_ok('delete from private.admin_actions', '55000', null, 'ADM-39: the record cannot be erased');

select * from finish();
rollback;
