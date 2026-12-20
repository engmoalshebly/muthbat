-- 046_auth_phone_lock_and_session_revoke.sql
-- An account's verified phone number cannot be moved to another number (that
-- would hand over the other number's customer records), and a password reset
-- can end every session of the account.
begin;
select plan(9);

insert into auth.users (
  instance_id,id,aud,role,phone,phone_confirmed_at,encrypted_password,
  raw_app_meta_data,raw_user_meta_data,created_at,updated_at
) values
  ('00000000-0000-0000-0000-000000000000','a4611111-1111-1111-1111-111111111111','authenticated','authenticated','967700046001',now(),'not-used','{"provider":"phone","providers":["phone"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','a4622222-2222-2222-2222-222222222222','authenticated','authenticated','967700046002',now(),'not-used','{"provider":"phone","providers":["phone"]}','{}',now(),now());

-- 1. The number of an account is fixed.
select throws_ok(
  $$update auth.users set phone='967700046999',phone_confirmed_at=now() where id='a4611111-1111-1111-1111-111111111111'$$,
  '42501','phone_change_not_allowed',
  'APL-01: a verified account cannot move to another phone number');
select throws_ok(
  $$update auth.users set phone=null where id='a4611111-1111-1111-1111-111111111111'$$,
  '42501','phone_change_not_allowed',
  'APL-02: nor drop its phone number');
select lives_ok(
  $$update auth.users set encrypted_password='changed',updated_at=now() where id='a4611111-1111-1111-1111-111111111111'$$,
  'APL-03: other account changes (a new password) still work');
select is((select phone from auth.users where id='a4611111-1111-1111-1111-111111111111'),'967700046001',
  'APL-04: the number is unchanged');

-- 2. Soft deletion scrambles the phone in the same update that sets deleted_at.
select lives_ok(
  $$update auth.users set phone='deleted-967700046002',deleted_at=now() where id='a4622222-2222-2222-2222-222222222222'$$,
  'APL-05: deleting an account may scramble its number');

-- 3. An operator can still correct a number on purpose, in its own transaction.
select lives_ok(
  $$select set_config('muthbat.allow_phone_change','on',true);
    update auth.users set phone='967700046003' where id='a4611111-1111-1111-1111-111111111111'$$,
  'APL-06: an explicit operator change is allowed');
select set_config('muthbat.allow_phone_change','',true);

-- 4. Ending every session of an account.
insert into auth.sessions (id,user_id,created_at,updated_at) values
  ('a46aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaa1','a4611111-1111-1111-1111-111111111111',now(),now()),
  ('a46aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaa2','a4611111-1111-1111-1111-111111111111',now(),now());
insert into auth.refresh_tokens (instance_id,token,user_id,revoked,created_at,updated_at,session_id) values
  ('00000000-0000-0000-0000-000000000000','apl-token-1','a4611111-1111-1111-1111-111111111111',false,now(),now(),'a46aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaa1'),
  ('00000000-0000-0000-0000-000000000000','apl-token-2','a4611111-1111-1111-1111-111111111111',false,now(),now(),'a46aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaa2');

set local role authenticated;
select set_config('request.jwt.claim.sub','a4611111-1111-1111-1111-111111111111',true);
select throws_ok(
  $$select public.service_revoke_user_sessions('a4611111-1111-1111-1111-111111111111')$$,
  '42501',null,
  'APL-07: a signed-in user cannot call the session revocation');
reset role;

set local role service_role;
select is(public.service_revoke_user_sessions('a4611111-1111-1111-1111-111111111111'),2,
  'APL-08: the server ends both sessions');
reset role;
select is(
  (select count(*)::int from auth.sessions where user_id='a4611111-1111-1111-1111-111111111111')
  + (select count(*)::int from auth.refresh_tokens where user_id='a4611111-1111-1111-1111-111111111111'),
  0,
  'APL-09: no session or refresh token is left');

select * from finish();
rollback;
