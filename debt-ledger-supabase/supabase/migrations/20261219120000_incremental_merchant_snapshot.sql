-- 20261219120000_incremental_merchant_snapshot.sql
-- The merchant sync snapshot already sends only entries and entry states the
-- device has not acknowledged, but it sent every customer and every currency
-- balance of the business on every pull. A device can now ask for changes
-- only (p_changes_only = true): customers and balances whose content matches
-- what this device last acknowledged are left out.
--
-- * Acknowledgments are recorded per device when it releases a snapshot it
--   applied, exactly like entry acknowledgments, and are discarded together
--   with them when the device's cache does not match the last snapshot it
--   released (new install, restored backup, lost release).
-- * The result says whether the customer and balance set is complete
--   ('complete'), so the device only treats a missing balance as zero when it
--   received all of them.
-- * Callers that do not pass p_changes_only (older app versions) keep
--   receiving the complete set.
-- * Balance rows are never deleted (see trg_ccb_no_manual_mutation), so a
--   changes-only snapshot needs no deletion markers.
begin;

create table private.merchant_sync_row_acks(
  user_id uuid not null,
  device_id uuid not null,
  business_id uuid not null,
  kind text not null check (kind in ('customer','balance')),
  entity_id text not null,
  signature text not null,
  primary key(user_id,device_id,business_id,kind,entity_id),
  -- Removing the device record (account deletion, reset) removes its acks.
  foreign key(user_id,device_id,business_id)
    references private.merchant_sync_devices(user_id,device_id,business_id)
    on delete cascade
);
alter table private.merchant_sync_row_acks enable row level security;
revoke all on private.merchant_sync_row_acks from public,anon,authenticated,service_role;

drop function public.begin_merchant_sync_snapshot(uuid,timestamptz,uuid[],uuid,uuid);

create function public.begin_merchant_sync_snapshot(
  p_business_id uuid,
  p_cursor timestamptz default null,
  p_pending_requests uuid[] default '{}',
  p_device_id uuid default null,
  p_previous_snapshot_id uuid default null,
  p_changes_only boolean default false
)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_id uuid; v_count bigint; v_previous uuid; v_reset boolean;
begin
  if auth.uid() is null or not private.is_business_member(p_business_id,null) then
    raise exception 'Not authorized' using errcode='42501';
  end if;
  if cardinality(p_pending_requests)>10000 then raise exception 'Too many pending requests' using errcode='22023'; end if;
  if p_device_id is null then raise exception 'Device required' using errcode='22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text||p_device_id::text||p_business_id::text,0));
  select last_snapshot_id into v_previous from private.merchant_sync_devices
    where user_id=auth.uid() and device_id=p_device_id and business_id=p_business_id;
  v_reset := v_previous is distinct from p_previous_snapshot_id or p_previous_snapshot_id is null;
  if v_reset then
    -- An older/restored local cache cannot inherit newer delivery acknowledgments.
    delete from private.merchant_sync_entry_acks where user_id=auth.uid() and device_id=p_device_id and business_id=p_business_id;
    delete from private.merchant_sync_row_acks where user_id=auth.uid() and device_id=p_device_id and business_id=p_business_id;
  end if;
  -- Expired snapshots are disposable copies, scoped to this authenticated user.
  delete from private.merchant_sync_snapshots where user_id=auth.uid() and created_at<now()-interval '1 hour';
  insert into private.merchant_sync_snapshots(user_id,business_id,device_id) values(auth.uid(),p_business_id,p_device_id) returning id into v_id;
  -- One statement means every entity and balance uses the SAME MVCC snapshot.
  insert into private.merchant_sync_snapshot_items(snapshot_id,ordinal,kind,payload)
  with entry_projection as (
    select e.id,e.client_request_id,to_jsonb(e)||jsonb_build_object(
      'confirmation_status',s.confirmation_status,'dispute_status',s.dispute_status,
      'is_reversed',s.is_reversed,'reversal_entry_id',s.reversal_entry_id,'local_category_label',labels.label) payload
    from public.ledger_entries e join public.ledger_entry_state s on s.entry_id=e.id
    left join public.local_import_entry_categories labels on labels.entry_id=e.id
    where e.business_id=p_business_id
  ), customer_projection as (
    select b.id::text entity_id,to_jsonb(b)||jsonb_build_object(
      'current_balance',coalesce(v.current_balance,0),'overdue_balance',coalesce(v.gross_overdue_debits,0)) payload
      from public.business_customers b join public.businesses business on business.id=b.business_id
      left join public.business_customer_balances v on v.business_customer_id=b.id and v.currency_code=business.currency_code
      where b.business_id=p_business_id
  ), balance_projection as (
    select b.business_customer_id::text||':'||b.currency_code entity_id,to_jsonb(b) payload
      from public.customer_currency_balances b where b.business_id=p_business_id
  )
  select v_id,row_number() over(order by kind,entity_id),kind,payload from (
    select 'customer'::text kind,c.entity_id,c.payload from customer_projection c
      where not p_changes_only or not exists(select 1 from private.merchant_sync_row_acks a
        where a.user_id=auth.uid() and a.device_id=p_device_id and a.business_id=p_business_id
          and a.kind='customer' and a.entity_id=c.entity_id and a.signature=md5(c.payload::text))
    union all
    select 'entry',e.id::text,e.payload from entry_projection e
      where (
        not exists(select 1 from private.merchant_sync_entry_acks a where a.user_id=auth.uid()
          and a.device_id=p_device_id and a.business_id=p_business_id and a.entry_id=e.id
          and a.entry_signature=md5(e.payload::text))
        or e.client_request_id=any(p_pending_requests))
    union all
    select 'state',s.entry_id::text,to_jsonb(s) from public.ledger_entry_state s
      join public.ledger_entries e on e.id=s.entry_id where e.business_id=p_business_id
      and not exists(select 1 from private.merchant_sync_entry_acks a where a.user_id=auth.uid()
        and a.device_id=p_device_id and a.business_id=p_business_id and a.entry_id=s.entry_id
        and a.state_signature=md5(to_jsonb(s)::text))
    union all
    select 'balance',bp.entity_id,bp.payload from balance_projection bp
      where not p_changes_only or not exists(select 1 from private.merchant_sync_row_acks a
        where a.user_id=auth.uid() and a.device_id=p_device_id and a.business_id=p_business_id
          and a.kind='balance' and a.entity_id=bp.entity_id and a.signature=md5(bp.payload::text))
  ) entities;
  get diagnostics v_count=row_count;
  return jsonb_build_object(
    'snapshot_id',v_id,
    'item_count',v_count,
    -- With acknowledgments discarded, nothing was filtered out.
    'complete',(not p_changes_only) or v_reset);
