-- Advanced accounting audit fixes:
--
-- 1. accounting_reconciliation joined account_trial_balance using hardcoded
--    account_code = '1100' instead of business_accounting_settings.accounts_receivable_account_id.
-- 2. Add reversal_of_journal_entry_id on journal_entries and expose
--    public.reverse_manual_journal(...) so manual adjustments can be reversed
--    cleanly without violating immutability.
-- 3. Expose public.create_chart_account(...) so owners/admins/accountants can
--    expand the chart of accounts (bank, expenses, suppliers, equity, etc.).
-- 4. Guard close_accounting_period against locking a business while
--    accounting_reconciliation reports any unreconciled currency.
--
-- Reversing a manual entry and adding accounts need the advanced_accounting
-- plan feature, like posting one (see 20261221090000_plan_feature_gates).

begin;

-- 1 -------------------------------------------------------------------------
-- Fix accounting_reconciliation to use accounts_receivable_account_id.
create or replace view public.accounting_reconciliation
with (security_invoker=true)
as
with scope as (
  select business_id, currency_code from public.ledger_entries
  union
  select je.business_id, jel.currency_code
  from public.journal_entry_lines jel
  join public.journal_entries je on je.id = jel.journal_entry_id
), ledger as (
  select business_id, currency_code,
    sum(case when direction = 'debit' then amount else -amount end)::numeric(20,4) as balance
  from public.ledger_entries
  group by business_id, currency_code
), customer_projection as (
  select business_id, currency_code, sum(current_balance)::numeric(20,4) as balance
  from public.business_customer_balances
  group by business_id, currency_code
), ar_journal as (
  select je.business_id, jel.currency_code,
    sum(jel.debit_amount - jel.credit_amount)::numeric(20,4) as balance
  from public.journal_entry_lines jel
  join public.journal_entries je
    on je.id = jel.journal_entry_id and je.status = 'posted'
  join public.business_accounting_settings s
    on s.business_id = je.business_id
   and s.accounts_receivable_account_id = jel.account_id
  group by je.business_id, jel.currency_code
), trial as (
  select atb.business_id, atb.currency_code, atb.signed_balance::numeric(20,4) as balance
  from public.account_trial_balance atb
  join public.business_accounting_settings s
    on s.business_id = atb.business_id
   and s.accounts_receivable_account_id = atb.account_id
)
select
  s.business_id,
  s.currency_code,
  coalesce(l.balance, 0)::numeric(20,4) as ledger_balance,
  coalesce(cp.balance, 0)::numeric(20,4) as customer_balance,
  coalesce(aj.balance, 0)::numeric(20,4) as journal_ar_balance,
  coalesce(t.balance, 0)::numeric(20,4) as trial_balance,
  (coalesce(l.balance, 0) = coalesce(cp.balance, 0)
   and coalesce(l.balance, 0) = coalesce(aj.balance, 0)
   and coalesce(l.balance, 0) = coalesce(t.balance, 0)) as is_reconciled
from scope s
left join ledger l using (business_id, currency_code)
left join customer_projection cp using (business_id, currency_code)
left join ar_journal aj using (business_id, currency_code)
left join trial t using (business_id, currency_code);

grant select on public.accounting_reconciliation to authenticated;

-- 2 -------------------------------------------------------------------------
-- Manual journal reversal support.
alter table public.journal_entries
  add column if not exists reversal_of_journal_entry_id uuid
  references public.journal_entries(id) on delete restrict;

create unique index if not exists idx_journal_entries_reversal_of
  on public.journal_entries(reversal_of_journal_entry_id)
  where reversal_of_journal_entry_id is not null;

alter table public.command_receipts
  drop constraint if exists command_receipts_command_type_check;
alter table public.command_receipts
  add constraint command_receipts_command_type_check check (
    command_type in (
      'create_ledger_entry','reverse_ledger_entry','confirm_ledger_entry',
      'open_dispute','add_dispute_message','resolve_dispute',
      'apply_customer_discount','post_manual_journal','reverse_manual_journal',
      'create_statement'
    )
  );

