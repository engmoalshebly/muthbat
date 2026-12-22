-- Supabase Auth names an authenticator entry after the account's email and
-- answers 500 ("AccountName must be set") when there is none. Accounts here
-- have only a phone, so staff could never turn on the second factor.
--
-- Staff accounts get a label in the email field. `.invalid` can never receive
-- mail (RFC 2606), and the address stays unconfirmed, so it opens no second
-- way to sign in or to recover the account.
begin;

create function private.label_staff_account()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update auth.users
     set email = phone || '@staff.invalid'
   where id = new.user_id and coalesce(email, '') = '' and coalesce(phone, '') <> '';
  return new;
end;
$$;
revoke all on function private.label_staff_account() from public, anon, authenticated;

create trigger label_staff_account
after insert or update on private.platform_staff
for each row execute function private.label_staff_account();

update auth.users u
   set email = u.phone || '@staff.invalid'
  from private.platform_staff s
 where s.user_id = u.id and coalesce(u.email, '') = '' and coalesce(u.phone, '') <> '';

commit;
