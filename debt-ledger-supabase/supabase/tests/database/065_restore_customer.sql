begin;
select plan(9);
insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
values
('00000000-0000-0000-0000-000000000000','96511111-1111-1111-1111-111111111111','authenticated','authenticated','restore-owner@example.test','unused',now(),'{}','{"display_name":"Owner"}',now(),now()),
('00000000-0000-0000-0000-000000000000','96522222-2222-2222-2222-222222222222','authenticated','authenticated','restore-customer@example.test','unused',now(),'{}','{"display_name":"Customer"}',now(),now()),
('00000000-0000-0000-0000-000000000000','96533333-3333-3333-3333-333333333333','authenticated','authenticated','restore-other@example.test','unused',now(),'{}','{"display_name":"Other"}',now(),now());
select set_config('test.customer',(select id::text from public.customers where user_id='96522222-2222-2222-2222-222222222222'),true);
set local role authenticated;
select set_config('request.jwt.claim.sub','96511111-1111-1111-1111-111111111111',true);
select set_config('test.business',public.create_business('Restore shop','retail','YER')::text,true);
select set_config('test.bc',public.add_business_customer(current_setting('test.business')::uuid,current_setting('test.customer')::uuid,'Kept name',500)::text,true);

select lives_ok($$select public.mutate_customer_profile('96540000-0000-4000-8000-000000000001',current_setting('test.bc')::uuid,'archive','{}')$$,'Owner archives');
select is((select is_archived from public.business_customers where id=current_setting('test.bc')::uuid),true,'Customer is archived');

select set_config('request.jwt.claim.sub','96533333-3333-3333-3333-333333333333',true);
select throws_ok($$select public.mutate_customer_profile('96540000-0000-4000-8000-000000000002',current_setting('test.bc')::uuid,'restore','{}')$$,'42501','Owner permission required','Another account cannot restore');

select set_config('request.jwt.claim.sub','96511111-1111-1111-1111-111111111111',true);
select is(public.mutate_customer_profile('96540000-0000-4000-8000-000000000003',current_setting('test.bc')::uuid,'restore','{}')->>'restored','true','Owner restores');
select is((select is_archived from public.business_customers where id=current_setting('test.bc')::uuid),false,'Customer is active again');
-- Members cannot read the limit from the table, so this check runs as its owner.
reset role;
select is((select local_display_name||':'||credit_limit::int from public.business_customers where id=current_setting('test.bc')::uuid),'Kept name:500','Restoring keeps the name and the limit');
set local role authenticated;

-- A repeated request returns its first answer and does not undo later work.
select lives_ok($$select public.mutate_customer_profile('96540000-0000-4000-8000-000000000004',current_setting('test.bc')::uuid,'archive','{}')$$,'Owner archives again');
select is(public.mutate_customer_profile('96540000-0000-4000-8000-000000000003',current_setting('test.bc')::uuid,'restore','{}')->>'restored','true','A repeated restore is answered from its receipt');
select is((select is_archived from public.business_customers where id=current_setting('test.bc')::uuid),true,'and does not bring the customer back');
select * from finish();
rollback;
