-- 073_store_profile.sql
-- A linked customer sees the store's public details; a link request shows who
-- is asking without the phone or address.
begin;
select plan(24);
insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
values
('00000000-0000-0000-0000-000000000000','a7311111-1111-1111-1111-111111111111','authenticated','authenticated','sp-owner@example.test','unused',now(),'{}','{"display_name":"Owner"}',now(),now()),
('00000000-0000-0000-0000-000000000000','a7322222-2222-2222-2222-222222222222','authenticated','authenticated','sp-customer@example.test','unused',now(),'{}','{"display_name":"Customer"}',now(),now()),
('00000000-0000-0000-0000-000000000000','a7333333-3333-3333-3333-333333333333','authenticated','authenticated','sp-other@example.test','unused',now(),'{}','{"display_name":"Other"}',now(),now());
create function pg_temp.act_as(p_user text) returns void language sql as $$
  select set_config('request.jwt.claim.sub',p_user,true) $$;
create function pg_temp.store() returns jsonb language sql as $$
  select public.customer_store_profile(current_setting('t.bc')::uuid) $$;
grant execute on all functions in schema pg_temp to authenticated;
select set_config('t.c',(select id::text from public.customers where user_id='a7322222-2222-2222-2222-222222222222'),true);
set local role authenticated;
select pg_temp.act_as('a7311111-1111-1111-1111-111111111111');
select set_config('t.biz',public.create_business('Trust shop','groceries','YER')::text,true);
select set_config('t.bc',public.add_business_customer(current_setting('t.biz')::uuid,current_setting('t.c')::uuid,'Salem',null)::text,true);
reset role;
update public.businesses set city='صنعاء', address='شارع حدة', contact_phone_display='777123456', logo_path='logo.png'
 where id=current_setting('t.biz')::uuid;
update public.business_customers set link_status='pending', credit_limit=500, local_note='Pays late' where id=current_setting('t.bc')::uuid;
delete from public.customer_link_requests where business_customer_id=current_setting('t.bc')::uuid;
insert into public.customer_link_requests(business_customer_id,requested_by_user_id,target_customer_id)
values(current_setting('t.bc')::uuid,'a7311111-1111-1111-1111-111111111111',current_setting('t.c')::uuid);

-- 1. While the request waits
set local role authenticated;
select pg_temp.act_as('a7322222-2222-2222-2222-222222222222');
select is((select business_logo_path from public.customer_pending_link_requests()),'logo.png','The request shows the logo');
select is((select business_type from public.customer_pending_link_requests()),'groceries','and what the store sells');
select ok((select to_jsonb(r) from public.customer_pending_link_requests() r) ?& array['id','status','created_at','business_name','business_city'],'The fields older apps read are still there');
select ok(not (select to_jsonb(r) from public.customer_pending_link_requests() r) ?| array['address','contact_phone','contact_phone_display'],'No phone or address before accepting');
select throws_ok($$select pg_temp.store()$$,'42501',null,'and the store profile is refused');
select set_config('t.snap',public.begin_customer_read_snapshot('home')->>'snapshot_id',true);
select is((select payload->>'business_logo_path' from public.read_customer_read_snapshot(current_setting('t.snap')::uuid) where kind='request'),'logo.png','The synced request carries the logo too');

