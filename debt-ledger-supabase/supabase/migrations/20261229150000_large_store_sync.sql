-- 20261229150000_large_store_sync.sql
-- A store with 10,000 entries could never finish a sync. Every pull built and
-- hashed the full document of every entry, and the release hashed them all
-- again; past the 8 second limit nothing was acknowledged, so the next pull
-- downloaded the whole store once more and slowed every other store down.
--
-- * An app that passes p_in_parts receives at most merchant_sync_entry_limit()
--   entries at a time, the newest first, and 'has_more' when others are
--   waiting. Older versions add up entries without knowing that some are
--   missing, so they still receive everything at once.
-- * What a device holds is compared by row version (xmin and ctid of the rows
--   an entry document is built from), so unchanged entries are never rebuilt
--   or hashed. A version that moved without a real change (restore, table
--   rewrite) only sends the entry once more.
-- * A device that names a snapshot it applied but whose release never arrived
--   has it acknowledged then, instead of starting from nothing.
-- * Entries acknowledged before this migration are sent once more.
begin;

alter table private.merchant_sync_snapshot_items add column version text;
comment on column private.merchant_sync_snapshot_items.version is
  'What the acknowledgment of this item records: row versions for an entry, a content hash for a customer or balance.';
comment on column private.merchant_sync_entry_acks.entry_signature is
  'Row versions of the entry, its state and its label when this device last received them.';
comment on column private.merchant_sync_entry_acks.state_signature is
  'Not used since 20261229150000; entry_signature covers the state.';

create function private.merchant_sync_entry_limit()
returns integer language sql immutable set search_path='' as $$ select 1500 $$;
revoke all on function private.merchant_sync_entry_limit() from public,anon,authenticated,service_role;

-- Records that the device holds this snapshot. The caller holds the device lock.
create function private.acknowledge_merchant_sync_snapshot(p_snapshot private.merchant_sync_snapshots)
returns void language plpgsql set search_path='' as $$
begin
  -- The device record comes first: customer and balance acks belong to it.
  insert into private.merchant_sync_devices(user_id,device_id,business_id,last_snapshot_id)
    values(p_snapshot.user_id,p_snapshot.device_id,p_snapshot.business_id,p_snapshot.id)
    on conflict(user_id,device_id,business_id) do update set last_snapshot_id=excluded.last_snapshot_id;
  -- An item without a version was built before this migration; it is sent again.
  insert into private.merchant_sync_entry_acks(user_id,device_id,business_id,entry_id,entry_signature)
    select p_snapshot.user_id,p_snapshot.device_id,p_snapshot.business_id,(i.payload->>'id')::uuid,i.version
    from private.merchant_sync_snapshot_items i
    where i.snapshot_id=p_snapshot.id and i.kind='entry' and i.version is not null
    on conflict(user_id,device_id,business_id,entry_id) do update
      set entry_signature=excluded.entry_signature,state_signature=null;
  -- Entity ids match begin_merchant_sync_snapshot's customer and balance keys.
  insert into private.merchant_sync_row_acks(user_id,device_id,business_id,kind,entity_id,signature)
    select p_snapshot.user_id,p_snapshot.device_id,p_snapshot.business_id,i.kind,
      case i.kind when 'customer' then i.payload->>'id'
        else (i.payload->>'business_customer_id')||':'||(i.payload->>'currency_code') end,
      i.version
    from private.merchant_sync_snapshot_items i
    where i.snapshot_id=p_snapshot.id and i.kind in ('customer','balance') and i.version is not null
    on conflict(user_id,device_id,business_id,kind,entity_id) do update set signature=excluded.signature;
  -- Older snapshots of this device are dead: a restored cache that names one
  -- must start over, not have it acknowledged after newer ones.
  delete from private.merchant_sync_snapshots s
    where s.user_id=p_snapshot.user_id and s.device_id=p_snapshot.device_id
      and s.business_id=p_snapshot.business_id
      and (s.id=p_snapshot.id or s.created_at<p_snapshot.created_at);
