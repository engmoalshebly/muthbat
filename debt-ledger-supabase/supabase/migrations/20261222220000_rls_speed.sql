-- Reading many rows asked "is this user a member of this store?" once for every
-- row, in a function call of its own: about 330 ms for 20,000 rows. The user's
-- stores, customer record and linked accounts are now looked up once for each
-- query and compared with the column. Who sees what does not change.

create function private.my_business_ids(p_roles public.business_role[] default null)
returns setof uuid language sql stable security definer rows 3 set search_path = '' as $$
  select bm.business_id from public.business_members bm
   where bm.user_id = (select auth.uid()) and bm.status = 'active'
     and (p_roles is null or bm.role = any (p_roles))
$$;

create function private.my_customer_ids()
returns setof uuid language sql stable security definer rows 1 set search_path = '' as $$
  select c.id from public.customers c
   where c.user_id = (select auth.uid()) and c.status = 'active'
$$;

create function private.my_linked_account_ids()
returns setof uuid language sql stable security definer rows 5 set search_path = '' as $$
  select bc.id from public.business_customers bc
    join public.customers c on c.id = bc.customer_id
   where c.user_id = (select auth.uid()) and c.status = 'active' and bc.link_status = 'linked'
$$;

-- Policies run them as the signed-in user; schema private is not in the API.
revoke all on function private.my_business_ids(public.business_role[]) from public, anon;
revoke all on function private.my_customer_ids() from public, anon;
revoke all on function private.my_linked_account_ids() from public, anon;
grant execute on function private.my_business_ids(public.business_role[]) to authenticated;
grant execute on function private.my_customer_ids() to authenticated;
grant execute on function private.my_linked_account_ids() to authenticated;

-- array(select ...) rather than in (select ...), so an index on the column can be used.

alter policy accounting_periods_select_member on public.accounting_periods
  using (business_id = any (array(select private.my_business_ids())));

alter policy automation_rules_write_admin on public.automation_rules
  using (business_id = any (array(select private.my_business_ids(array['owner','admin']::public.business_role[]))));

alter policy automation_rules_select_staff on public.automation_rules
  using (business_id = any (array(select private.my_business_ids())));

alter policy automation_runs_select_staff on public.automation_runs
  using (exists (select 1 from public.automation_rules ar where ((ar.id = automation_runs.rule_id) and ar.business_id = any (array(select private.my_business_ids())))));

alter policy accounting_settings_select_member on public.business_accounting_settings
  using (business_id = any (array(select private.my_business_ids())));

alter policy automation_settings_write_admin on public.business_automation_settings
  using (business_id = any (array(select private.my_business_ids(array['owner','admin']::public.business_role[]))));

alter policy automation_settings_select_staff on public.business_automation_settings
  using (business_id = any (array(select private.my_business_ids())));

alter policy business_customers_select_allowed on public.business_customers
  using (business_id = any (array(select private.my_business_ids())) or ((link_status = 'linked') and customer_id = any (array(select private.my_customer_ids()))));

alter policy businesses_select_allowed on public.businesses
  using (id = any (array(select private.my_business_ids())) or (exists (select 1 from public.business_customers bc where ((bc.business_id = businesses.id) and (bc.link_status = 'linked') and bc.customer_id = any (array(select private.my_customer_ids()))))));

alter policy chart_of_accounts_select_member on public.chart_of_accounts
  using (business_id = any (array(select private.my_business_ids())));

alter policy customer_currency_balances_select_member on public.customer_currency_balances
  using (business_id = any (array(select private.my_business_ids())) or business_customer_id = any (array(select private.my_linked_account_ids())));

alter policy link_requests_select_allowed on public.customer_link_requests
  using (target_customer_id = any (array(select private.my_customer_ids())) or (exists (select 1 from public.business_customers bc where ((bc.id = customer_link_requests.business_customer_id) and bc.business_id = any (array(select private.my_business_ids()))))));

alter policy customers_select_allowed on public.customers
  using (id = any (array(select private.my_customer_ids())) or (exists (select 1 from public.business_customers bc where ((bc.customer_id = customers.id) and bc.business_id = any (array(select private.my_business_ids()))))));

alter policy dispute_events_select_allowed on public.dispute_events
  using (exists (select 1 from (public.disputes d join public.ledger_entries le on ((le.id = d.entry_id))) where ((d.id = dispute_events.dispute_id) and (d.business_id = any (array(select private.my_business_ids())) or le.business_customer_id = any (array(select private.my_linked_account_ids()))))));

