-- 048_otp_release_and_cleanup.sql
-- A code consumed by a signup or reset that then failed on the server can be
-- handed back once; a replaced code cannot. Old codes and rate-limit rows are
-- removed by the scheduled cleanup.
begin;
select plan(7);

set local role service_role;
select set_config('test.otp', public.service_request_whatsapp_otp('+967700048101')::text, true);
select is(public.service_verify_whatsapp_otp((current_setting('test.otp')::jsonb->>'challenge_id')::uuid,
  current_setting('test.otp')::jsonb->>'code', '+967700048101'), true, 'ORC-01: the code is consumed');
select is(public.service_release_whatsapp_otp((current_setting('test.otp')::jsonb->>'challenge_id')::uuid),
  true, 'ORC-02: the server hands the code back');
select is(public.service_verify_whatsapp_otp((current_setting('test.otp')::jsonb->>'challenge_id')::uuid,
  current_setting('test.otp')::jsonb->>'code', '+967700048101'), true, 'ORC-03: the same code works again');
reset role;

update private.otp_challenges
set created_at = created_at - interval '2 minutes', last_sent_at = last_sent_at - interval '2 minutes'
where phone_e164 = '+967700048101';
set local role service_role;
select public.service_request_whatsapp_otp('+967700048101');
select is(public.service_release_whatsapp_otp((current_setting('test.otp')::jsonb->>'challenge_id')::uuid),
  false, 'ORC-04: a code replaced by a newer one is not handed back');
reset role;

set local role authenticated;
select throws_ok($$select public.service_release_whatsapp_otp(gen_random_uuid())$$,
  '42501', null, 'ORC-05: a signed-in user cannot hand codes back');
reset role;

insert into private.otp_challenges(phone_e164, code_hash, created_at, expires_at, last_sent_at)
values ('+967700048102', 'x', now() - interval '3 days', now() - interval '3 days', now() - interval '3 days');
insert into private.rate_limit_windows(scope, subject_key, window_started_at, hit_count)
values ('orc-test', 'x', now() - interval '3 days', 1);
select private.purge_auth_throttle_rows();
select is((select count(*)::int from private.otp_challenges where phone_e164 = '+967700048102')
  + (select count(*)::int from private.rate_limit_windows where scope = 'orc-test'),
  0, 'ORC-06: old codes and counters are removed');
select is((select count(*)::int from private.otp_challenges where phone_e164 = '+967700048101'),
  2, 'ORC-07: recent codes are kept');

select * from finish();
rollback;
