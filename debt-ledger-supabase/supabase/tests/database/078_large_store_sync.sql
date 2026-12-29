-- 078_large_store_sync.sql
-- A store larger than one snapshot arrives in parts, newest first; unchanged
-- entries are not sent again, and a lost release does not start it over.
begin;
select plan(26);

insert into auth.users (
  instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
  raw_app_meta_data,raw_user_meta_data,created_at,updated_at
) values
  ('00000000-0000-0000-0000-000000000000','a7811111-1111-1111-1111-111111111111','authenticated','authenticated','lss-merchant@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','a7822222-2222-2222-2222-222222222222','authenticated','authenticated','lss-customer@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now());
select set_config('test.c1',(select id::text from public.customers where user_id='a7822222-2222-2222-2222-222222222222'),true);
select set_config('test.device','a78dddd0-0000-4000-8000-000000000001',true);

select is(private.merchant_sync_entry_limit(),1500,'LSS-01: one snapshot carries at most 1500 entries');
create or replace function private.merchant_sync_entry_limit()
returns integer language sql immutable set search_path='' as $$ select 3 $$;

set local role authenticated;
select set_config('request.jwt.claim.sub','a7811111-1111-1111-1111-111111111111',true);
select set_config('test.biz',public.create_business('Large Store','retail','YER')::text,true);
select set_config('test.bc1',public.add_business_customer(current_setting('test.biz')::uuid,current_setting('test.c1')::uuid,'LSS One',null)::text,true);
do $$ begin for i in 1..7 loop
  perform public.create_ledger_entry(p_business_customer_id:=current_setting('test.bc1')::uuid,
    p_entry_type:='debt',p_amount:=i,p_description:='Large store debt '||i,
    p_client_request_id:=('a78aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaa'||i)::uuid);
end loop; end $$;
reset role;
-- Entries of one transaction share a creation time; give each its own.
set local session_replication_role=replica;
update public.ledger_entries set created_at=now()-((10-amount)||' minutes')::interval
  where business_id=current_setting('test.biz')::uuid;
set local session_replication_role=origin;
set local role authenticated;

create function pg_temp.pull(p_previous text,p_pending uuid[] default '{}') returns jsonb
language sql as $$
  select public.begin_merchant_sync_snapshot(
    p_business_id:=current_setting('test.biz')::uuid,p_pending_requests:=p_pending,
    p_device_id:=current_setting('test.device')::uuid,
    p_previous_snapshot_id:=(nullif(p_previous,'')::jsonb->>'snapshot_id')::uuid,p_changes_only:=true,p_in_parts:=true)
$$;
create function pg_temp.amounts(p_snapshot text) returns integer[]
language sql as $$
  select coalesce(array_agg((payload->>'amount')::numeric::integer order by (payload->>'amount')::numeric),'{}')
  from public.read_merchant_sync_snapshot((p_snapshot::jsonb->>'snapshot_id')::uuid,0,500) where kind='entry'
$$;
create function pg_temp.release(p_snapshot text) returns void
language sql as $$ select public.release_merchant_sync_snapshot((p_snapshot::jsonb->>'snapshot_id')::uuid) $$;

-- 0. An app that does not ask for parts gets the whole store at once.
select set_config('test.s0',public.begin_merchant_sync_snapshot(
  p_business_id:=current_setting('test.biz')::uuid,p_device_id:='a78dddd0-0000-4000-8000-000000000002')::text,true);
select is(pg_temp.amounts(current_setting('test.s0')),array[1,2,3,4,5,6,7],'LSS-23: an older app receives every entry');
select is((current_setting('test.s0')::jsonb->>'has_more')::boolean,false,'LSS-24: and nothing is left behind');
select pg_temp.release(current_setting('test.s0'));

-- 1. The first download arrives in parts.
select set_config('test.s1',pg_temp.pull('')::text,true);
select is(pg_temp.amounts(current_setting('test.s1')),array[5,6,7],'LSS-02: the newest entries come first');
select is((current_setting('test.s1')::jsonb->>'has_more')::boolean,true,'LSS-03: the device is told more is waiting');
select is((current_setting('test.s1')::jsonb->>'complete')::boolean,true,'LSS-04: customers and balances are complete in the first part');
select is((select count(*) from public.read_merchant_sync_snapshot((current_setting('test.s1')::jsonb->>'snapshot_id')::uuid,0,500) where kind='state'),
  3::bigint,'LSS-05: each entry comes with its state');
select is((select (payload->>'current_balance')::numeric from public.read_merchant_sync_snapshot((current_setting('test.s1')::jsonb->>'snapshot_id')::uuid,0,500) where kind='balance'),
  28.0000::numeric,'LSS-06: the balance already covers every entry');
select pg_temp.release(current_setting('test.s1'));

-- 2. This part's release is lost: naming it on the next pull is enough.
select set_config('test.s2',pg_temp.pull(current_setting('test.s1'))::text,true);
select is(pg_temp.amounts(current_setting('test.s2')),array[2,3,4],'LSS-07: the next part continues where the first ended');
select is((current_setting('test.s2')::jsonb->>'complete')::boolean,false,'LSS-08: unchanged customers and balances are not repeated');
select set_config('test.s3',pg_temp.pull(current_setting('test.s2'))::text,true);
select is(pg_temp.amounts(current_setting('test.s3')),array[1],'LSS-09: a lost release does not start the download over');
select is((current_setting('test.s3')::jsonb->>'has_more')::boolean,false,'LSS-10: the last part says nothing is left');
-- The late release of the part before must not undo what followed.
select pg_temp.release(current_setting('test.s3'));
select pg_temp.release(current_setting('test.s2'));
select set_config('test.s4',pg_temp.pull(current_setting('test.s3'))::text,true);
select is((current_setting('test.s4')::jsonb->>'item_count')::integer,0,'LSS-11: with nothing changed, nothing is sent');
select is((current_setting('test.s4')::jsonb->>'has_more')::boolean,false,'LSS-12: and nothing is waiting');
select pg_temp.release(current_setting('test.s4'));

-- 3. A change to an old entry goes before new entries still waiting.
select set_config('test.e1',(select id::text from public.ledger_entries where business_id=current_setting('test.biz')::uuid and amount=1),true);
select public.reverse_ledger_entry(p_entry_id:=current_setting('test.e1')::uuid,p_reason:='Wrong amount');
select set_config('test.s5',pg_temp.pull(current_setting('test.s4'))::text,true);
select is(pg_temp.amounts(current_setting('test.s5')),array[1,1],'LSS-13: a reversal sends the changed entry and the new one');
select is((select (payload->>'is_reversed')::boolean from public.read_merchant_sync_snapshot((current_setting('test.s5')::jsonb->>'snapshot_id')::uuid,0,500)
  where kind='entry' and payload->>'id'=current_setting('test.e1')),true,'LSS-14: the changed entry says it is reversed');
select pg_temp.release(current_setting('test.s5'));

-- 4. An entry the device still waits for is repeated even when acknowledged.
select set_config('test.s6',pg_temp.pull(current_setting('test.s5'),array['a78aaaaa-aaaa-4aaa-aaaa-aaaaaaaaaaa4']::uuid[])::text,true);
select is(pg_temp.amounts(current_setting('test.s6')),array[4],'LSS-15: a queued entry is confirmed again');
select pg_temp.release(current_setting('test.s6'));

-- 5. A label added to an imported entry reaches the device.
reset role;
insert into public.local_import_entry_categories(entry_id,label) values(current_setting('test.e1')::uuid,'Groceries');
set local role authenticated;
select set_config('test.s7',pg_temp.pull(current_setting('test.s6'))::text,true);
select is((select payload->>'local_category_label' from public.read_merchant_sync_snapshot((current_setting('test.s7')::jsonb->>'snapshot_id')::uuid,0,500) where kind='entry'),
  'Groceries','LSS-16: a new label sends its entry');

-- 6. An older unreleased snapshot cannot be acknowledged after a newer one.
reset role;
update private.merchant_sync_snapshots set created_at=now()-interval '5 minutes' where id=(current_setting('test.s7')::jsonb->>'snapshot_id')::uuid;
set local role authenticated;
select set_config('test.s8',pg_temp.pull(current_setting('test.s6'))::text,true);
select pg_temp.release(current_setting('test.s8'));
select set_config('test.s9',pg_temp.pull(current_setting('test.s7'))::text,true);
select is((current_setting('test.s9')::jsonb->>'complete')::boolean,true,'LSS-17: a restored cache starts over');
select is(pg_temp.amounts(current_setting('test.s9')),array[1,6,7],'LSS-18: from the newest entries');

-- 7. Abandoned copies do not pile up.
reset role;
update private.merchant_sync_snapshots set created_at=now()-interval '11 minutes' where user_id='a7811111-1111-1111-1111-111111111111';
set local role authenticated;
select pg_temp.pull('');
reset role;
select is((select count(*) from private.merchant_sync_snapshots where user_id='a7811111-1111-1111-1111-111111111111'),1::bigint,
  'LSS-19: a device keeps no snapshot it abandoned');

-- 8. The helpers stay private, and another account cannot use the snapshot.
select is(has_function_privilege('authenticated','private.acknowledge_merchant_sync_snapshot(private.merchant_sync_snapshots)','execute'),false,
  'LSS-20: the app cannot call the acknowledgment helper');
select is(has_function_privilege('authenticated','private.merchant_sync_entry_limit()','execute'),false,'LSS-21: or the limit');
select is(has_function_privilege('anon','public.begin_merchant_sync_snapshot(uuid,timestamptz,uuid[],uuid,uuid,boolean,boolean)','execute'),false,
  'LSS-25: a visitor cannot call the pull');
select is((select count(*) from pg_proc where proname='begin_merchant_sync_snapshot'),1::bigint,'LSS-26: one version of the pull exists');
set local role authenticated;
select set_config('request.jwt.claim.sub','a7822222-2222-2222-2222-222222222222',true);
select throws_ok($$select pg_temp.pull('')$$,'42501','Not authorized','LSS-22: another account cannot pull the store');

select * from finish();
rollback;
