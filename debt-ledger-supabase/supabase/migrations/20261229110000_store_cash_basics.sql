-- Store expenses, daily basics: who was paid, who recorded it, a receipt, and
-- correcting an entry. A posted journal is still never changed: an amendment
-- reverses the entry and posts its replacement in one transaction.
begin;

alter table public.store_cash_entries
  add column payee text check (char_length(payee) <= 80),
  -- The name as it was when recorded, so it outlives the membership.
  add column created_by_name text,
  -- On a replacement: the entry it corrects, which can be corrected only once.
  add column replaces_entry_id uuid references public.store_cash_entries(id) on delete restrict,
  -- A photo was attached; the file itself arrives after the entry.
  add column has_receipt boolean not null default false,
  add column receipt_file_id uuid references public.files(id) on delete restrict,
  add column amend_reason text check (char_length(amend_reason) <= 300);
create unique index uq_store_cash_entries_replaces on public.store_cash_entries(replaces_entry_id) where replaces_entry_id is not null;
create index idx_store_cash_entries_receipt on public.store_cash_entries(receipt_file_id) where receipt_file_id is not null;

-- The name the owner knows them by, as in store_team, else their own.
create function private.store_member_name(p_business_id uuid, p_user_id uuid)
returns text
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select i.invited_name from public.business_member_invites i
      where i.business_id = p_business_id and i.target_user_id = p_user_id and i.status = 'accepted'
      order by i.responded_at desc limit 1),
    (select p.display_name from public.profiles p where p.id = p_user_id));
$$;
revoke all on function private.store_member_name(uuid, uuid) from public, anon, authenticated;

update public.store_cash_entries set created_by_name = private.store_member_name(business_id, created_by_user_id);

-- Checks an entry, posts its journal and stores it. The callers decide who may.
create function private.post_store_cash_entry(
  p_business_id uuid, p_kind text, p_category text, p_amount numeric, p_currency_code text,
  p_payment_method text, p_note text, p_entry_date date, p_client_request_id uuid, p_payee text,
  p_created_by_user_id uuid, p_created_by_name text, p_has_receipt boolean, p_receipt_file_id uuid,
  p_replaces_entry_id uuid, p_amend_reason text
) returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_settings public.business_accounting_settings%rowtype;
  v_currency text := pg_catalog.upper(pg_catalog.btrim(coalesce(p_currency_code, '')));
  v_note text := nullif(pg_catalog.btrim(coalesce(p_note, '')), '');
  v_today date;
  v_money uuid; v_other uuid; v_journal uuid; v_id uuid;
begin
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
    currency_code, payment_method, note, entry_date, created_by_user_id, journal_entry_id,
    payee, created_by_name, has_receipt, receipt_file_id, replaces_entry_id, amend_reason)
  values (p_business_id, p_client_request_id, p_kind, p_category, p_amount,
    v_currency, p_payment_method, v_note, p_entry_date, p_created_by_user_id, v_journal,
    nullif(pg_catalog.btrim(coalesce(p_payee, '')), ''), p_created_by_name, p_has_receipt, p_receipt_file_id,
    p_replaces_entry_id, p_amend_reason)
  returning id into v_id;
  return v_id;
end;
$$;

-- Cancels a live entry its caller has locked, by a reversing journal.
create function private.reverse_store_cash_entry(p_entry public.store_cash_entries, p_reason text)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_reason text := nullif(pg_catalog.btrim(coalesce(p_reason, '')), '');
  v_date date;
  v_journal uuid;
begin
  -- Cancelled on its own day, or today when that day's books are closed.
  v_date := p_entry.entry_date;
  if exists (select 1 from public.accounting_periods
              where business_id = p_entry.business_id and status = 'closed'
                and v_date between period_start and period_end) then
    select (pg_catalog.now() at time zone b.timezone)::date into v_date
      from public.businesses b where b.id = p_entry.business_id;
    perform private.assert_posting_period_open(p_entry.business_id, v_date);
  end if;
  insert into public.journal_entries(business_id, source_type, source_reference, entry_date,
    description, posted_by_user_id, currency_code, reversal_of_journal_entry_id)
  values (p_entry.business_id, 'cash_entry', p_entry.client_request_id::text, v_date,
    left('إلغاء ' || case when p_entry.kind = 'expense' then 'مصروف' else 'دخل نقدي' end || coalesce(': ' || v_reason, ''), 500),
    v_user, p_entry.currency_code, p_entry.journal_entry_id)
  returning id into v_journal;
  insert into public.journal_entry_lines(journal_entry_id, line_number, account_id, description, debit_amount, credit_amount)
  select v_journal, line_number, account_id, v_reason, credit_amount, debit_amount
    from public.journal_entry_lines where journal_entry_id = p_entry.journal_entry_id order by line_number;
  update public.store_cash_entries
     set voided_at = pg_catalog.now(), voided_by_user_id = v_user,
         void_reason = left(v_reason, 300), void_journal_entry_id = v_journal
   where id = p_entry.id;
