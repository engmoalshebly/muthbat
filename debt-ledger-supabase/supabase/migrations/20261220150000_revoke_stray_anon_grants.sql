-- Anonymous callers must not hold any privilege on tables, views or
-- sequences in schema public.
--
-- Supabase's default privileges in schema public grant anon everything on
-- each new table, view and sequence, so every object created without its own
-- explicit revoke kept them: six views (account_trial_balance,
-- accounting_reconciliation, business_customer_account_positions,
-- business_customer_balances, customer_business_summary,
-- reconciliation_customer_ar), two tables (notification_preferences,
-- upload_sessions) and two sequences. Row level security and
-- security_invoker views kept their rows hidden, but a grant should not be
-- the only thing standing between anon and a table.
--
-- No app path reads public objects as anon: sign-in, OTP and sign-up go
-- through Edge Functions and SECURITY DEFINER RPCs.

revoke all on all tables in schema public from anon;
revoke all on all sequences in schema public from anon;

-- Stop objects created by later migrations from picking the grants up again.
alter default privileges for role postgres in schema public
  revoke all on tables from anon;
alter default privileges for role postgres in schema public
  revoke all on sequences from anon;
alter default privileges for role postgres in schema public
  revoke execute on functions from anon;