end;
$$;
revoke all on function private.acknowledge_merchant_sync_snapshot(private.merchant_sync_snapshots)
  from public,anon,authenticated,service_role;

-- The new parameter makes a new function; two versions would be ambiguous.
drop function public.begin_merchant_sync_snapshot(uuid,timestamptz,uuid[],uuid,uuid,boolean);
create function public.begin_merchant_sync_snapshot(
  p_business_id uuid,
  p_cursor timestamptz default null,
  p_pending_requests uuid[] default '{}',
  p_device_id uuid default null,
  p_previous_snapshot_id uuid default null,
  p_changes_only boolean default false,
  p_in_parts boolean default false
)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_user uuid := auth.uid();
  v_id uuid; v_count bigint; v_previous uuid; v_reset boolean; v_more boolean;
  v_unreleased private.merchant_sync_snapshots%rowtype;
  -- Without p_in_parts, no store reaches this many.
  v_limit integer := case when p_in_parts then private.merchant_sync_entry_limit() else 2147483646 end;
begin
  if v_user is null or not private.is_business_member(p_business_id,null) then
    raise exception 'Not authorized' using errcode='42501';
  end if;
  if cardinality(p_pending_requests)>10000 then raise exception 'Too many pending requests' using errcode='22023'; end if;
  if p_device_id is null then raise exception 'Device required' using errcode='22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_user::text||p_device_id::text||p_business_id::text,0));
  select last_snapshot_id into v_previous from private.merchant_sync_devices
    where user_id=v_user and device_id=p_device_id and business_id=p_business_id;
  if p_previous_snapshot_id is not null and v_previous is distinct from p_previous_snapshot_id then
    -- The device saves this id together with the data it applied, so naming it
    -- proves the snapshot arrived even though its release did not.
    select * into v_unreleased from private.merchant_sync_snapshots
      where id=p_previous_snapshot_id and user_id=v_user
        and device_id=p_device_id and business_id=p_business_id;
    if found then
      perform private.acknowledge_merchant_sync_snapshot(v_unreleased);
      v_previous := p_previous_snapshot_id;
    end if;
  end if;
  v_reset := v_previous is distinct from p_previous_snapshot_id or p_previous_snapshot_id is null;
  if v_reset then
    -- An older/restored local cache cannot inherit newer delivery acknowledgments.
    delete from private.merchant_sync_entry_acks where user_id=v_user and device_id=p_device_id and business_id=p_business_id;
    delete from private.merchant_sync_row_acks where user_id=v_user and device_id=p_device_id and business_id=p_business_id;
  end if;
  -- Snapshots are disposable copies: expired ones of this user, and ones this
  -- device abandoned.
  delete from private.merchant_sync_snapshots where user_id=v_user and (
    created_at<now()-interval '1 hour'
    or (device_id=p_device_id and business_id=p_business_id and created_at<now()-interval '10 minutes'));
  insert into private.merchant_sync_snapshots(user_id,business_id,device_id)
    values(v_user,p_business_id,p_device_id) returning id into v_id;
  -- One statement means every entity and balance uses the SAME MVCC snapshot.
  with versions as (
    -- '1' is the shape of the entry document. Raise it when a new column must
    -- reach devices that already hold the entries.
    select e.id,e.created_at,e.client_request_id=any(p_pending_requests) pending,a.entry_id is not null held,
      a.entry_signature,
      '1:'||e.xmin::text||e.ctid::text||s.xmin::text||s.ctid::text||coalesce(l.xmin::text||l.ctid::text,'') as version
    from public.ledger_entries e
    join public.ledger_entry_state s on s.entry_id=e.id
    left join public.local_import_entry_categories l on l.entry_id=e.id
    left join private.merchant_sync_entry_acks a on a.user_id=v_user and a.device_id=p_device_id
      and a.business_id=p_business_id and a.entry_id=e.id
    where e.business_id=p_business_id
  ), waiting as materialized (
    -- One more than fits tells whether anything is left. What the merchant is
    -- waiting for comes first: queued entries, then corrections to entries
    -- already on the device, then the newest ones.
    select id,version,row_number() over(order by pending desc,held desc,created_at desc,id) place
    from versions where pending or entry_signature is distinct from version
    order by pending desc,held desc,created_at desc,id limit v_limit+1
  ), picked as (
    select id,version from waiting where place<=v_limit
  ), customer_projection as (
    select b.id::text entity_id,to_jsonb(b)||jsonb_build_object(
      'current_balance',coalesce(v.current_balance,0),'overdue_balance',coalesce(v.gross_overdue_debits,0)) payload
      from public.business_customers b join public.businesses business on business.id=b.business_id
      left join public.business_customer_balances v on v.business_customer_id=b.id and v.currency_code=business.currency_code
      where b.business_id=p_business_id
  ), balance_projection as (
    select b.business_customer_id::text||':'||b.currency_code entity_id,to_jsonb(b) payload
      from public.customer_currency_balances b where b.business_id=p_business_id
  ), row_entities as (
    select 'customer'::text kind,c.entity_id,c.payload,md5(c.payload::text) version from customer_projection c
    union all
    select 'balance',b.entity_id,b.payload,md5(b.payload::text) from balance_projection b
  ), entities as (
    select r.kind,r.entity_id,r.payload,r.version from row_entities r
      where not p_changes_only or not exists(select 1 from private.merchant_sync_row_acks a
        where a.user_id=v_user and a.device_id=p_device_id and a.business_id=p_business_id
          and a.kind=r.kind and a.entity_id=r.entity_id and a.signature=r.version)
    union all
    select 'entry',e.id::text,to_jsonb(e)||jsonb_build_object(
      'confirmation_status',s.confirmation_status,'dispute_status',s.dispute_status,
      'is_reversed',s.is_reversed,'reversal_entry_id',s.reversal_entry_id,'local_category_label',l.label),p.version
      from picked p join public.ledger_entries e on e.id=p.id
      join public.ledger_entry_state s on s.entry_id=p.id
      left join public.local_import_entry_categories l on l.entry_id=p.id
    union all
    select 'state',s.entry_id::text,to_jsonb(s),null
      from picked p join public.ledger_entry_state s on s.entry_id=p.id
  ), saved as (
    insert into private.merchant_sync_snapshot_items(snapshot_id,ordinal,kind,payload,version)
    select v_id,row_number() over(order by kind,entity_id),kind,payload,version from entities
    returning 1
  )
  select (select count(*) from saved),(select count(*)>v_limit from waiting) into v_count,v_more;
  return jsonb_build_object(
    'snapshot_id',v_id,
    'item_count',v_count,
    -- With acknowledgments discarded, no customer or balance was filtered out.
    'complete',(not p_changes_only) or v_reset,
    'has_more',v_more);
end $$;
revoke all on function public.begin_merchant_sync_snapshot(uuid,timestamptz,uuid[],uuid,uuid,boolean,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.begin_merchant_sync_snapshot(uuid,timestamptz,uuid[],uuid,uuid,boolean,boolean)
  to authenticated;

create or replace function public.release_merchant_sync_snapshot(p_snapshot_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_snapshot private.merchant_sync_snapshots%rowtype;
begin
  select * into v_snapshot from private.merchant_sync_snapshots where id=p_snapshot_id and user_id=auth.uid();
  if not found then return; end if;
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text||v_snapshot.device_id::text||v_snapshot.business_id::text,0));
  -- The device's next pull may have acknowledged it while this call waited.
  select * into v_snapshot from private.merchant_sync_snapshots where id=p_snapshot_id and user_id=auth.uid();
  if not found then return; end if;
  perform private.acknowledge_merchant_sync_snapshot(v_snapshot);
end;
$$;

commit;