end;
$$;
revoke all on function private.post_store_cash_entry(uuid,text,text,numeric,text,text,text,date,uuid,text,uuid,text,boolean,uuid,uuid,text) from public, anon, authenticated;
revoke all on function private.reverse_store_cash_entry(public.store_cash_entries,text) from public, anon, authenticated;

-- One function, not two: the released app's nine named arguments still fit it.
drop function public.record_store_cash_entry(uuid,text,text,numeric,text,text,text,date,uuid);
create function public.record_store_cash_entry(
  p_business_id uuid, p_kind text, p_category text, p_amount numeric, p_currency_code text,
  p_payment_method text, p_note text, p_entry_date date, p_client_request_id uuid,
  p_payee text default null, p_has_receipt boolean default false
) returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_user uuid := (select auth.uid());
  v_existing public.store_cash_entries%rowtype;
  v_currency text := pg_catalog.upper(pg_catalog.btrim(coalesce(p_currency_code, '')));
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

  return private.post_store_cash_entry(p_business_id, p_kind, p_category, p_amount, p_currency_code,
    p_payment_method, p_note, p_entry_date, p_client_request_id, p_payee,
    v_user, private.store_member_name(p_business_id, v_user), coalesce(p_has_receipt, false), null, null, null);
end;
$$;

create or replace function public.void_store_cash_entry(
  p_business_id uuid, p_client_request_id uuid, p_reason text default null
) returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_entry public.store_cash_entries%rowtype;
begin
  if not private.is_business_member(p_business_id, array['owner','admin','accountant']::public.business_role[]) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  select * into v_entry from public.store_cash_entries
   where business_id = p_business_id and client_request_id = p_client_request_id for update;
  if not found then raise exception 'Entry not found' using errcode = 'P0002'; end if;
  if v_entry.voided_at is not null then return v_entry.id; end if;
  perform private.reverse_store_cash_entry(v_entry, p_reason);
  return v_entry.id;
end;
$$;

-- Corrects an entry: cancels it and records its replacement, both or neither.
-- The replacement still belongs to whoever recorded the original.
create function public.amend_store_cash_entry(
  p_business_id uuid, p_client_request_id uuid, p_new_client_request_id uuid, p_category text,
  p_amount numeric, p_currency_code text, p_payment_method text, p_note text, p_payee text,
  p_entry_date date, p_receipt text, p_reason text default null
) returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_entry public.store_cash_entries%rowtype;
  v_existing public.store_cash_entries%rowtype;
begin
  if not private.is_business_member(p_business_id, array['owner','admin','accountant']::public.business_role[]) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  if p_client_request_id is null or p_new_client_request_id is null then
    raise exception 'Request id is required' using errcode = '22023';
  end if;
  if p_receipt is null or p_receipt not in ('keep', 'replace', 'none') then
    raise exception 'Invalid receipt choice' using errcode = '22023';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('cash-entry:' || p_new_client_request_id::text, 0));
  select * into v_entry from public.store_cash_entries
   where business_id = p_business_id and client_request_id = p_client_request_id for update;
  if not found then raise exception 'Entry not found' using errcode = 'P0002'; end if;

  -- Sent again after its reply was lost: by now the original is cancelled.
  select * into v_existing from public.store_cash_entries
   where business_id = p_business_id and client_request_id = p_new_client_request_id;
  if found then
    if v_existing.replaces_entry_id is distinct from v_entry.id or v_existing.amount is distinct from p_amount
       or v_existing.currency_code <> pg_catalog.upper(pg_catalog.btrim(coalesce(p_currency_code, ''))) then
      raise exception 'Request id was used for another entry' using errcode = '22023';
    end if;
    return v_existing.id;
  end if;
  -- Not 40001: that code asks the caller to try again, and this never changes.
  if v_entry.voided_at is not null then
    raise exception 'Entry is already cancelled';
  end if;

  perform private.reverse_store_cash_entry(v_entry, p_reason);
  return private.post_store_cash_entry(p_business_id, v_entry.kind, p_category, p_amount, p_currency_code,
    p_payment_method, p_note, p_entry_date, p_new_client_request_id, p_payee,
    v_entry.created_by_user_id, v_entry.created_by_name,
    case p_receipt when 'keep' then v_entry.has_receipt else p_receipt = 'replace' end,
    case when p_receipt = 'keep' then v_entry.receipt_file_id end,
    v_entry.id, left(nullif(pg_catalog.btrim(coalesce(p_reason, '')), ''), 300));
