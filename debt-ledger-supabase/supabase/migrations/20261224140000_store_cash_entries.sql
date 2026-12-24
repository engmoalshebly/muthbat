-- Expenses and cash income of a store, posted to its books.
-- An entry is never edited or deleted: it is voided by a reversing journal.
begin;

create table public.store_cash_entries (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete restrict,
  client_request_id uuid not null,
  kind text not null check (kind in ('expense', 'income')),
  category text not null,
  amount numeric(20,4) not null check (amount > 0),
  currency_code varchar(3) not null check (currency_code ~ '^[A-Z]{3}$'),
  payment_method text not null check (payment_method in ('cash', 'bank_transfer')),
  note text check (char_length(note) <= 300),
  entry_date date not null,
  created_by_user_id uuid not null references auth.users(id) on delete restrict,
  journal_entry_id uuid not null references public.journal_entries(id) on delete restrict,
  void_journal_entry_id uuid references public.journal_entries(id) on delete restrict,
  voided_at timestamptz,
  voided_by_user_id uuid references auth.users(id) on delete restrict,
  void_reason text check (char_length(void_reason) <= 300),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (business_id, client_request_id),
  constraint store_cash_entries_category_check check (
    (kind = 'expense' and category in ('goods','rent','salaries','utilities','transport','maintenance','marketing','fees','other'))
    or (kind = 'income' and category in ('sales','service','other'))),
  constraint store_cash_entries_void_check check (
    (voided_at is null) = (void_journal_entry_id is null)
    and (voided_at is null) = (voided_by_user_id is null))
);
create index idx_store_cash_entries_changes on public.store_cash_entries(business_id, updated_at, id);
create index idx_store_cash_entries_creator on public.store_cash_entries(created_by_user_id);
create index idx_store_cash_entries_journal on public.store_cash_entries(journal_entry_id);
create index idx_store_cash_entries_void_journal on public.store_cash_entries(void_journal_entry_id) where void_journal_entry_id is not null;
create trigger trg_store_cash_entries_updated_at before update on public.store_cash_entries
for each row execute function private.set_updated_at();
create trigger trg_store_cash_entries_scale before insert on public.store_cash_entries
for each row execute function private.assert_currency_amount_scale();

alter table public.store_cash_entries enable row level security;
revoke all on public.store_cash_entries from public, anon, authenticated;
grant select on public.store_cash_entries to authenticated;
grant all on public.store_cash_entries to service_role;
-- What a store earns and spends is for those who keep its books. A cashier
-- sees only what they recorded.
create policy store_cash_entries_select on public.store_cash_entries for select to authenticated
using (
  business_id = any (array(select private.my_business_ids(array['owner','admin','accountant']::public.business_role[])))
  or (created_by_user_id = (select auth.uid())
      and business_id = any (array(select private.my_business_ids(array['cashier']::public.business_role[]))))
);

-- Journals now carry expenses too, so they follow the same rule.
drop policy if exists journal_entries_select_member on public.journal_entries;
create policy journal_entries_select_member on public.journal_entries for select to authenticated
using (business_id = any (array(select private.my_business_ids(array['owner','admin','accountant']::public.business_role[]))));
drop policy if exists journal_lines_select_member on public.journal_entry_lines;
create policy journal_lines_select_member on public.journal_entry_lines for select to authenticated
using (exists (
  select 1 from public.journal_entries je
   where je.id = journal_entry_lines.journal_entry_id
     and je.business_id = any (array(select private.my_business_ids(array['owner','admin','accountant']::public.business_role[])))));

alter table public.journal_entries drop constraint journal_entries_source_type_check;
alter table public.journal_entries add constraint journal_entries_source_type_check
  check (source_type in ('ledger_entry', 'manual_adjustment', 'cash_entry'));
alter table public.journal_entries drop constraint journal_entries_check;
alter table public.journal_entries add constraint journal_entries_check
  check ((source_type = 'ledger_entry') = (source_ledger_entry_id is not null));

alter table public.business_accounting_settings
  add column purchases_account_id uuid references public.chart_of_accounts(id) on delete restrict,
  add column operating_expense_account_id uuid references public.chart_of_accounts(id) on delete restrict;

