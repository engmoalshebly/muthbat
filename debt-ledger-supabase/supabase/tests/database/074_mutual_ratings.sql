-- 074_mutual_ratings.sql
-- Who may rate whom and when, that nobody reads a rating about themselves,
-- how a store's average is made, and what staff see through an open case.
begin;
select plan(82);
update private.platform_staff set is_active = false;
insert into auth.users (instance_id,id,aud,role,phone,encrypted_password,phone_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
select '00000000-0000-0000-0000-000000000000', ('a74' || n || '1111-1111-1111-1111-111111111111')::uuid,
       'authenticated','authenticated','96770000740' || n,'not-used',now(),'{}','{}',now(),now()
  from generate_series(0, 9) n;
insert into auth.sessions(id, user_id, created_at, updated_at, aal)
select ('b74' || n || '1111-1111-1111-1111-111111111111')::uuid, ('a74' || n || '1111-1111-1111-1111-111111111111')::uuid, now(), now(), 'aal2'
  from generate_series(0, 9) n;
create function pg_temp.id(n int) returns uuid language sql as $$ select ('a74' || n || '1111-1111-1111-1111-111111111111')::uuid $$;
create function pg_temp.act_as(n int) returns void language sql as $$
  select set_config('request.jwt.claim.sub', pg_temp.id(n)::text, true),
         set_config('request.jwt.claims', json_build_object('sub', pg_temp.id(n), 'role', 'authenticated', 'aal', 'aal2',
           'session_id', 'b74' || n || '1111-1111-1111-1111-111111111111')::text, true);
$$;
create function pg_temp.bc(n int) returns uuid language sql as $$ select current_setting('t.bc' || n)::uuid $$;
create function pg_temp.biz() returns uuid language sql as $$ select current_setting('t.biz')::uuid $$;
-- What a call is refused with, or 'done'.
create function pg_temp.refusal(p_call text) returns text language plpgsql as $$
begin
  execute 'select ' || p_call;
  return 'done';
exception when others then return sqlerrm;
end $$;
grant execute on all functions in schema pg_temp to authenticated;

-- 1 owner, 2 manager, 3 accountant, 4 to 6 customers, 7 a stranger, 8 support, 9 finance, 0 the platform's owner.
select public.service_set_platform_staff('967700007400','Platform','owner');
select public.service_set_platform_staff('967700007408','Support','support');
select public.service_set_platform_staff('967700007409','Finance','finance');
select pg_temp.act_as(1);
do $$
declare b uuid; c uuid; x uuid; n int;
begin
  insert into public.businesses(owner_user_id,name,business_type,currency_code) values(pg_temp.id(1),'Rated shop','grocery','YER') returning id into b;
  insert into public.business_members(business_id,user_id,role) values (b,pg_temp.id(1),'owner'),(b,pg_temp.id(2),'admin'),(b,pg_temp.id(3),'accountant');
  perform set_config('t.biz', b::text, true);
  for n in 4..6 loop
    select id into c from public.customers where user_id = pg_temp.id(n);
    insert into public.business_customers(business_id,customer_id,local_display_name,link_status,created_by_user_id)
      values(b,c,'Customer '||n,'linked',pg_temp.id(1)) returning id into x;
    perform set_config('t.bc'||n, x::text, true);
  end loop;
end $$;
create function pg_temp.add_entry(n int, p_age interval) returns uuid language plpgsql as $$
declare v uuid; v_sub text := current_setting('request.jwt.claim.sub',true); v_claims text := current_setting('request.jwt.claims',true);
begin
  perform pg_temp.act_as(1);
  insert into public.ledger_entries(business_id,business_customer_id,customer_id,entry_type,direction,amount,currency_code,description,client_request_id,created_by_user_id,occurred_at,created_at)
    select x.business_id,x.id,x.customer_id,'debt','debit',100,'YER','Rice',gen_random_uuid(),pg_temp.id(1),now()-interval '300 days',now()-p_age
      from public.business_customers x where x.id = pg_temp.bc(n) returning id into v;
  perform set_config('request.jwt.claim.sub',v_sub,true), set_config('request.jwt.claims',v_claims,true);
  return v;
end $$;

-- ---------- 1. When a rating may be written ----------
select pg_temp.add_entry(4, interval '20 days');
select pg_temp.add_entry(4, interval '1 day');
set local role authenticated;
select pg_temp.act_as(4);
select is(public.my_rating(pg_temp.bc(4),'customer')->>'refusal','rating_too_early','Two entries are too few');
select is(pg_temp.refusal($$public.save_rating(pg_temp.bc(4),'customer',5,null,4)$$),'rating_too_early','and saving is refused the same way');
reset role;
select set_config('t.third', pg_temp.add_entry(4, interval '1 day')::text, true);
set local role authenticated;
select is(public.my_rating(pg_temp.bc(4),'customer')->>'refusal',null,'Three entries, the first 20 days old, are enough');
reset role;
update public.ledger_entry_state set is_reversed = true where entry_id = current_setting('t.third')::uuid;
set local role authenticated;
select is(public.my_rating(pg_temp.bc(4),'customer')->>'refusal','rating_too_early','A reversed entry does not count');
reset role;
update public.ledger_entry_state set is_reversed = false where entry_id = current_setting('t.third')::uuid;
select pg_temp.add_entry(5, interval '13 days') from generate_series(1,4);
set local role authenticated;
select pg_temp.act_as(5);
select is(public.my_rating(pg_temp.bc(5),'customer')->>'refusal','rating_too_early','Many entries within 13 days wait, however old their written date');
reset role;
select pg_temp.add_entry(n, interval '400 days') from generate_series(5,6) n, generate_series(1,3);

-- ---------- 2. A customer rates the store ----------
set local role authenticated;
select pg_temp.act_as(4);
select is(pg_temp.refusal($$public.save_rating(pg_temp.bc(4),'customer',6,null,4)$$),'rating_incomplete','Six stars are refused');
select is(pg_temp.refusal($$public.save_rating(pg_temp.bc(4),'customer',5)$$),'rating_incomplete','Every item is required');
select is(pg_temp.refusal($$public.save_rating(pg_temp.bc(4),'customer',5,3,4)$$),'rating_incomplete','The store''s items are not the customer''s');
select is(pg_temp.refusal($$public.save_rating(pg_temp.bc(4),'customer',5,null,4,4)$$),'rating_incomplete','No dispute, no dispute stars');
select is(public.my_rating(pg_temp.bc(4),'customer')->'asks_disputes','false'::jsonb,'and it is not asked for');
select is(public.save_rating(pg_temp.bc(4),'customer',5,null,4)->'rating'->>'accuracy','4','A complete rating is saved');
select is(pg_temp.refusal($$public.save_rating(pg_temp.bc(4),'customer',5,null,4)$$),'done','Sending it again changes nothing');
select is(public.my_rating(pg_temp.bc(4),'customer')->'editable_from','null'::jsonb,'and is not an edit');
select is(public.save_rating(pg_temp.bc(4),'customer',4,null,4)->'rating'->>'conduct','4','It may be edited once');
select is(pg_temp.refusal($$public.save_rating(pg_temp.bc(4),'customer',1,null,1)$$),'rating_edited_today','and not twice in a day');
select is(public.delete_rating(pg_temp.bc(4),'customer')->'rating','null'::jsonb,'It may be deleted at any time');
select is(pg_temp.refusal($$public.save_rating(pg_temp.bc(4),'customer',1,null,1)$$),'rating_edited_today','Deleting does not get around the day');
reset role;
select is((select num_nonnulls(conduct,payment,accuracy,dispute_response) from private.ratings where business_customer_id=pg_temp.bc(4)),0,'No stars are kept after deleting');
update private.ratings set edited_at = now() - interval '25 hours' where business_customer_id = pg_temp.bc(4);
set local role authenticated;
select is(public.save_rating(pg_temp.bc(4),'customer',5,null,4)->'rating'->>'conduct','5','A day later it is written again');
select set_config('t.d', public.open_dispute((select e.id from public.ledger_entries e where e.business_customer_id=pg_temp.bc(4) limit 1),'wrong_amount','It was 70',gen_random_uuid())::text, true);
select is(public.my_rating(pg_temp.bc(4),'customer')->'asks_disputes','true'::jsonb,'After a dispute its handling is asked for');
reset role;
update private.ratings set edited_at = null where business_customer_id = pg_temp.bc(4);
set local role authenticated;
select is(pg_temp.refusal($$public.save_rating(pg_temp.bc(4),'customer',5,null,4)$$),'rating_incomplete','and required');
select is(public.save_rating(pg_temp.bc(4),'customer',5,null,4,1)->'rating'->>'dispute_response','1','then saved');

-- ---------- 3. The store's average ----------
select is(public.customer_store_profile(pg_temp.bc(4))->'rating','null'::jsonb,'One rating shows no average');
select pg_temp.act_as(5);
select public.save_rating(pg_temp.bc(5),'customer',4,null,4);
select pg_temp.act_as(1);
select is(public.my_store_rating(pg_temp.biz())->'rating','null'::jsonb,'Two show none to the store either');
select is(pg_temp.refusal($$public.report_store_rating(pg_temp.biz(),'It is unfair')$$),'rating_not_shown','and there is nothing to object to');
select pg_temp.act_as(6);
select public.save_rating(pg_temp.bc(6),'customer',5,null,5);
-- (5+4+1)/3 = 3.33, 4 and 5: 4.1
select is(public.customer_store_profile(pg_temp.bc(6))->'rating','{"count": 3, "average": 4.1}'::jsonb,'Three show one vote each, to one decimal');
select pg_temp.act_as(3);
select is(public.my_store_rating(pg_temp.biz()),'{"rating": {"count": 3, "average": 4.1}, "reported": false, "can_report": false}'::jsonb,'Any member reads it and nothing else');
select pg_temp.act_as(7);
select is(pg_temp.refusal('public.my_store_rating(pg_temp.biz())'),'Not authorized','A stranger does not');
reset role;
insert into public.business_customers(business_id,customer_id,local_display_name,link_status,created_by_user_id)
  select pg_temp.biz(),c.id,'Asked','pending',pg_temp.id(1) from public.customers c where c.user_id=pg_temp.id(7);
insert into public.customer_link_requests(business_customer_id,requested_by_user_id,target_customer_id)
  select bc.id,pg_temp.id(1),bc.customer_id from public.business_customers bc where bc.business_id=pg_temp.biz() and bc.local_display_name='Asked';
set local role authenticated;
select is((select business_rating from public.customer_pending_link_requests()),'{"count": 3, "average": 4.1}'::jsonb,'Someone asked to link sees it first');
reset role;
update public.business_customers set is_archived=true where id=pg_temp.bc(6);
select is(private.store_rating(pg_temp.biz())->>'count','3','Archiving a dormant customer does not show what they gave');
alter table public.business_customers disable trigger trg_business_customers_updated_at;
update public.business_customers set updated_at=now()-interval '13 months' where id=pg_temp.bc(6);
alter table public.business_customers enable trigger trg_business_customers_updated_at;
select is(private.store_rating(pg_temp.biz()),null,'A customer archived for a year with no entry is left out');
select pg_temp.add_entry(6, interval '30 days');
select is(private.store_rating(pg_temp.biz())->>'count','3','and counted while there was one');
set local role authenticated;
select pg_temp.act_as(6);
select is(public.my_rating(pg_temp.bc(6),'customer')->>'refusal','rating_not_linked','but can no longer rate');
reset role;
update public.business_customers set is_archived=false, link_status='pending' where id=pg_temp.bc(6);
set local role authenticated;
select is(pg_temp.refusal($$public.save_rating(pg_temp.bc(6),'customer',1,null,1)$$),'rating_not_linked','nor while the link waits again');
reset role;
update public.business_customers set link_status='linked' where id=pg_temp.bc(6);
insert into public.business_members(business_id,user_id,role) values (pg_temp.biz(),pg_temp.id(6),'cashier');
select is(private.store_rating(pg_temp.biz()),null,'A customer who came to work there is left out');
set local role authenticated;
select is(public.my_rating(pg_temp.bc(6),'customer')->>'refusal','rating_own_store','and cannot rate their workplace');
select pg_temp.act_as(1);
select is(public.my_rating(pg_temp.bc(6),'merchant')->>'refusal','rating_own_store','nor be rated by it');
reset role;
delete from public.business_members where business_id=pg_temp.biz() and user_id=pg_temp.id(6);

-- ---------- 4. The store rates a customer ----------
set local role authenticated;
select pg_temp.act_as(1);
select is(public.my_rating(pg_temp.bc(4),'merchant')->>'refusal','rating_not_informed','Not before the customer accepted documents that say so');
reset role;
insert into public.user_consents(user_id,type,document_version,granted) values
  (pg_temp.id(4),'terms','2026-12',true),(pg_temp.id(4),'privacy','2026-12',true),(pg_temp.id(4),'privacy','2027-01',true);
set local role authenticated;
select is(public.my_rating(pg_temp.bc(4),'merchant')->>'refusal','rating_not_informed','The older terms are not enough');
reset role;
insert into public.user_consents(user_id,type,document_version,granted) values (pg_temp.id(4),'terms','2027-01',false);
set local role authenticated;
select is(public.my_rating(pg_temp.bc(4),'merchant')->>'refusal','rating_not_informed','nor a refusal');
reset role;
insert into public.user_consents(user_id,type,document_version,granted) values (pg_temp.id(4),'terms','2027-06',true);
set local role authenticated;
select is(public.my_rating(pg_temp.bc(4),'merchant')->>'refusal',null,'Later documents count too');
select is(public.save_rating(pg_temp.bc(4),'merchant',3,2)->'rating'->>'payment','2','The owner rates');
select is(pg_temp.refusal($$public.save_rating(pg_temp.bc(4),'merchant',3,2,5)$$),'rating_incomplete','only the store''s items');
select pg_temp.act_as(2);
select is(public.my_rating(pg_temp.bc(4),'merchant')->'rating'->>'conduct','3','A manager shares the store''s one rating');
select is(public.save_rating(pg_temp.bc(4),'merchant',4,2)->'rating'->>'conduct','4','and may edit it');
select pg_temp.act_as(3);
select is(pg_temp.refusal($$public.my_rating(pg_temp.bc(4),'merchant')$$),'Not authorized','An accountant does not see it');
select is(pg_temp.refusal($$public.save_rating(pg_temp.bc(4),'merchant',1,1)$$),'Not authorized','nor write it');
select is(pg_temp.refusal($$public.delete_rating(pg_temp.bc(4),'merchant')$$),'Not authorized','nor delete it');
select is(pg_temp.refusal($$public.report_store_rating(pg_temp.biz(),'It is unfair')$$),'Not authorized','nor object for the store');

-- ---------- 5. Nobody reads a rating about themselves ----------
select pg_temp.act_as(4);
select is(pg_temp.refusal($$public.my_rating(pg_temp.bc(4),'merchant')$$),'Not authorized','The customer cannot ask as the store');
select ok(public.export_my_data()::text not like '%"payment": 2%','and their data copy does not tell');
select is(jsonb_array_length(public.export_my_data()->'ratings_written'),1,'but holds what they wrote');
select pg_temp.act_as(1);
select is(pg_temp.refusal($$public.my_rating(pg_temp.bc(4),'customer')$$),'Not authorized','The store cannot ask as the customer');
select is(public.export_my_data()->'shop_ratings'->0->'rating'->>'count','3','The owner''s copy has the average only');
select is(pg_temp.refusal($$public.my_rating(pg_temp.bc(4),null)$$),'Not authorized','No side, no answer');
select throws_ok('select * from private.ratings','42501',null,'The table itself is closed');
select pg_temp.act_as(7);
select is(pg_temp.refusal($$public.my_rating(pg_temp.bc(4),'customer')$$),'Not authorized','A stranger gets nothing');

-- ---------- 6. Objecting to the average ----------
select pg_temp.act_as(2);
select is(pg_temp.refusal($$public.report_store_rating(pg_temp.biz(),'bad')$$),'message_required','A reason is written');
select set_config('t.case', public.report_store_rating(pg_temp.biz(),'Two of them never bought here')::text, true);
select is(pg_temp.refusal($$public.report_store_rating(pg_temp.biz(),'Again please')$$),'already_reported','One open objection for a store');
select is(public.my_store_rating(pg_temp.biz())->'reported','true'::jsonb,'and the page says it waits');
select is(public.my_reports()->0->>'reason','rating','It is among the person''s reports');
select is(pg_temp.refusal($$public.admin_case_ratings(current_setting('t.case')::uuid)$$),'Not authorized','The store never opens the ratings');
select pg_temp.act_as(9);
select is(pg_temp.refusal($$public.admin_case_ratings(current_setting('t.case')::uuid)$$),'role_denied','nor finance staff');
select pg_temp.act_as(8);
select is(public.admin_cases(false)->0->>'kind','rating','Support finds the case');
select set_config('t.seen', public.admin_case_ratings(current_setting('t.case')::uuid)::text, true);
select is(jsonb_array_length(current_setting('t.seen')::jsonb->'ratings'),3,'and the three ratings of the store');
select ok(not (current_setting('t.seen')::jsonb->'ratings'->0 ? 'payment'),'without the ratings it wrote');
reset role;
select is((select count(*)::int from private.admin_actions where action='case.ratings_read' and actor_user_id=pg_temp.id(8)),1,'Each reading is recorded');
select set_config('t.r', (select id::text from private.ratings where business_customer_id=pg_temp.bc(6)), true);
select set_config('t.other', (select id::text from private.ratings where business_customer_id=pg_temp.bc(4) and direction='store_to_customer'), true);
set local role authenticated;
select is(pg_temp.refusal($$public.admin_exclude_rating(current_setting('t.case')::uuid,current_setting('t.r')::uuid,true,' ')$$),'reason_required','Leaving one out needs a reason');
select is(pg_temp.refusal($$public.admin_exclude_rating(current_setting('t.case')::uuid,current_setting('t.other')::uuid,true,'Not ours')$$),'rating_not_found','and only the ratings of this case');
select public.admin_exclude_rating(current_setting('t.case')::uuid,current_setting('t.r')::uuid,true,'Never bought there');
reset role;
select is(private.store_rating(pg_temp.biz()),null,'It leaves the average');
select is((select conduct::int from private.ratings where id=current_setting('t.r')::uuid),5,'and keeps its stars');
set local role authenticated;
select pg_temp.act_as(6);
select public.delete_rating(pg_temp.bc(6),'customer');
select public.save_rating(pg_temp.bc(6),'customer',5,null,4);
reset role;
select ok((select excluded_at is not null from private.ratings where id=current_setting('t.r')::uuid),'Writing it again does not bring it back');
set local role authenticated;
select pg_temp.act_as(8);
reset role;
insert into private.ratings(business_customer_id,direction,customer_user_id,deleted_at)
  select id,'customer_to_store',pg_temp.id(8),now() from public.business_customers where business_id=pg_temp.biz() and local_display_name='Asked';
set local role authenticated;
select is(pg_temp.refusal($$public.admin_case_ratings(current_setting('t.case')::uuid)$$),'own_case','Staff who rated the store do not handle its case');
reset role;
delete from private.ratings where customer_user_id=pg_temp.id(8);
set local role authenticated;
select public.admin_exclude_rating(current_setting('t.case')::uuid,current_setting('t.r')::uuid,false,'A mistake');
select public.admin_close_case(current_setting('t.case')::uuid,'We looked at them all');
select is(pg_temp.refusal($$public.admin_case_ratings(current_setting('t.case')::uuid)$$),'already_reviewed','A closed case opens nothing');
select is(pg_temp.refusal($$public.admin_exclude_rating(current_setting('t.case')::uuid,current_setting('t.r')::uuid,true,'Late')$$),'already_reviewed','and changes nothing');
reset role;
select is(private.store_rating(pg_temp.biz())->>'count','3','A restored rating counts again');

-- ---------- 7. Grants ----------
select ok(not has_function_privilege('anon','public.save_rating(uuid,text,integer,integer,integer,integer)','execute')
  and not has_function_privilege('anon','public.my_rating(uuid,text)','execute')
  and not has_function_privilege('anon','public.customer_pending_link_requests()','execute')
  and not has_function_privilege('anon','public.admin_case_ratings(uuid)','execute'),'Visitors call none of it');
select ok(not has_function_privilege('authenticated','private.store_rating(uuid)','execute'),'The average is reached only through its pages');

-- ---------- 8. A rated customer keeps its identity ----------
select pg_temp.act_as(1);
do $$
declare v uuid;
begin
  insert into public.customers default values returning id into v;
  insert into private.customer_contacts(customer_id,phone_hash) values (v,repeat('7',64));
end $$;
select throws_ok($$select public.service_claim_customer_phone(pg_temp.id(5),repeat('7',64),decode('00','hex'),'7405',1::smallint)$$,
  '23505','customer_merge_requires_review','A customer with accounts is never merged into another');

-- ---------- 9. When someone leaves ----------
select public.service_close_user_account(pg_temp.id(2));
select is((select count(*)::int from private.ratings where business_customer_id=pg_temp.bc(4) and direction='store_to_customer' and written_by is null),1,'A manager leaves the store''s rating behind, unnamed');
select public.service_close_user_account(pg_temp.id(4));
select is((select count(*)::int from private.ratings where business_customer_id=pg_temp.bc(4)),0,'A closed customer account takes both ratings with it');
select public.service_close_user_account(pg_temp.id(1));
select is((select count(*)::int from private.ratings),(select count(*)::int from private.ratings r join public.business_customers bc on bc.id=r.business_customer_id where bc.business_id<>pg_temp.biz()),'A closed store takes the rest');
select * from finish();
rollback;
