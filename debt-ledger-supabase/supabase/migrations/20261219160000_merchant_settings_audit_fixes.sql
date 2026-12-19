-- High-severity fixes from the merchant settings audit (2026-12-19).
--
-- 1. close_accounting_period accepted a range reaching today or the future.
--    A closed period never reopens and every ledger insert checks it, so the
--    suggested "1st of the month to today" range blocked every new debt and
--    payment for good. Only days that have ended in the business's own
--    timezone can now be closed.
-- 2. Automatic due reminders quoted the debt's original amount whenever the
--    customer's total balance was positive, so a repaid debt was still
--    reminded at its full amount. service_debt_outstanding gives what is still
--    unpaid of one debt: payments settle the oldest debts first, so a debt is
--    open only for the part of the balance not taken by newer debits.
-- 3. The business-assets owner policies compared the folder of the business
--    *name* (storage.foldername(b.name)) instead of the object name, so an
--    owner who renamed the store to "<other-store-id>/x" could write into
--    another store's public folder. The staff policies already let owners and
--    admins write their own folder correctly, so the broken ones are dropped.

begin;

-- 1 -------------------------------------------------------------------------
create or replace function private.command_close_accounting_period(p_business_id uuid, p_period_start date, p_period_end date)
returns uuid
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_id uuid;
  v_today date;
begin
  if not private.is_business_member(p_business_id,array['owner','admin','accountant']::public.business_role[]) then
    raise exception 'Not authorized' using errcode='42501';
  end if;
  if p_period_start is null or p_period_end is null or p_period_end<p_period_start then
    raise exception 'Period end must be on or after period start' using errcode='22023';
  end if;
  select (pg_catalog.now() at time zone coalesce(b.timezone, 'Asia/Aden'))::date into v_today
  from public.businesses b where b.id = p_business_id;
  if p_period_end >= coalesce(v_today, current_date) then
    raise exception 'Accounting period has not ended yet' using errcode='22023';
  end if;
  if exists(select 1 from public.accounting_periods where business_id=p_business_id and status='closed' and daterange(period_start,period_end,'[]') && daterange(p_period_start,p_period_end,'[]')) then
    raise exception 'Accounting period overlaps a closed period' using errcode='22023';
  end if;
  insert into public.accounting_periods(business_id,period_start,period_end,status,closed_by_user_id,closed_at)
  values(p_business_id,p_period_start,p_period_end,'closed',(select auth.uid()),pg_catalog.now()) returning id into v_id;
  return v_id;
end;
$function$;

-- 2 -------------------------------------------------------------------------
create or replace function public.service_debt_outstanding(p_entry_id uuid)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  with e as (
    select le.id, le.business_customer_id, le.currency_code, le.amount,
           le.entry_type, le.direction, le.occurred_at, le.created_at,
           coalesce(les.is_reversed, false) as is_reversed,
           coalesce(les.dispute_status::text, 'none') as dispute_status
    from public.ledger_entries le
    left join public.ledger_entry_state les on les.entry_id = le.id
    where le.id = p_entry_id
  ),
  newer as (
    select coalesce(pg_catalog.sum(l.amount), 0) as amount
    from e
    join public.ledger_entries l
      on l.business_customer_id = e.business_customer_id
     and l.currency_code = e.currency_code
     and l.direction = 'debit'
     and l.entry_type <> 'reversal'
     and (l.occurred_at, l.created_at, l.id) > (e.occurred_at, e.created_at, e.id)
    left join public.ledger_entry_state ls on ls.entry_id = l.id
    where not coalesce(ls.is_reversed, false)
  )
  select case
    -- Reversed or still under dispute: nothing to remind about.
    when e.entry_type <> 'debt' or e.direction <> 'debit' or e.is_reversed
      or e.dispute_status = 'open' then 0::numeric
    else greatest(0::numeric, least(e.amount,
      coalesce((select bal.current_balance from public.business_customer_balances bal
                where bal.business_customer_id = e.business_customer_id
                  and bal.currency_code = e.currency_code), 0)
      - (select amount from newer)))
  end
  from e;
$$;
revoke all on function public.service_debt_outstanding(uuid) from public, anon, authenticated;
grant execute on function public.service_debt_outstanding(uuid) to service_role;

-- 3 -------------------------------------------------------------------------
drop policy if exists business_assets_owner_insert on storage.objects;
drop policy if exists business_assets_owner_update on storage.objects;

commit;
