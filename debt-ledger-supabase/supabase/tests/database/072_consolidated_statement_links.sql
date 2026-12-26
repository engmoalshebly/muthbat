begin;
select plan(11);
insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
values
('00000000-0000-0000-0000-000000000000','a7211111-1111-1111-1111-111111111111','authenticated','authenticated','stmt-first@example.test','unused',now(),'{}','{"display_name":"First owner"}',now(),now()),
('00000000-0000-0000-0000-000000000000','a7222222-2222-2222-2222-222222222222','authenticated','authenticated','stmt-second@example.test','unused',now(),'{}','{"display_name":"Second owner"}',now(),now()),
('00000000-0000-0000-0000-000000000000','a7233333-3333-3333-3333-333333333333','authenticated','authenticated','stmt-customer@example.test','unused',now(),'{}','{"display_name":"Customer"}',now(),now());
select set_config('test.customer',(select id::text from public.customers where user_id='a7233333-3333-3333-3333-333333333333'),true);

-- Two stores record debts against the same person, who accepts only the first.
set local role authenticated;
select set_config('request.jwt.claim.sub','a7211111-1111-1111-1111-111111111111',true);
select set_config('test.first',public.add_business_customer(public.create_business('First shop','retail','YER'),current_setting('test.customer')::uuid,'Customer',null)::text,true);
select set_config('test.link',public.request_customer_link(current_setting('test.first')::uuid)::text,true);
select public.create_ledger_entry(p_business_customer_id:=current_setting('test.first')::uuid,p_entry_type:='debt',p_amount:=100,p_description:='First debt',p_client_request_id:='a7200000-0000-4000-8000-000000000001'::uuid);
select set_config('request.jwt.claim.sub','a7222222-2222-2222-2222-222222222222',true);
select set_config('test.second',public.add_business_customer(public.create_business('Second shop','retail','YER'),current_setting('test.customer')::uuid,'Customer',null)::text,true);
select public.create_ledger_entry(p_business_customer_id:=current_setting('test.second')::uuid,p_entry_type:='debt',p_amount:=40,p_description:='Second debt',p_client_request_id:='a7200000-0000-4000-8000-000000000002'::uuid);

select set_config('request.jwt.claim.sub','a7233333-3333-3333-3333-333333333333',true);
select throws_ok($$select public.create_statement('customer_consolidated',null,now()-interval '1 day',now()+interval '1 day')$$,'P0001','Customer has no entries in a linked account','Before accepting any link there is nothing to put in a statement');
select throws_ok($$select public.create_statement('customer_consolidated',null,now()-interval '1 day',now()+interval '1 day',null,'YER')$$,'P0001','Customer has no entries in the requested currency','nor when the currency is named');

select public.respond_link_request(current_setting('test.link')::uuid,true);
select set_config('test.statement',public.create_statement('customer_consolidated',null,now()-interval '1 day',now()+interval '1 day')::text,true);
select is((select closing_balance from public.statements where id=current_setting('test.statement')::uuid),100.0000::numeric,'The total covers the accepted store only');
select is((select count(*)::int from public.statement_items where statement_id=current_setting('test.statement')::uuid),1,'and so do the lines');
select is((select description_snapshot from public.statement_items where statement_id=current_setting('test.statement')::uuid),'First debt','which come from that store');
select set_config('test.statement',public.create_statement('customer_consolidated',null,now()+interval '1 day',now()+interval '2 days',null,'YER')::text,true);
select is((select opening_balance from public.statements where id=current_setting('test.statement')::uuid),100.0000::numeric,'The opening balance leaves the other store out too');

-- Both stores accepted: the statement covers both.
select set_config('request.jwt.claim.sub','a7222222-2222-2222-2222-222222222222',true);
select set_config('test.link',public.request_customer_link(current_setting('test.second')::uuid)::text,true);
select set_config('request.jwt.claim.sub','a7233333-3333-3333-3333-333333333333',true);
select public.respond_link_request(current_setting('test.link')::uuid,true);
select set_config('test.statement',public.create_statement('customer_consolidated',null,now()-interval '1 day',now()+interval '1 day')::text,true);
select is((select closing_balance from public.statements where id=current_setting('test.statement')::uuid),140.0000::numeric,'Accepting the second store adds its debt');

-- A link that ended leaves the statement again.
reset role;
update public.business_customers set link_status='blocked' where id=current_setting('test.second')::uuid;
set local role authenticated;
select set_config('test.statement',public.create_statement('customer_consolidated',null,now()-interval '1 day',now()+interval '1 day')::text,true);
select is((select closing_balance from public.statements where id=current_setting('test.statement')::uuid),100.0000::numeric,'A blocked store is left out');

-- The store's own statement needs no link, as before.
select set_config('request.jwt.claim.sub','a7222222-2222-2222-2222-222222222222',true);
select set_config('test.statement',public.create_statement('business_customer',current_setting('test.second')::uuid,now()-interval '1 day',now()+interval '1 day')::text,true);
select is((select closing_balance from public.statements where id=current_setting('test.statement')::uuid),40.0000::numeric,'The store still gets a statement of its own customer');
select throws_ok($$select public.create_statement('business_customer',current_setting('test.first')::uuid,now()-interval '1 day',now()+interval '1 day')$$,'42501','Not authorized','but not of another store''s');

-- Signed out: no way in, whatever the arguments.
select set_config('request.jwt.claim.sub','',true);
set local role anon;
select throws_ok($$select public.create_statement('customer_consolidated')$$,'42501',null,'Signed-out callers cannot create statements');
reset role;
select * from finish();
rollback;