end;
$$;

-- A receipt that will never arrive is no longer waited for. One that did
-- arrive stays: only an amendment replaces or drops it. A cancelled entry is
-- left as it was.
create function public.clear_store_cash_receipt(p_business_id uuid, p_client_request_id uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_creator uuid;
begin
  if not private.is_business_member(p_business_id, array['owner','admin','accountant','cashier']::public.business_role[]) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  select created_by_user_id into v_creator from public.store_cash_entries
   where business_id = p_business_id and client_request_id = p_client_request_id;
  if not found then raise exception 'Entry not found' using errcode = 'P0002'; end if;
  if v_creator <> (select auth.uid())
     and not private.is_business_member(p_business_id, array['owner','admin','accountant']::public.business_role[]) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  update public.store_cash_entries set has_receipt = false
   where business_id = p_business_id and client_request_id = p_client_request_id
     and has_receipt and receipt_file_id is null and voided_at is null;
end;
$$;

revoke all on function public.record_store_cash_entry(uuid,text,text,numeric,text,text,text,date,uuid,text,boolean) from public, anon, authenticated;
revoke all on function public.amend_store_cash_entry(uuid,uuid,uuid,text,numeric,text,text,text,text,date,text,text) from public, anon, authenticated;
revoke all on function public.clear_store_cash_receipt(uuid,uuid) from public, anon, authenticated;
grant execute on function public.record_store_cash_entry(uuid,text,text,numeric,text,text,text,date,uuid,text,boolean) to authenticated;
grant execute on function public.amend_store_cash_entry(uuid,uuid,uuid,text,numeric,text,text,text,text,date,text,text) to authenticated;
grant execute on function public.clear_store_cash_receipt(uuid,uuid) to authenticated;

alter table public.upload_sessions drop constraint if exists upload_sessions_entity_type_check;
alter table public.upload_sessions add constraint upload_sessions_entity_type_check
  check (entity_type in ('ledger_entry','dispute_message','payment_notice','store_cash_entry'));

-- A receipt is read by whoever may read its entry. The first question is asked
-- past row security: a cashier cannot see another's entry, and must not take
-- its receipt for an ordinary file of the store. The path, which the server
-- chooses, marks a receipt from the moment it is saved: until it is linked to
-- its entry, nobody reads it.
create function private.is_store_cash_receipt(p_file_id uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.store_cash_entries where receipt_file_id = p_file_id);
$$;
revoke all on function private.is_store_cash_receipt(uuid) from public, anon;
grant execute on function private.is_store_cash_receipt(uuid) to authenticated;

alter policy files_select_allowed on public.files
  using ((((business_id is not null) and business_id = any (array(select private.my_business_ids()))) or ((customer_id is not null) and customer_id = any (array(select private.my_customer_ids()))))
    and ((not starts_with(files.object_path, 'store_cash_entry/') and not private.is_store_cash_receipt(files.id))
      or exists (select 1 from public.store_cash_entries e where e.receipt_file_id = files.id)));

alter policy ledger_documents_authorized_select on storage.objects
using (
  bucket_id='ledger-documents'
  and exists (
    select 1 from public.files f
    where f.bucket_id=storage.objects.bucket_id
      and f.object_path=storage.objects.name
      and (
        (f.business_id is not null and private.is_business_member(f.business_id,null))
        or (f.customer_id is not null and private.is_customer_owner(f.customer_id))
      )
      and ((not starts_with(f.object_path, 'store_cash_entry/') and not private.is_store_cash_receipt(f.id))
        or exists (select 1 from public.store_cash_entries e where e.receipt_file_id = f.id))
  )
);

commit;