-- The store's own expense account, made the first time it is needed. A store
-- that already opened this code as an expense account keeps using its own.
create function private.store_expense_account(p_business_id uuid, p_goods boolean)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_settings public.business_accounting_settings%rowtype;
  v_account uuid;
  v_code integer := case when p_goods then 5000 else 5200 end;
begin
  select * into v_settings from public.business_accounting_settings
   where business_id = p_business_id for update;
  if not found then raise exception 'Business accounting settings are not initialized'; end if;
  v_account := case when p_goods then v_settings.purchases_account_id else v_settings.operating_expense_account_id end;
  if v_account is not null and exists (
    select 1 from public.chart_of_accounts where id = v_account and status = 'active') then
    return v_account;
  end if;
  select id into v_account from public.chart_of_accounts
   where business_id = p_business_id and account_code = v_code::text
     and account_class = 'expense' and status = 'active';
  if v_account is null then
    while exists (select 1 from public.chart_of_accounts
                   where business_id = p_business_id and account_code = v_code::text) loop
      v_code := v_code + 1;
    end loop;
    insert into public.chart_of_accounts(business_id, account_code, account_name, account_class,
      normal_balance, is_control_account, allows_manual_posting)
    values (p_business_id, v_code::text,
      case when p_goods then 'مشتريات البضاعة' else 'مصروفات تشغيلية' end,
      'expense', 'debit', false, true)
    returning id into v_account;
  end if;
  update public.business_accounting_settings
     set purchases_account_id = case when p_goods then v_account else purchases_account_id end,
         operating_expense_account_id = case when p_goods then operating_expense_account_id else v_account end
   where business_id = p_business_id;
  return v_account;
end;
$$;
revoke all on function private.store_expense_account(uuid, boolean) from public, anon, authenticated;

create function public.record_store_cash_entry(
  p_business_id uuid, p_kind text, p_category text, p_amount numeric, p_currency_code text,
  p_payment_method text, p_note text, p_entry_date date, p_client_request_id uuid
) returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_existing public.store_cash_entries%rowtype;
  v_settings public.business_accounting_settings%rowtype;
  v_currency text := pg_catalog.upper(pg_catalog.btrim(coalesce(p_currency_code, '')));
  v_note text := nullif(pg_catalog.btrim(coalesce(p_note, '')), '');
  v_today date;
  v_money uuid; v_other uuid; v_journal uuid; v_id uuid;
begin
  if not private.is_business_member(p_business_id, array['owner','admin','accountant','cashier']::public.business_role[]) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  if p_client_request_id is null then raise exception 'Request id is required' using errcode = '22023'; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('cash-entry:' || p_client_request_id::text, 0));
  select * into v_existing from public.store_cash_entries
   where business_id = p_business_id and client_request_id = p_client_request_id;
  if found then
    if v_existing.created_by_user_id <> v_user or v_existing.kind <> p_kind
       or v_existing.amount <> p_amount or v_existing.currency_code <> v_currency then
      raise exception 'Request id was used for another entry' using errcode = '22023';
    end if;
    return v_existing.id;
  end if;

  if p_kind is null or p_kind not in ('expense', 'income') or p_category is null then
    raise exception 'Invalid entry kind' using errcode = '22023';
  end if;
  if p_amount is null or p_amount <= 0 then
    raise exception 'Amount must be positive' using errcode = '22023';
  end if;
  if p_payment_method is null or p_payment_method not in ('cash', 'bank_transfer') then
    raise exception 'Invalid payment method' using errcode = '22023';
  end if;
  if not private.business_allows_currency(p_business_id, v_currency) then
    raise exception 'Currency not allowed for this business' using errcode = '22023';
  end if;
  select (pg_catalog.now() at time zone b.timezone)::date into v_today
    from public.businesses b where b.id = p_business_id;
  -- A phone ahead of the store's time zone may already be on tomorrow.
  if p_entry_date is null or p_entry_date > v_today + 1 or p_entry_date < v_today - 1100 then
    raise exception 'Entry date is out of range' using errcode = '22023';
  end if;
  perform private.assert_posting_period_open(p_business_id, p_entry_date);

  select * into v_settings from public.business_accounting_settings where business_id = p_business_id;
  if not found then raise exception 'Business accounting settings are not initialized'; end if;
  v_money := case when p_payment_method = 'bank_transfer'
                  then coalesce(v_settings.bank_account_id, v_settings.cash_account_id)
                  else v_settings.cash_account_id end;
  v_other := case when p_kind = 'income' then v_settings.sales_revenue_account_id
                  else private.store_expense_account(p_business_id, p_category = 'goods') end;

  insert into public.journal_entries(business_id, source_type, source_reference, entry_date,
    description, posted_by_user_id, currency_code)
  values (p_business_id, 'cash_entry', p_client_request_id::text, p_entry_date,
    left(case when p_kind = 'expense' then 'مصروف' else 'دخل نقدي' end || coalesce(': ' || v_note, ''), 500),
    v_user, v_currency)
  returning id into v_journal;
  insert into public.journal_entry_lines(journal_entry_id, line_number, account_id, description, debit_amount, credit_amount)
  values
    (v_journal, 1, case when p_kind = 'expense' then v_other else v_money end, v_note, p_amount, 0),
    (v_journal, 2, case when p_kind = 'expense' then v_money else v_other end, v_note, 0, p_amount);

  insert into public.store_cash_entries(business_id, client_request_id, kind, category, amount,
    currency_code, payment_method, note, entry_date, created_by_user_id, journal_entry_id)
  values (p_business_id, p_client_request_id, p_kind, p_category, p_amount,
    v_currency, p_payment_method, v_note, p_entry_date, v_user, v_journal)
  returning id into v_id;
  return v_id;