create or replace function private.command_reverse_manual_journal(
  p_journal_entry_id uuid,
  p_reason text default null,
  p_entry_date date default null,
  p_client_request_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_orig public.journal_entries%rowtype;
  v_existing uuid;
  v_reversal_id uuid;
  v_reversal_date date;
  v_request_id uuid := coalesce(p_client_request_id, gen_random_uuid());
  v_desc text;
begin
  perform pg_advisory_xact_lock(hashtextextended(v_request_id::text, 0));

  select result_entity_id into v_existing
  from public.command_receipts
  where idempotency_key = v_request_id
    and command_type = 'reverse_manual_journal';
  if found then
    return v_existing;
  end if;

  select * into v_orig
  from public.journal_entries
  where id = p_journal_entry_id
  for update;

  if not found then
    raise exception 'Journal entry not found' using errcode = 'P0002';
  end if;

  if not private.is_business_member(
    v_orig.business_id,
    array['owner','admin','accountant']::public.business_role[]
  ) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;

  if v_orig.source_type <> 'manual_adjustment' then
    raise exception 'Only manual journal entries can be reversed here' using errcode = '22023';
  end if;

  if v_orig.status <> 'posted' then
    raise exception 'Journal entry is not posted' using errcode = '22023';
  end if;

  if v_orig.reversal_of_journal_entry_id is not null then
    raise exception 'A reversal journal entry cannot be reversed' using errcode = '22023';
  end if;

  if exists (
    select 1 from public.journal_entries
    where reversal_of_journal_entry_id = v_orig.id
  ) then
    raise exception 'Journal entry has already been reversed' using errcode = '23505';
  end if;

  select coalesce(
    p_entry_date,
    (pg_catalog.now() at time zone coalesce(b.timezone, 'Asia/Aden'))::date
  ) into v_reversal_date
  from public.businesses b
  where b.id = v_orig.business_id;

  perform private.assert_posting_period_open(v_orig.business_id, v_reversal_date);

  v_desc := left(
    'عكس القيد #' || v_orig.entry_number::text
    || case
         when nullif(btrim(coalesce(p_reason, '')), '') is not null
           then ' - ' || btrim(p_reason)
         else ': ' || v_orig.description
       end,
    500
  );

  insert into public.journal_entries(
    business_id,
    source_type,
    source_reference,
    entry_date,
    description,
    posted_by_user_id,
    currency_code,
    reversal_of_journal_entry_id
  )
  values(
    v_orig.business_id,
    'manual_adjustment',
    'REV-' || v_orig.entry_number::text,
    v_reversal_date,
    v_desc,
    (select auth.uid()),
    v_orig.currency_code,
    v_orig.id
  )
  returning id into v_reversal_id;

  insert into public.journal_entry_lines(
    journal_entry_id,
    line_number,
    account_id,
    business_customer_id,
    description,
    debit_amount,
    credit_amount,
    currency_code
  )
  select
    v_reversal_id,
    row_number() over (order by line_number)::smallint,
    account_id,
    business_customer_id,
    coalesce(description, v_desc),
    credit_amount,
    debit_amount,
    currency_code
  from public.journal_entry_lines
  where journal_entry_id = v_orig.id
  order by line_number;

  insert into public.command_receipts(
    idempotency_key, user_id, command_type, status, result_entity_id, result
  )
  values(
    v_request_id,
    (select auth.uid()),
    'reverse_manual_journal',
    'accepted',
    v_reversal_id,
    jsonb_build_object(
      'journal_entry_id', v_reversal_id,
      'reversal_of_journal_entry_id', v_orig.id
    )
  )
  on conflict(idempotency_key) do nothing;

  return v_reversal_id;
end;
$function$;

revoke all on function private.command_reverse_manual_journal(uuid, text, date, uuid) from public, anon;
grant execute on function private.command_reverse_manual_journal(uuid, text, date, uuid) to authenticated, service_role;

create or replace function public.reverse_manual_journal(
  p_journal_entry_id uuid,
  p_reason text default null,
  p_entry_date date default null,
  p_client_request_id uuid default null
)
returns uuid
language plpgsql
set search_path to ''
as $$
begin
  perform private.assert_business_feature(
    (select business_id from public.journal_entries where id = p_journal_entry_id),
    'advanced_accounting');
  return private.command_reverse_manual_journal(
    p_journal_entry_id, p_reason, p_entry_date, p_client_request_id);
end;
$$;

revoke all on function public.reverse_manual_journal(uuid, text, date, uuid) from public, anon;
grant execute on function public.reverse_manual_journal(uuid, text, date, uuid) to authenticated, service_role;

-- 3 -------------------------------------------------------------------------
-- Chart of accounts management RPC.
create or replace function private.command_create_chart_account(
  p_business_id uuid,
  p_account_code text,
  p_account_name text,
  p_account_class public.account_class
)
returns uuid
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_code text := btrim(coalesce(p_account_code, ''));
  v_name text := btrim(coalesce(p_account_name, ''));
  v_normal public.account_normal_balance;
  v_id uuid;
begin
  if not private.is_business_member(
    p_business_id,
    array['owner','admin','accountant']::public.business_role[]
  ) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;

  perform private.assert_business_feature(p_business_id, 'advanced_accounting');

  if v_code !~ '^[0-9]{4,12}$' then
    raise exception 'Account code must be 4 to 12 digits' using errcode = '22023';
  end if;

  if char_length(v_name) < 2 or char_length(v_name) > 160 then
    raise exception 'Account name must be between 2 and 160 characters' using errcode = '22023';
  end if;

  v_normal := case
    when p_account_class in ('asset', 'expense') then 'debit'::public.account_normal_balance
    else 'credit'::public.account_normal_balance
  end;

  insert into public.chart_of_accounts(
    business_id,
    account_code,
    account_name,
    account_class,
    normal_balance,
    is_control_account,
    allows_manual_posting,
    status
  )
  values(
    p_business_id,
    v_code,
    v_name,
    p_account_class,
    v_normal,
    false,
    true,
    'active'
  )
  returning id into v_id;

  return v_id;
end;
$function$;

revoke all on function private.command_create_chart_account(uuid, text, text, public.account_class) from public, anon;
grant execute on function private.command_create_chart_account(uuid, text, text, public.account_class) to authenticated, service_role;

create or replace function public.create_chart_account(
  p_business_id uuid,
  p_account_code text,
  p_account_name text,
  p_account_class public.account_class
)
returns uuid
language sql
set search_path to ''
as $$
  select private.command_create_chart_account(
    p_business_id, p_account_code, p_account_name, p_account_class
  )
$$;

revoke all on function public.create_chart_account(uuid, text, text, public.account_class) from public, anon;
grant execute on function public.create_chart_account(uuid, text, text, public.account_class) to authenticated, service_role;

-- 4 -------------------------------------------------------------------------
-- Guard close_accounting_period against locking an unreconciled business.
create or replace function private.command_close_accounting_period(
  p_business_id uuid,
  p_period_start date,
  p_period_end date
)
returns uuid
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_id uuid;
  v_today date;
begin
  if not private.is_business_member(
    p_business_id,
    array['owner','admin','accountant']::public.business_role[]
  ) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;

  if p_period_start is null or p_period_end is null or p_period_end < p_period_start then
    raise exception 'Period end must be on or after period start' using errcode = '22023';
  end if;

  select (pg_catalog.now() at time zone coalesce(b.timezone, 'Asia/Aden'))::date
  into v_today
  from public.businesses b
  where b.id = p_business_id;

  if p_period_end >= coalesce(v_today, current_date) then
    raise exception 'Accounting period has not ended yet' using errcode = '22023';
  end if;

  if exists (
    select 1
    from public.accounting_reconciliation ar
    where ar.business_id = p_business_id
      and not ar.is_reconciled
  ) then
    raise exception 'Cannot close period while accounting reconciliation has discrepancies'
      using errcode = '55000';
  end if;

  if exists (
    select 1
    from public.accounting_periods
    where business_id = p_business_id
      and status = 'closed'
      and daterange(period_start, period_end, '[]') && daterange(p_period_start, p_period_end, '[]')
  ) then
    raise exception 'Accounting period overlaps a closed period' using errcode = '22023';
  end if;

  insert into public.accounting_periods(
    business_id, period_start, period_end, status, closed_by_user_id, closed_at
  )
  values(
    p_business_id, p_period_start, p_period_end, 'closed', (select auth.uid()), pg_catalog.now()
  )
  returning id into v_id;

  return v_id;
end;
$function$;

commit;
