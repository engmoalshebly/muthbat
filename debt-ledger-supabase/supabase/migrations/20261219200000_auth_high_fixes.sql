begin;

-- 1. A phone number is the account's identity and is proven by the server's
-- WhatsApp OTP only when the account is created. With phone auto-confirmation
-- on, GoTrue's own "update user" call would move an account to any number
-- that has not signed up yet, confirmed, and bootstrap-user-contact would
-- then hand that number's customer records to the account. No flow of this
-- app changes a number, so the database refuses it whatever the Auth
-- settings are. Soft deletion (which scrambles the phone in the same update
-- that sets deleted_at) stays possible. A deliberate change by an operator
-- sets `muthbat.allow_phone_change` to 'on' in its own transaction.
create or replace function private.guard_auth_phone_change()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.phone is distinct from old.phone
    and new.deleted_at is null
    and coalesce(current_setting('muthbat.allow_phone_change', true), '') <> 'on'
  then
    raise exception 'phone_change_not_allowed'
      using errcode = '42501',
            hint = 'An account''s phone number is fixed once it is verified.';
  end if;
  return new;
end;
$$;

revoke all on function private.guard_auth_phone_change() from public, anon, authenticated;

drop trigger if exists guard_auth_phone_change on auth.users;
create trigger guard_auth_phone_change
  before update of phone on auth.users
  for each row
  execute function private.guard_auth_phone_change();

-- 2. A password reset must end every existing session: otherwise a stolen
-- phone or session keeps refreshing after the owner resets the password.
-- Deleting the sessions removes their refresh tokens (session_id cascades);
-- tokens without a session are removed explicitly.
create or replace function public.service_revoke_user_sessions(p_user_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_sessions integer;
begin
  if p_user_id is null then
    raise exception 'user_required';
  end if;
  delete from auth.refresh_tokens where user_id = p_user_id::text;
  delete from auth.sessions where user_id = p_user_id;
  get diagnostics v_sessions = row_count;
  return v_sessions;
end;
$$;

revoke all on function public.service_revoke_user_sessions(uuid) from public, anon, authenticated;
grant execute on function public.service_revoke_user_sessions(uuid) to service_role;

commit;
