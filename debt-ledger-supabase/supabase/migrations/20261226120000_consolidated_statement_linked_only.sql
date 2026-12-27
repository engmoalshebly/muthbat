-- A consolidated statement took every entry recorded against the customer's
-- identity, also from stores whose link they never accepted, refused or
-- blocked. The rest of the server shows a customer only linked accounts, and
-- now this does too. A single account's statement is unchanged.
begin;

create or replace function private.command_create_statement(
  p_scope public.statement_scope,
  p_business_customer_id uuid default null,
  p_period_from timestamptz default (now()-interval '30 days'),
  p_period_to timestamptz default now(),
  p_client_request_id uuid default null,
  p_currency_code varchar default null
)
returns uuid
language plpgsql
security definer
set search_path=''
as $$
declare
  v_customer uuid; v_business uuid; v_currency varchar(3); v_currency_count integer;
  v_accounts uuid[];
  v_opening numeric(20,4); v_debits numeric(20,4); v_credits numeric(20,4);
  v_statement uuid; v_code text; v_request_id uuid:=coalesce(p_client_request_id,gen_random_uuid());
begin
  perform pg_advisory_xact_lock(hashtextextended(v_request_id::text,0));
  select result_entity_id into v_statement from public.command_receipts
   where idempotency_key=v_request_id and command_type='create_statement';
  if found then return v_statement; end if;
  if p_period_to<=p_period_from then raise exception 'Statement period end must be after its start'; end if;

  if p_scope='business_customer' then
    if p_business_customer_id is null then raise exception 'Business customer is required'; end if;
    select customer_id,business_id into v_customer,v_business from public.business_customers where id=p_business_customer_id for update;
    if not found then raise exception 'Business customer not found'; end if;
    if not (private.is_business_member(v_business,array['owner','admin','accountant']::public.business_role[]) or private.can_customer_access_business_customer(p_business_customer_id)) then
      raise exception 'Not authorized' using errcode='42501';
    end if;
    v_accounts:=array[p_business_customer_id];
    select currency_code into v_currency from public.businesses where id=v_business;
    if p_currency_code is not null then
      if upper(trim(p_currency_code)) !~ '^[A-Z]{3}$' or not private.business_allows_currency(v_business,upper(trim(p_currency_code))) then
        raise exception 'Currency not allowed for this business' using errcode='22023';
      end if;
      v_currency:=upper(trim(p_currency_code));
    end if;
  else
    if p_business_customer_id is not null then raise exception 'Consolidated statements cannot include a business customer'; end if;
    v_customer:=private.current_customer_id();
    if v_customer is null then raise exception 'Only a registered customer can create a consolidated statement' using errcode='42501'; end if;
    -- Only stores whose link this customer accepted, as for a single account
    -- (private.can_customer_access_business_customer).
    select array_agg(linked.id) into v_accounts from (
      select id from public.business_customers
       where customer_id=v_customer and link_status='linked' order by id for update
    ) linked;
    if p_currency_code is null then
      select count(distinct currency_code),min(currency_code) into v_currency_count,v_currency from public.ledger_entries where customer_id=v_customer and business_customer_id=any(v_accounts);
      if v_currency is null then raise exception 'Customer has no entries in a linked account'; end if;
      if v_currency_count>1 then raise exception 'Consolidated statements require an explicit currency'; end if;
    else
      if upper(trim(p_currency_code)) !~ '^[A-Z]{3}$' then raise exception 'Invalid statement currency' using errcode='22023'; end if;
      v_currency:=upper(trim(p_currency_code));
      if not exists(select 1 from public.ledger_entries where customer_id=v_customer and business_customer_id=any(v_accounts) and currency_code=v_currency) then
        raise exception 'Customer has no entries in the requested currency';
      end if;
    end if;
  end if;

  select coalesce(sum(case when direction='debit' then amount else -amount end),0)::numeric(20,4) into v_opening
    from public.ledger_entries where customer_id=v_customer and business_customer_id=any(v_accounts)
      and currency_code=v_currency and occurred_at<p_period_from;
  select coalesce(sum(case when direction='debit' then amount else 0 end),0)::numeric(20,4),
         coalesce(sum(case when direction='credit' then amount else 0 end),0)::numeric(20,4) into v_debits,v_credits
    from public.ledger_entries where customer_id=v_customer and business_customer_id=any(v_accounts)
      and currency_code=v_currency and occurred_at>=p_period_from and occurred_at<p_period_to;

  loop
    v_code:='ST-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,12));
    begin
      insert into public.statements(scope,business_id,business_customer_id,customer_id,period_from,period_to,currency_code,opening_balance,total_debits,total_credits,closing_balance,verification_code,generated_by_user_id)
      values(p_scope,v_business,p_business_customer_id,v_customer,p_period_from,p_period_to,v_currency,v_opening,v_debits,v_credits,v_opening+v_debits-v_credits,v_code,(select auth.uid())) returning id into v_statement;
      exit;
    exception when unique_violation then null;
    end;
  end loop;
  insert into public.statement_items(statement_id,entry_id,item_order,occurred_at,description_snapshot,debit_amount,credit_amount,running_balance,confirmation_status)
  select v_statement,le.id,row_number() over(order by le.occurred_at,le.id),le.occurred_at,le.description,
    case when le.direction='debit' then le.amount else 0 end,case when le.direction='credit' then le.amount else 0 end,
    v_opening+sum(case when le.direction='debit' then le.amount else -le.amount end) over(order by le.occurred_at,le.id rows unbounded preceding),les.confirmation_status
    from public.ledger_entries le join public.ledger_entry_state les on les.entry_id=le.id
   where le.customer_id=v_customer and le.business_customer_id=any(v_accounts)
     and le.currency_code=v_currency and le.occurred_at>=p_period_from and le.occurred_at<p_period_to
   order by le.occurred_at,le.id;
  insert into public.command_receipts(idempotency_key,user_id,command_type,status,result_entity_id,result)
  values(v_request_id,(select auth.uid()),'create_statement','accepted',v_statement,jsonb_build_object('statement_id',v_statement,'verification_code',v_code,'currency_code',v_currency))
  on conflict(idempotency_key) do nothing;
  return v_statement;
end;
$$;

commit;