alter policy dispute_message_files_select_allowed on public.dispute_message_files
  using (exists (select 1 from (public.dispute_messages dm join public.disputes d on ((d.id = dm.dispute_id))) where ((dm.id = dispute_message_files.message_id) and (d.business_id = any (array(select private.my_business_ids())) or d.customer_id = any (array(select private.my_customer_ids()))))));

alter policy dispute_messages_select_allowed on public.dispute_messages
  using (exists (select 1 from (public.disputes d join public.ledger_entries le on ((le.id = d.entry_id))) where ((d.id = dispute_messages.dispute_id) and (d.business_id = any (array(select private.my_business_ids())) or le.business_customer_id = any (array(select private.my_linked_account_ids()))))));

alter policy dispute_state_select_allowed on public.dispute_state
  using (exists (select 1 from (public.disputes d join public.ledger_entries le on ((le.id = d.entry_id))) where ((d.id = dispute_state.dispute_id) and (d.business_id = any (array(select private.my_business_ids())) or le.business_customer_id = any (array(select private.my_linked_account_ids()))))));

alter policy disputes_select_allowed on public.disputes
  using (business_id = any (array(select private.my_business_ids())) or (exists (select 1 from public.ledger_entries le where ((le.id = disputes.entry_id) and le.business_customer_id = any (array(select private.my_linked_account_ids()))))));

alter policy confirmations_select_allowed on public.entry_confirmations
  using (exists (select 1 from public.ledger_entries le where le.id = entry_confirmations.entry_id));

alter policy files_select_allowed on public.files
  using (((business_id is not null) and business_id = any (array(select private.my_business_ids()))) or ((customer_id is not null) and customer_id = any (array(select private.my_customer_ids()))));

alter policy journal_entries_select_member on public.journal_entries
  using (business_id = any (array(select private.my_business_ids())));

alter policy journal_lines_select_member on public.journal_entry_lines
  using (exists (select 1 from public.journal_entries je where ((je.id = journal_entry_lines.journal_entry_id) and je.business_id = any (array(select private.my_business_ids())))));

alter policy ledger_entries_select_allowed on public.ledger_entries
  using (business_id = any (array(select private.my_business_ids())) or business_customer_id = any (array(select private.my_linked_account_ids())));

alter policy amendments_read_allowed on public.ledger_entry_amendments
  using (business_id = any (array(select private.my_business_ids())) or (exists (select 1 from public.ledger_entries le where (((le.id = ledger_entry_amendments.original_entry_id) or (le.id = ledger_entry_amendments.replacement_entry_id)) and le.business_customer_id = any (array(select private.my_linked_account_ids()))))));

alter policy ledger_events_select_allowed on public.ledger_entry_events
  using (business_id = any (array(select private.my_business_ids())) or (exists (select 1 from public.ledger_entries le where ((le.id = ledger_entry_events.entry_id) and le.business_customer_id = any (array(select private.my_linked_account_ids()))))));

alter policy ledger_entry_files_select_allowed on public.ledger_entry_files
  using (exists (select 1 from public.ledger_entries le where le.id = ledger_entry_files.entry_id));

alter policy ledger_entry_items_select_allowed on public.ledger_entry_items
  using (exists (select 1 from public.ledger_entries le where ((le.id = ledger_entry_items.entry_id) and (le.business_id = any (array(select private.my_business_ids())) or le.business_customer_id = any (array(select private.my_linked_account_ids()))))));

alter policy ledger_state_select_allowed on public.ledger_entry_state
  using (exists (select 1 from public.ledger_entries le where le.id = ledger_entry_state.entry_id));

alter policy reminders_select_staff on public.reminders
  using (business_id = any (array(select private.my_business_ids())));

alter policy shop_requests_read on public.shop_requests
  using (((customer_user_id = (select auth.uid())) and business_customer_id = any (array(select private.my_linked_account_ids()))) or business_id = any (array(select private.my_business_ids(array['owner','admin']::public.business_role[]))));

alter policy statement_items_select_allowed on public.statement_items
  using (exists (select 1 from public.statements s where ((s.id = statement_items.statement_id) and (s.customer_id = any (array(select private.my_customer_ids())) or ((s.business_id is not null) and s.business_id = any (array(select private.my_business_ids())))))));

alter policy statements_select_allowed on public.statements
  using (customer_id = any (array(select private.my_customer_ids())) or ((scope = 'business_customer') and (business_id is not null) and business_id = any (array(select private.my_business_ids()))));