end;
$$;

create function public.void_store_cash_entry(
  p_business_id uuid, p_client_request_id uuid, p_reason text default null
) returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_entry public.store_cash_entries%rowtype;
  v_reason text := nullif(pg_catalog.btrim(coalesce(p_reason, '')), '');
  v_date date;
  v_journal uuid;
begin
  if not private.is_business_member(p_business_id, array['owner','admin','accountant']::public.business_role[]) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  select * into v_entry from public.store_cash_entries
   where business_id = p_business_id and client_request_id = p_client_request_id for update;
  if not found then raise exception 'Entry not found' using errcode = 'P0002'; end if;
  if v_entry.voided_at is not null then return v_entry.id; end if;

  -- Cancelled on its own day, or today when that day's books are closed.
  v_date := v_entry.entry_date;
  if exists (select 1 from public.accounting_periods
              where business_id = p_business_id and status = 'closed'
                and v_date between period_start and period_end) then
    select (pg_catalog.now() at time zone b.timezone)::date into v_date
      from public.businesses b where b.id = p_business_id;
    perform private.assert_posting_period_open(p_business_id, v_date);
  end if;
  insert into public.journal_entries(business_id, source_type, source_reference, entry_date,
    description, posted_by_user_id, currency_code, reversal_of_journal_entry_id)
  values (p_business_id, 'cash_entry', p_client_request_id::text, v_date,
    left('إلغاء ' || case when v_entry.kind = 'expense' then 'مصروف' else 'دخل نقدي' end || coalesce(': ' || v_reason, ''), 500),
    v_user, v_entry.currency_code, v_entry.journal_entry_id)
  returning id into v_journal;
  insert into public.journal_entry_lines(journal_entry_id, line_number, account_id, description, debit_amount, credit_amount)
  select v_journal, line_number, account_id, v_reason, credit_amount, debit_amount
    from public.journal_entry_lines where journal_entry_id = v_entry.journal_entry_id order by line_number;
  update public.store_cash_entries
     set voided_at = pg_catalog.now(), voided_by_user_id = v_user,
         void_reason = left(v_reason, 300), void_journal_entry_id = v_journal
   where id = v_entry.id;
  return v_entry.id;
end;
$$;

revoke all on function public.record_store_cash_entry(uuid,text,text,numeric,text,text,text,date,uuid) from public, anon, authenticated;
revoke all on function public.void_store_cash_entry(uuid,uuid,text) from public, anon, authenticated;
grant execute on function public.record_store_cash_entry(uuid,text,text,numeric,text,text,text,date,uuid) to authenticated;
grant execute on function public.void_store_cash_entry(uuid,uuid,text) to authenticated;

commit;
