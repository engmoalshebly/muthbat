-- 047_recovery_otp_check.sql
-- Recovery checks the WhatsApp code before the new-password screen. The check
-- does not consume the code, a wrong guess still costs an attempt, and only
-- the server can run it.
begin;
select plan(6);

set local role service_role;
select set_config('test.otp', public.service_request_whatsapp_otp('+967700047001')::text, true);
select is(public.service_check_whatsapp_otp((current_setting('test.otp')::jsonb->>'challenge_id')::uuid, '000000', '+967700047001'),
  false, 'ROC-01: a wrong code fails the check');
select is(public.service_check_whatsapp_otp((current_setting('test.otp')::jsonb->>'challenge_id')::uuid,
  current_setting('test.otp')::jsonb->>'code', '+967700047001'),
  true, 'ROC-02: the right code passes the check');
reset role;
select is((select attempts_left::int from private.otp_challenges where id=(current_setting('test.otp')::jsonb->>'challenge_id')::uuid),
  4, 'ROC-03: only the wrong guess cost an attempt');

set local role service_role;
select is(public.service_verify_whatsapp_otp((current_setting('test.otp')::jsonb->>'challenge_id')::uuid,
  current_setting('test.otp')::jsonb->>'code', '+967700047001'),
  true, 'ROC-04: the checked code still works for the reset');
select is(public.service_check_whatsapp_otp((current_setting('test.otp')::jsonb->>'challenge_id')::uuid,
  current_setting('test.otp')::jsonb->>'code', '+967700047001'),
  false, 'ROC-05: a consumed code no longer passes the check');
reset role;

set local role authenticated;
select throws_ok(
  $$select public.service_check_whatsapp_otp(gen_random_uuid(), '123456', '+967700047001')$$,
  '42501', null, 'ROC-06: a signed-in user cannot call the check');
reset role;

select * from finish();
rollback;
