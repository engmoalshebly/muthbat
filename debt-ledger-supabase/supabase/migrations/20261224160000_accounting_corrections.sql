-- Accounting corrections:
-- 1. Cash or a transfer lent to a customer was posted as sales. It now credits
--    the cash or bank account. Journals already posted stay as they are, and a
--    reversal still mirrors the lines of its original.
-- 2. Lowering a debt was refused while the customer stayed above the limit.
-- 3. An entry dated after the server's clock takes the time it arrived. It is
--    not refused: a phone with a wrong clock would lose real debts.

create or replace function private.command_create_ledger_entry(
  p_business_customer_id uuid,
  p_entry_type public.ledger_entry_type,
  p_amount numeric,
  p_description text,
  p_occurred_at timestamptz default now(),
  p_due_date date default null,
  p_external_reference text default null,
  p_client_request_id uuid default gen_random_uuid(),
  p_source_device_id uuid default null,
  p_category text default 'goods',
  p_payment_method text default 'cash',
  p_reference_number text default null,
  p_bank_or_agent_name text default null,
  p_attachment_url text default null,
  p_currency_code varchar default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_bc public.business_customers%rowtype;
  v_currency varchar(3);
  v_balance numeric(20,4);
  v_released numeric := 0;
  v_direction public.ledger_direction;
  v_id uuid;
  v_request_id uuid := coalesce(p_client_request_id, gen_random_uuid());
  v_allow_credit boolean;
  v_category public.ledger_entry_category;
  v_payment_method public.ledger_payment_method;
begin
  if p_entry_type not in ('opening_balance','debt','payment') then
    raise exception 'Use apply_customer_discount or reverse_ledger_entry for this entry type';
  end if;
  if p_category is null or p_category not in ('goods','service','cash','transfer','discount','other') then
    raise exception 'Invalid category: %', p_category using errcode='22023';
  end if;
  if p_payment_method is null or p_payment_method not in ('cash','bank_transfer','cheque','offset','discount','other') then
    raise exception 'Invalid payment method: %', p_payment_method using errcode='22023';
  end if;
  if p_amount is null or p_amount <= 0 then
    raise exception 'Amount must be positive';
  end if;
  if p_amount <> round(p_amount, 4) then
    raise exception 'Amount supports at most 4 decimal places';
  end if;
  if length(trim(coalesce(p_description,''))) < 2 then
    raise exception 'Description is required';
  end if;

  v_category := p_category::public.ledger_entry_category;
  v_payment_method := p_payment_method::public.ledger_payment_method;

  select * into v_bc
    from public.business_customers
   where id = p_business_customer_id
   for update;
  if not found or v_bc.is_archived then
    raise exception 'Business customer not found or archived';
  end if;
  if not private.is_business_member(v_bc.business_id, array['owner','admin','accountant','cashier']::public.business_role[]) then
    raise exception 'Not authorized' using errcode='42501';
  end if;

  select id into v_id
    from public.ledger_entries
   where business_id = v_bc.business_id and client_request_id = v_request_id;
  if v_id is not null then return v_id; end if;

  select currency_code into v_currency
    from public.businesses
   where id = v_bc.business_id and status = 'active';
  if v_currency is null then raise exception 'Business is not active'; end if;

  if p_currency_code is not null then
    if upper(trim(p_currency_code)) !~ '^[A-Z]{3}$' then
      raise exception 'Currency not allowed for this business' using errcode='22023';
    end if;
    v_currency := upper(trim(p_currency_code));
    if not private.business_allows_currency(v_bc.business_id, v_currency) then
      raise exception 'Currency not allowed for this business' using errcode='22023';
    end if;
  end if;

  select coalesce(sum(case when direction='debit' then amount else -amount end),0)
    into v_balance
    from public.ledger_entries
   where business_customer_id = p_business_customer_id
     and currency_code = v_currency;
  select allow_customer_credit_balance into v_allow_credit
    from public.business_accounting_settings
   where business_id = v_bc.business_id;
  if p_entry_type = 'payment' and p_amount > v_balance and not coalesce(v_allow_credit,true) then
    raise exception 'Payment exceeds current balance';
  end if;
  if v_bc.credit_limit is not null
     and p_entry_type in ('opening_balance','debt')
     and v_balance + p_amount > v_bc.credit_limit then
    -- An amendment or a dispute decision reverses the wrong amount first, in
    -- this same transaction. Putting back no more than that lends nothing new.
    select coalesce(sum(case when e.entry_type = 'reversal' and e.direction = 'credit' then e.amount
                             when e.entry_type in ('debt','opening_balance') and e.direction = 'debit' then -e.amount
                             else 0 end),0)
      into v_released
      from public.ledger_entries e
     where e.business_customer_id = p_business_customer_id
       and e.currency_code = v_currency
       and e.created_at = transaction_timestamp();
    if p_amount > v_released then
      raise exception 'Credit limit exceeded';
    end if;
  end if;

  v_direction := case when p_entry_type='payment' then 'credit'::public.ledger_direction else 'debit'::public.ledger_direction end;
  insert into public.ledger_entries(
    business_id,business_customer_id,customer_id,entry_type,direction,amount,currency_code,
    category,payment_method,reference_number,bank_or_agent_name,attachment_url,
    description,occurred_at,due_date,external_reference,client_request_id,source_device_id,created_by_user_id
  ) values (
    v_bc.business_id,v_bc.id,v_bc.customer_id,p_entry_type,v_direction,p_amount,v_currency,
    v_category,v_payment_method,nullif(trim(p_reference_number),''),nullif(trim(p_bank_or_agent_name),''),nullif(trim(p_attachment_url),''),
    left(trim(p_description),500),coalesce(p_occurred_at,now()),case when p_entry_type='debt' then p_due_date else null end,
    p_external_reference,v_request_id,p_source_device_id,(select auth.uid())
  ) returning id into v_id;

  insert into public.command_receipts(idempotency_key,user_id,device_id,command_type,status,result_entity_id,result)
  values(v_request_id,(select auth.uid()),p_source_device_id,'create_ledger_entry','accepted',v_id,
         jsonb_build_object('entry_id',v_id,'currency_code',v_currency))
  on conflict(idempotency_key) do nothing;
  return v_id;
end;
$$;

create or replace function private.post_ledger_entry_journal(p_ledger_entry_id uuid)
returns uuid language plpgsql security definer set search_path=''
as $$
declare
  v_entry public.ledger_entries%rowtype; v_journal uuid; v_original_journal uuid;
  v_settings public.business_accounting_settings%rowtype; v_cash_account uuid;
begin
  select * into v_entry from public.ledger_entries where id=p_ledger_entry_id;
  if not found then raise exception 'Ledger entry not found'; end if;
  select id into v_journal from public.journal_entries where source_ledger_entry_id=p_ledger_entry_id;
  if v_journal is not null then return v_journal; end if;
  perform private.assert_posting_period_open(v_entry.business_id,(v_entry.occurred_at at time zone (select timezone from public.businesses where id=v_entry.business_id))::date);
  select * into v_settings from public.business_accounting_settings where business_id=v_entry.business_id;
  if not found then raise exception 'Business accounting settings are not initialized'; end if;
  v_cash_account:=case when v_entry.payment_method in ('bank_transfer','cheque') then v_settings.bank_account_id else v_settings.cash_account_id end;
  insert into public.journal_entries(business_id,source_ledger_entry_id,source_type,source_reference,entry_date,description,posted_by_user_id)
  values(v_entry.business_id,v_entry.id,'ledger_entry',v_entry.external_reference,
    (v_entry.occurred_at at time zone (select timezone from public.businesses where id=v_entry.business_id))::date,
    left('Ledger entry '||v_entry.entry_type::text||': '||v_entry.description,500),v_entry.created_by_user_id)
  returning id into v_journal;
  if v_entry.entry_type='reversal' then
    select id into v_original_journal from public.journal_entries where source_ledger_entry_id=v_entry.reversal_of_entry_id;
    if v_original_journal is null then perform private.post_ledger_entry_journal(v_entry.reversal_of_entry_id); select id into v_original_journal from public.journal_entries where source_ledger_entry_id=v_entry.reversal_of_entry_id; end if;
    insert into public.journal_entry_lines(journal_entry_id,line_number,account_id,business_customer_id,description,debit_amount,credit_amount)
    select v_journal,row_number() over(order by line_number)::smallint,account_id,business_customer_id,'Reversal of ledger entry '||v_entry.reversal_of_entry_id::text,credit_amount,debit_amount
    from public.journal_entry_lines where journal_entry_id=v_original_journal order by line_number;
    return v_journal;
  end if;
  if v_entry.entry_type in ('opening_balance','debt') then
    insert into public.journal_entry_lines(journal_entry_id,line_number,account_id,business_customer_id,description,debit_amount)
    values(v_journal,1,v_settings.accounts_receivable_account_id,v_entry.business_customer_id,v_entry.description,v_entry.amount);
    insert into public.journal_entry_lines(journal_entry_id,line_number,account_id,business_customer_id,description,credit_amount)
    values(v_journal,2,case
      when v_entry.entry_type='opening_balance' then v_settings.opening_balance_equity_account_id
      -- Money handed or transferred to the customer leaves the cash or bank account; nothing was sold.
      when v_entry.category in ('cash','transfer') then v_cash_account
      else v_settings.sales_revenue_account_id end,v_entry.business_customer_id,v_entry.description,v_entry.amount);
  elsif v_entry.entry_type='payment' then
    insert into public.journal_entry_lines(journal_entry_id,line_number,account_id,business_customer_id,description,debit_amount)
    values(v_journal,1,v_cash_account,v_entry.business_customer_id,v_entry.description,v_entry.amount);
    insert into public.journal_entry_lines(journal_entry_id,line_number,account_id,business_customer_id,description,credit_amount)
    values(v_journal,2,v_settings.accounts_receivable_account_id,v_entry.business_customer_id,v_entry.description,v_entry.amount);
  elsif v_entry.entry_type='discount' then
    insert into public.journal_entry_lines(journal_entry_id,line_number,account_id,business_customer_id,description,debit_amount)
    values(v_journal,1,v_settings.sales_discount_account_id,v_entry.business_customer_id,v_entry.description,v_entry.amount);
    insert into public.journal_entry_lines(journal_entry_id,line_number,account_id,business_customer_id,description,credit_amount)
    values(v_journal,2,v_settings.accounts_receivable_account_id,v_entry.business_customer_id,v_entry.description,v_entry.amount);
  else raise exception 'Unsupported ledger entry type %',v_entry.entry_type;
  end if;
  return v_journal;
end;
$$;

create function private.cap_ledger_entry_time()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.occurred_at > now() then
    new.occurred_at := now();
  end if;
  return new;
end;
$$;
revoke all on function private.cap_ledger_entry_time() from public, anon, authenticated;
create trigger trg_cap_ledger_entry_time before insert on public.ledger_entries
  for each row execute function private.cap_ledger_entry_time();