end $$;

revoke all on function public.begin_merchant_sync_snapshot(uuid,timestamptz,uuid[],uuid,uuid,boolean) from public,anon;
grant execute on function public.begin_merchant_sync_snapshot(uuid,timestamptz,uuid[],uuid,uuid,boolean) to authenticated;

create or replace function public.release_merchant_sync_snapshot(p_snapshot_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_snapshot private.merchant_sync_snapshots%rowtype;
begin
  select * into v_snapshot from private.merchant_sync_snapshots where id=p_snapshot_id and user_id=auth.uid();
  if not found then return; end if;
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text||v_snapshot.device_id::text||v_snapshot.business_id::text,0));
  -- The device record comes first: customer and balance acks belong to it.
  insert into private.merchant_sync_devices values(auth.uid(),v_snapshot.device_id,v_snapshot.business_id,p_snapshot_id)
    on conflict(user_id,device_id,business_id) do update set last_snapshot_id=excluded.last_snapshot_id;
  insert into private.merchant_sync_entry_acks(user_id,device_id,business_id,entry_id,entry_signature)
    select auth.uid(),v_snapshot.device_id,v_snapshot.business_id,(i.payload->>'id')::uuid,md5(i.payload::text)
    from private.merchant_sync_snapshot_items i where i.snapshot_id=p_snapshot_id and i.kind='entry'
    on conflict(user_id,device_id,business_id,entry_id) do update set entry_signature=excluded.entry_signature;
  update private.merchant_sync_entry_acks a set state_signature=md5(i.payload::text)
    from private.merchant_sync_snapshot_items i where i.snapshot_id=p_snapshot_id and i.kind='state'
    and a.user_id=auth.uid() and a.device_id=v_snapshot.device_id and a.business_id=v_snapshot.business_id
    and a.entry_id=(i.payload->>'entry_id')::uuid;
  -- Entity ids match begin_merchant_sync_snapshot's customer and balance keys.
  insert into private.merchant_sync_row_acks(user_id,device_id,business_id,kind,entity_id,signature)
    select auth.uid(),v_snapshot.device_id,v_snapshot.business_id,i.kind,
      case i.kind when 'customer' then i.payload->>'id'
        else (i.payload->>'business_customer_id')||':'||(i.payload->>'currency_code') end,
      md5(i.payload::text)
    from private.merchant_sync_snapshot_items i
    where i.snapshot_id=p_snapshot_id and i.kind in ('customer','balance')
    on conflict(user_id,device_id,business_id,kind,entity_id) do update set signature=excluded.signature;
  delete from private.merchant_sync_snapshots where id=p_snapshot_id and user_id=auth.uid();
end;
$$;
revoke all on function public.release_merchant_sync_snapshot(uuid) from public,anon;
grant execute on function public.release_merchant_sync_snapshot(uuid) to authenticated;

commit;