-- 2. Linked
reset role;
update public.customer_link_requests set status='accepted' where business_customer_id=current_setting('t.bc')::uuid;
update public.business_customers set link_status='linked', created_at='2026-03-05' where id=current_setting('t.bc')::uuid;
select pg_temp.act_as('a7311111-1111-1111-1111-111111111111');
do $$ declare e uuid; d uuid; s text; begin
  foreach s in array array['awaiting_merchant','awaiting_customer','rejected'] loop
    insert into public.ledger_entries(business_id,business_customer_id,customer_id,entry_type,direction,amount,currency_code,description,client_request_id,created_by_user_id)
      values(current_setting('t.biz')::uuid,current_setting('t.bc')::uuid,current_setting('t.c')::uuid,'debt','debit',100,'YER','Rice',gen_random_uuid(),'a7311111-1111-1111-1111-111111111111') returning id into e;
    insert into public.disputes(entry_id,business_id,customer_id,opened_by_user_id,reason,description)
      values(e,current_setting('t.biz')::uuid,current_setting('t.c')::uuid,'a7322222-2222-2222-2222-222222222222','wrong_amount','Too much') returning id into d;
    insert into public.dispute_state(dispute_id,status) values(d,s::public.dispute_current_status)
      on conflict (dispute_id) do update set status=excluded.status;
    perform set_config('t.d_'||s,d::text,true);
  end loop;
end $$;
set local role authenticated;
select pg_temp.act_as('a7322222-2222-2222-2222-222222222222');
select is(pg_temp.store()->>'contact_phone','777123456','A linked customer sees the store phone');
select is(pg_temp.store()->>'address','شارع حدة','and the address');
select is(pg_temp.store()->>'name'||'|'||(pg_temp.store()->>'business_type')||'|'||(pg_temp.store()->>'city')||'|'||(pg_temp.store()->>'logo_path'),'Trust shop|groceries|صنعاء|logo.png','with the name, type, city and logo');
select is((pg_temp.store()->>'since')::timestamptz,'2026-03-05'::timestamptz,'and since when');
select is((pg_temp.store()->>'disputes_waiting_store')::int,1,'An open dispute waits for the store');
select is((pg_temp.store()->>'disputes_waiting_me')::int,1,'one waits for the customer, and a settled one for neither');
select is((select array_agg(k order by k) from jsonb_object_keys(pg_temp.store()) k),
  array['address','business_type','city','contact_phone','disputes_waiting_me','disputes_waiting_store','logo_path','name','rating','since'],'Nothing else is sent, the internal note and limit above all');
reset role;
update public.dispute_state set status='escalated' where dispute_id=current_setting('t.d_awaiting_customer')::uuid;
set local role authenticated;
select is((pg_temp.store()->>'disputes_waiting_store')::int,2,'An escalated dispute waits for the store');

-- 3. Refused
select pg_temp.act_as('a7333333-3333-3333-3333-333333333333');
select throws_ok($$select pg_temp.store()$$,'42501',null,'Another person is refused');
select throws_ok($$select public.customer_store_profile('00000000-0000-4000-8000-000000000001')$$,'42501',null,'and an unknown id gets the same answer');
select pg_temp.act_as('a7311111-1111-1111-1111-111111111111');
select throws_ok($$select pg_temp.store()$$,'42501',null,'The store itself does not use this function');
select pg_temp.act_as('a7322222-2222-2222-2222-222222222222');
reset role;
update public.business_customers set is_archived=true where id=current_setting('t.bc')::uuid;
set local role authenticated;
select throws_ok($$select pg_temp.store()$$,'42501',null,'An archived customer is refused');
reset role;
update public.business_customers set is_archived=false where id=current_setting('t.bc')::uuid;
update public.businesses set status='closed' where id=current_setting('t.biz')::uuid;
set local role authenticated;
select throws_ok($$select pg_temp.store()$$,'42501',null,'A closed store is not shown');
reset role;
update public.businesses set status='active' where id=current_setting('t.biz')::uuid;
set local role authenticated;
select lives_ok($$select pg_temp.store()$$,'Back in place it is shown again');

-- 4. Grants
reset role;
select ok(not has_function_privilege('anon','public.customer_store_profile(uuid)','execute'),'Visitors cannot call it');
select ok(has_function_privilege('authenticated','public.customer_store_profile(uuid)','execute'),'Customers can');
select ok(not has_function_privilege('anon','public.customer_pending_link_requests()','execute'),'Visitors still cannot read requests');
select ok(has_function_privilege('authenticated','public.customer_pending_link_requests()','execute'),'and customers still can');
select * from finish();
rollback;
