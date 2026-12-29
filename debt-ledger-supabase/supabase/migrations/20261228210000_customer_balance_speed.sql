-- 20261228210000_customer_balance_speed.sql
-- business_customer_balances gathered the ledger of every store before it
-- looked at which customer was asked for: its entry list is used several times
-- inside the view, so the filter never reached the table. Each merchant sync,
-- each customer home and each reminder paid for all stores' entries.
--
-- The view now works out one customer at a time, over the index
-- idx_ledger_business_customer_time, so the cost follows the customers asked
-- for. Columns, types, values and visibility (security_invoker) are unchanged,
-- which is why "create or replace" is enough and the views and functions that
-- read it need no change.
--
-- An entry always carries the store and customer of its business_customers row
-- (checked by a trigger on insert), so both are taken from that row.
begin;

create or replace view public.business_customer_balances with (security_invoker=true) as
select bc.id business_customer_id,bc.business_id,bc.customer_id,bc.local_display_name,t.currency_code,
  t.current_balance,t.gross_overdue_debits,t.entry_count,t.last_entry_at
from public.business_customers bc
join public.businesses b on b.id=bc.business_id
cross join lateral (
  select e.currency_code,
    -- Operational balance must retain both sides of every reversal pair.
    sum(case when e.direction='debit' then e.amount else -e.amount end)::numeric(20,4) current_balance,
    -- Credits settle the oldest debts first; what is left of a late one is overdue.
    coalesce(sum(greatest(e.amount-greatest(e.available_credits-e.debit_before,0),0))
      filter (where e.is_invoice and e.due_date<current_date),0)::numeric(20,4) gross_overdue_debits,
    count(*) entry_count,max(e.occurred_at) last_entry_at
  from (
    select a.currency_code,a.direction,a.amount,a.due_date,a.occurred_at,a.is_invoice,
      coalesce(sum(a.amount) filter (where a.is_active and a.direction='credit')
        over (partition by a.currency_code),0) available_credits,
      coalesce(sum(a.amount) filter (where a.is_invoice)
        over (partition by a.currency_code order by a.occurred_at,a.id
          rows between unbounded preceding and 1 preceding),0) debit_before
    from (
      select x.*,x.is_active and x.direction='debit' and x.entry_type in ('debt','opening_balance') is_invoice
      from (
        -- A reversed entry and its technical reversal are neither a
        -- collectible debt nor a customer credit.
        select le.id,le.currency_code,le.direction,le.entry_type,le.amount,le.due_date,le.occurred_at,
          not coalesce(les.is_reversed,false) and le.entry_type<>'reversal' is_active
        from public.ledger_entries le
        left join public.ledger_entry_state les on les.entry_id=le.id
        where le.business_customer_id=bc.id
      ) x
    ) a
  ) e
  group by e.currency_code
  union all
  -- The store's own currency is always listed, even before the first entry.
  select b.currency_code,0::numeric(20,4),0::numeric(20,4),0::bigint,null::timestamptz
  where not exists (
    select 1 from public.ledger_entries le
    where le.business_customer_id=bc.id and le.currency_code=b.currency_code
  )
) t;

commit;
