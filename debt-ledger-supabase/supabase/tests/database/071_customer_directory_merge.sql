begin;
select plan(17);
insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
values
('00000000-0000-0000-0000-000000000000','a7111111-1111-1111-1111-111111111111','authenticated','authenticated','merge-owner@example.test','unused',now(),'{}','{"display_name":"Owner"}',now(),now()),
('00000000-0000-0000-0000-000000000000','a7122222-2222-2222-2222-222222222222','authenticated','authenticated','merge-cashier@example.test','unused',now(),'{}','{"display_name":"Cashier"}',now(),now());
set local role authenticated;
select set_config('request.jwt.claim.sub','a7111111-1111-1111-1111-111111111111',true);
select set_config('test.business',public.create_business('Merge shop','retail','YER')::text,true);
reset role;
insert into public.business_members(business_id,user_id,role)
values(current_setting('test.business')::uuid,'a7122222-2222-2222-2222-222222222222','cashier');

-- The owner's phone adds the customer first.
select public.service_prepare_customer_directory('a7111111-1111-1111-1111-111111111111','a7100000-0000-4000-8000-000000000001',
  jsonb_build_object('businessId',current_setting('test.business'),'localDisplayName','First name','localNote','First note','creditLimit',500,'defaultDueDays',30,'requestLink',true),
  jsonb_build_object('phone_hash','merge-test-phone-hash-0001','phone_ciphertext','\x00','phone_last4','1234','key_version',1));
set local role authenticated;
select set_config('test.first',public.complete_customer_directory('a7100000-0000-4000-8000-000000000001')::text,true);
select is(current_setting('test.first')::jsonb->>'alreadyExisted','false','A new phone makes a new customer');
select set_config('test.bc',current_setting('test.first')::jsonb->>'businessCustomerId',true);

-- The cashier's phone adds the same number before it has downloaded the customer.
reset role;
select public.service_prepare_customer_directory('a7122222-2222-2222-2222-222222222222','a7100000-0000-4000-8000-000000000002',
  jsonb_build_object('businessId',current_setting('test.business'),'localDisplayName','Second name','localNote','Second note','creditLimit',9000,'defaultDueDays',5,'requestLink',true),
  jsonb_build_object('phone_hash','merge-test-phone-hash-0001','phone_ciphertext','\x00','phone_last4','1234','key_version',1));
set local role authenticated;
select set_config('request.jwt.claim.sub','a7122222-2222-2222-2222-222222222222',true);
select lives_ok($$select public.complete_customer_directory('a7100000-0000-4000-8000-000000000002')$$,'The same phone from another device is not an error');
select set_config('test.second',public.complete_customer_directory('a7100000-0000-4000-8000-000000000002')::text,true);
select is(current_setting('test.second')::jsonb->>'businessCustomerId',current_setting('test.bc'),'It gets the customer that already exists');
select is(current_setting('test.second')::jsonb->>'alreadyExisted','true','and is told so');
select is(current_setting('test.second')::jsonb->>'linkRequestId',null,'without asking the customer to link again');
select is(public.complete_customer_directory('a7100000-0000-4000-8000-000000000002')::text,current_setting('test.second'),'A repeated request gets the same answer');
reset role;
select is((select count(*)::int from public.business_customers where business_id=current_setting('test.business')::uuid),1,'The store still has one customer');
select is((select local_display_name||'|'||local_note||'|'||credit_limit::int||'|'||default_due_days from public.business_customers where id=current_setting('test.bc')::uuid),
  'First name|First note|500|30','who keeps the name, note, limit and due days given first');

-- A customer without a phone is always a new one.
select public.service_prepare_customer_directory('a7122222-2222-2222-2222-222222222222','a7100000-0000-4000-8000-000000000003',
  jsonb_build_object('businessId',current_setting('test.business'),'localDisplayName','No phone','localNote',null,'creditLimit',null,'defaultDueDays',null,'requestLink',false),
  '{}'::jsonb);
set local role authenticated;
select is(public.complete_customer_directory('a7100000-0000-4000-8000-000000000003')->>'alreadyExisted','false','A customer without a phone is new');

-- An archived customer comes back under the name just entered, as before.
select set_config('request.jwt.claim.sub','a7111111-1111-1111-1111-111111111111',true);
select lives_ok($$select public.mutate_customer_profile('a7140000-0000-4000-8000-000000000001',current_setting('test.bc')::uuid,'archive','{}')$$,'The owner archives the customer');
reset role;
select public.service_prepare_customer_directory('a7111111-1111-1111-1111-111111111111','a7100000-0000-4000-8000-000000000004',
  jsonb_build_object('businessId',current_setting('test.business'),'localDisplayName','Back again','localNote',null,'creditLimit',null,'defaultDueDays',null,'requestLink',false),
  jsonb_build_object('phone_hash','merge-test-phone-hash-0001','phone_ciphertext','\x00','phone_last4','1234','key_version',1));
set local role authenticated;
select is(public.complete_customer_directory('a7100000-0000-4000-8000-000000000004')->>'businessCustomerId',current_setting('test.bc'),'Adding an archived phone returns the same customer');
reset role;
select is((select local_display_name||'|'||is_archived::text from public.business_customers where id=current_setting('test.bc')::uuid),'Back again|false','restored under the new name');

-- Customer details cannot be changed through the table, whatever the role.
select is((select count(*)::int from pg_policies where schemaname='public' and tablename='business_customers' and cmd='UPDATE'),0,'No update policy is left on customers');
select is(has_column_privilege('authenticated','public.business_customers','credit_limit','UPDATE')
  or has_column_privilege('authenticated','public.business_customers','is_archived','UPDATE')
  or has_column_privilege('authenticated','public.business_customers','local_display_name','UPDATE')
  or has_column_privilege('authenticated','public.business_customers','local_note','UPDATE')
  or has_column_privilege('authenticated','public.business_customers','default_due_days','UPDATE'),false,'and members hold no column to update');
set local role authenticated;
select set_config('request.jwt.claim.sub','a7122222-2222-2222-2222-222222222222',true);
select throws_ok($$update public.business_customers set credit_limit=999999 where id=current_setting('test.bc')::uuid$$,'42501',null,'A cashier cannot raise a credit limit through the table');
select set_config('request.jwt.claim.sub','a7111111-1111-1111-1111-111111111111',true);
select throws_ok($$update public.business_customers set is_archived=true where id=current_setting('test.bc')::uuid$$,'42501',null,'Nor can the owner bypass the function');
select lives_ok($$select public.mutate_customer_profile('a7140000-0000-4000-8000-000000000002',current_setting('test.bc')::uuid,'archive','{}')$$,'The owner still archives through the function');
select * from finish();
rollback;
