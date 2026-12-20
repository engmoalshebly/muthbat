-- 20261219220000_auth_low_fixes.sql
-- 1. A WhatsApp code is consumed before the account is created or its
--    password reset. When that step then fails on the server's side, the
--    server hands the code back, so the person can retry with the same code
--    instead of waiting for a new message.
-- 2. Old codes and rate-limit counters are removed on a schedule; nothing
--    removed them before.
begin;

create or replace function private.service_release_otp(p_challenge_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_released integer;
begin
  -- Only a code consumed just now, still unexpired, and not replaced by a
  -- newer code for the same number (a new request also marks older codes
  -- consumed) is handed back.
  update private.otp_challenges c
  set consumed_at = null
  where c.id = p_challenge_id
    and c.consumed_at is not null
    and c.consumed_at > now() - interval '2 minutes'
    and c.expires_at > now()
    and not exists (
      select 1 from private.otp_challenges n
      where n.phone_e164 = c.phone_e164
        and n.created_at > c.created_at
    );
  get diagnostics v_released = row_count;
  return v_released = 1;
end;
$$;

create or replace function public.service_release_whatsapp_otp(p_challenge_id uuid)
returns boolean
language sql
security definer
set search_path = ''
as $$ select private.service_release_otp(p_challenge_id); $$;

revoke all on function private.service_release_otp(uuid) from public, anon, authenticated;
revoke all on function public.service_release_whatsapp_otp(uuid) from public, anon, authenticated;
grant execute on function public.service_release_whatsapp_otp(uuid) to service_role;

create or replace function private.purge_auth_throttle_rows()
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- Codes live five minutes; a day keeps them for support questions.
  delete from private.otp_challenges
  where id in (
    select id from private.otp_challenges
    where created_at < now() - interval '1 day'
    order by created_at
    limit 5000
  );
  -- The longest window is one day.
  delete from private.rate_limit_windows
  where ctid in (
    select ctid from private.rate_limit_windows
    where window_started_at < now() - interval '2 days'
    limit 5000
  );
end;
$$;

revoke all on function private.purge_auth_throttle_rows() from public, anon, authenticated, service_role;

select cron.schedule('auth-throttle-cleanup', '40 * * * *', 'select private.purge_auth_throttle_rows();');

commit;
