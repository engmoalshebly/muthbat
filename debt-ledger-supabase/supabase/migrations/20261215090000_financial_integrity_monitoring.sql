-- Production readiness: scheduled financial integrity monitoring.
-- Existing guarantees (unchanged): deferred balanced-journal trigger, single
-- currency per journal, immutable ledger/journal rows, hourly AR-vs-GL check.
-- Added here:
--   1. Stored customer_currency_balances drift vs ledger_entries (was callable
--      via private.reconcile_customer_currency_balances but never scheduled).
--   2. Posted journals whose lines do not balance (defence in depth against
--      trigger bypass, e.g. session_replication_role=replica during restores).
--   3. Ledger entries with no posted journal (missing GL posting).
--   4. private.financial_integrity_status() for alerting/monitoring.
begin;

create or replace function private.run_financial_integrity_checks()
returns integer
language plpgsql
security definer
set search_path=''
as $$
declare v_total integer := 0; v_count integer;
begin
  -- 1. Stored balance drift.
  insert into private.dead_letter_jobs(job_type,source_id,error,payload)
  select 'balance_drift', r.business_customer_id::text||':'||r.currency_code,
         'Stored customer balance differs from the ledger',
         jsonb_build_object('currency_code',r.currency_code,'stored',r.stored,
           'computed',r.computed,'drift',r.drift,'detected_at',now())
    from private.reconcile_customer_currency_balances(null) r
  on conflict(job_type,source_id) do update
    set error=excluded.error,payload=excluded.payload,created_at=now(),resolved_at=null;
  get diagnostics v_count=row_count; v_total := v_total + v_count;

  update private.dead_letter_jobs d set resolved_at=now()
   where d.job_type='balance_drift' and d.resolved_at is null
     and not exists(select 1 from private.reconcile_customer_currency_balances(null) r
                     where d.source_id=r.business_customer_id::text||':'||r.currency_code);

  -- 2. Unbalanced posted journals.
  insert into private.dead_letter_jobs(job_type,source_id,error,payload)
  select 'journal_unbalanced', je.id::text,
         'Posted journal entry is not balanced',
         jsonb_build_object('business_id',je.business_id,'currency_code',je.currency_code,
           'debits',coalesce(sum(jel.debit_amount),0),'credits',coalesce(sum(jel.credit_amount),0),
           'line_count',count(jel.id),'detected_at',now())
    from public.journal_entries je
    left join public.journal_entry_lines jel on jel.journal_entry_id=je.id
   where je.status='posted'
   group by je.id
  having count(jel.id)<2 or coalesce(sum(jel.debit_amount),0)<>coalesce(sum(jel.credit_amount),0)
  on conflict(job_type,source_id) do update
    set error=excluded.error,payload=excluded.payload,created_at=now(),resolved_at=null;
  get diagnostics v_count=row_count; v_total := v_total + v_count;

  -- 3. Ledger entries never posted to the general ledger.
  insert into private.dead_letter_jobs(job_type,source_id,error,payload)
  select 'journal_missing', le.id::text,
         'Ledger entry has no posted journal entry',
         jsonb_build_object('business_id',le.business_id,'currency_code',le.currency_code,
           'amount',le.amount,'detected_at',now())
    from public.ledger_entries le
   where le.created_at < now() - interval '5 minutes'
     and not exists(select 1 from public.journal_entries je
                     where je.source_ledger_entry_id=le.id and je.status='posted')
  on conflict(job_type,source_id) do update
    set error=excluded.error,payload=excluded.payload,created_at=now(),resolved_at=null;
  get diagnostics v_count=row_count; v_total := v_total + v_count;

  update private.dead_letter_jobs d set resolved_at=now()
   where d.job_type='journal_missing' and d.resolved_at is null
     and exists(select 1 from public.journal_entries je
                 where je.source_ledger_entry_id::text=d.source_id and je.status='posted');

  return v_total;
end;
$$;

-- Single call for alerting (Edge cron / external monitor via service_role).
create or replace function private.financial_integrity_status()
returns table(check_type text, open_issues bigint, oldest_detected_at timestamptz)
language sql
stable
security definer
set search_path=''
as $$
  select t.job_type, count(d.id), min(d.created_at)
    from unnest(array['ar_reconciliation','balance_drift','journal_unbalanced','journal_missing']) t(job_type)
    left join private.dead_letter_jobs d on d.job_type=t.job_type and d.resolved_at is null
   group by t.job_type
$$;

revoke all on function private.run_financial_integrity_checks() from public,anon,authenticated;
revoke all on function private.financial_integrity_status() from public,anon,authenticated;
revoke all on function private.reconcile_customer_currency_balances(uuid) from public,anon,authenticated;
grant execute on function private.run_financial_integrity_checks() to service_role;
grant execute on function private.financial_integrity_status() to service_role;

do $$
declare v_job_id bigint;
begin
  select jobid into v_job_id from cron.job where jobname='muthbat-financial-integrity-hourly';
  if v_job_id is not null then perform cron.unschedule(v_job_id); end if;
  perform cron.schedule('muthbat-financial-integrity-hourly','15 * * * *','select private.run_financial_integrity_checks();');
end $$;

commit;
