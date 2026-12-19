-- 20261219210000_auth_medium_fixes.sql
-- Account recovery checks the WhatsApp code before the new-password screen,
-- so a mistyped code is caught at once instead of after a new password was
-- typed twice. The check does not consume the code: the reset itself still
-- consumes it atomically with the password change (service_verify_otp).
begin;

create or replace function private.service_check_otp(
  p_challenge_id uuid,
  p_code text,
  p_phone text
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_challenge private.otp_challenges%rowtype;
begin
  if p_challenge_id is null or p_code is null or p_phone is null then
    return false;
  end if;

  select * into v_challenge
  from private.otp_challenges
  where id = p_challenge_id
    and phone_e164 = trim(p_phone)
  for update;

  if not found
    or v_challenge.consumed_at is not null
    or v_challenge.expires_at <= now()
    or v_challenge.attempts_left <= 0
  then
    return false;
  end if;

  if encode(extensions.digest(trim(p_code), 'sha256'), 'hex') = v_challenge.code_hash then
    return true;
  end if;

  -- A wrong guess costs an attempt exactly as at the reset itself, so the
  -- check gives no extra guesses at a code.
  update private.otp_challenges
  set attempts_left = attempts_left - 1
  where id = p_challenge_id;
  return false;
end;
$$;

create or replace function public.service_check_whatsapp_otp(
  p_challenge_id uuid,
  p_code text,
  p_phone text
)
returns boolean
language sql
security definer
set search_path = ''
as $$ select private.service_check_otp(p_challenge_id, p_code, p_phone); $$;

revoke all on function private.service_check_otp(uuid, text, text) from public, anon, authenticated;
revoke all on function public.service_check_whatsapp_otp(uuid, text, text) from public, anon, authenticated;
grant execute on function public.service_check_whatsapp_otp(uuid, text, text) to service_role;

commit;
