-- Findings of the row-level-security review of 2026-12-22. No store could read
-- another store's rows; these close what was left around that.

-- 1. Reminders are written by the automation worker alone. The app never wrote
--    them, yet a store could insert one that names another store's customer,
--    and rewrite the text and status of its own.
drop policy if exists reminders_insert_staff on public.reminders;
drop policy if exists reminders_update_staff on public.reminders;
revoke insert, update on public.reminders from authenticated;

--    Whoever writes, the customer must belong to the same store.
alter table public.business_customers
  add constraint business_customers_id_business_id_key unique (id, business_id);
alter table public.reminders
  add constraint reminders_customer_of_business_fkey
  foreign key (business_customer_id, business_id)
  references public.business_customers (id, business_id) on delete restrict;

-- 2. A customer sees a balance only while linked, as with the entries behind
--    it. Before, it was visible while a link was pending and after it ended.
alter policy customer_currency_balances_select_member on public.customer_currency_balances
  using (
    private.is_business_member(business_id, null)
    or private.can_customer_access_business_customer(business_customer_id)
  );

-- 3. A device's sync position can name only the user's own store.
alter policy sync_checkpoints_own_all on public.sync_checkpoints
  using (user_id = (select auth.uid()))
  with check (
    user_id = (select auth.uid())
    and (business_id is null or private.is_business_member(business_id, null))
  );

-- 4. Privileges beyond what is used. RLS does not apply to TRUNCATE.
revoke all on
  public.account_trial_balance,
  public.accounting_reconciliation,
  public.business_customer_account_positions,
  public.business_customer_balances,
  public.customer_business_summary,
  public.reconciliation_customer_ar
from authenticated;
grant select on
  public.account_trial_balance,
  public.accounting_reconciliation,
  public.business_customer_account_positions,
  public.business_customer_balances,
  public.customer_business_summary,
  public.reconciliation_customer_ar
to authenticated;

revoke all on public.notification_preferences from authenticated;
grant select, insert, update on public.notification_preferences to authenticated;

--    Edge Functions alone use it, as service_role.
revoke all on public.upload_sessions from authenticated;

-- 5. A new table, view or sequence gives signed-in users nothing until its
--    migration grants it, as 20261220150000 did for anon.
alter default privileges for role postgres in schema public
  revoke all on tables from authenticated;
alter default privileges for role postgres in schema public
  revoke all on sequences from authenticated;

-- 6. No user holds a privilege on schema private's tables. RLS without a policy
--    is a second lock; the owner and service_role pass it.
alter table private.account_deletions enable row level security;
alter table private.audit_logs enable row level security;
alter table private.customer_action_receipts enable row level security;
alter table private.customer_contacts enable row level security;
alter table private.dead_letter_jobs enable row level security;
alter table private.local_notebook_imports enable row level security;
alter table private.notification_delivery_attempts enable row level security;
alter table private.notification_outbox enable row level security;
alter table private.otp_challenges enable row level security;
alter table private.rate_limit_windows enable row level security;
alter table private.support_team enable row level security;

-- 7. Columns that policies filter on, or that deletes look up.
create index if not exists idx_files_business on public.files (business_id);
create index if not exists idx_files_customer on public.files (customer_id);
create index if not exists idx_dispute_events_dispute on public.dispute_events (dispute_id);
create index if not exists idx_ledger_entry_events_business on public.ledger_entry_events (business_id);
create index if not exists idx_ledger_entry_amendments_business on public.ledger_entry_amendments (business_id);
create index if not exists idx_reminders_business on public.reminders (business_id);
create index if not exists idx_shop_requests_business_customer on public.shop_requests (business_customer_id);
create index if not exists idx_statements_business_customer on public.statements (business_customer_id);
create index if not exists idx_user_consents_user on public.user_consents (user_id);
