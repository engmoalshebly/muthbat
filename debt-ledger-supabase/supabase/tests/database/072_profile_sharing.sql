-- 072_profile_sharing.sql
-- A linked store sees the customer's account name, photo and city only while
-- the customer allows it, and only the store the customer is linked to.
begin;
select plan(54);
insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
values
('00000000-0000-0000-0000-000000000000','a7211111-1111-1111-1111-111111111111','authenticated','authenticated','share-owner@example.test','unused',now(),'{}','{"display_name":"Owner"}',now(),now()),
('00000000-0000-0000-0000-000000000000','a7222222-2222-2222-2222-222222222222','authenticated','authenticated','share-viewer@example.test','unused',now(),'{}','{"display_name":"Viewer"}',now(),now()),
('00000000-0000-0000-0000-000000000000','a7233333-3333-3333-3333-333333333333','authenticated','authenticated','share-other@example.test','unused',now(),'{}','{"display_name":"Other"}',now(),now()),
('00000000-0000-0000-0000-000000000000','a7244444-4444-4444-4444-444444444444','authenticated','authenticated','share-customer@example.test','unused',now(),'{}','{"display_name":"Account"}',now(),now());
update public.profiles set customer_display_name='محمد', customer_city='صنعاء', city='عدن',
  avatar_path='a7244444-4444-4444-4444-444444444444/avatar-1.jpg' where id='a7244444-4444-4444-4444-444444444444';
insert into storage.objects(bucket_id,name) values
  ('avatars','a7244444-4444-4444-4444-444444444444/avatar-1.jpg'),
  ('avatars','a7244444-4444-4444-4444-444444444444/old.jpg');

create function pg_temp.act_as(p_user text) returns void language sql as $$
  select set_config('request.jwt.claim.sub',p_user,true) $$;
create function pg_temp.owner() returns text language sql as $$ select 'a7211111-1111-1111-1111-111111111111' $$;
create function pg_temp.customer() returns text language sql as $$ select 'a7244444-4444-4444-4444-444444444444' $$;
create function pg_temp.photos() returns int language sql as $$
  select count(*)::int from storage.objects where bucket_id='avatars' and name like 'a7244444-%' $$;
create function pg_temp.seen() returns jsonb language sql as $$
  select public.store_customer_profile(current_setting('t.bc')::uuid) $$;
grant execute on all functions in schema pg_temp to authenticated;

select set_config('t.c',(select id::text from public.customers where user_id=pg_temp.customer()::uuid),true);
set local role authenticated;
select pg_temp.act_as('a7233333-3333-3333-3333-333333333333');
select set_config('t.other_biz',public.create_business('Other shop','retail','YER')::text,true);
select pg_temp.act_as(pg_temp.owner());
select set_config('t.biz',public.create_business('Sharing shop','retail','YER')::text,true);
select set_config('t.bc',public.add_business_customer(current_setting('t.biz')::uuid,current_setting('t.c')::uuid,'Mohammed',null)::text,true);
reset role;
insert into public.business_members(business_id,user_id,role)
values(current_setting('t.biz')::uuid,'a7222222-2222-2222-2222-222222222222','viewer');
update public.business_customers set link_status='linked' where id=current_setting('t.bc')::uuid;

-- 1. Before an answer
set local role authenticated;
select pg_temp.act_as(pg_temp.customer());
select is(public.my_profile_sharing(),'{"answered":false,"shared":false}'::jsonb,'Nothing is shared before an answer');
select pg_temp.act_as(pg_temp.owner());
select is(pg_temp.seen(),'{"shared":false}'::jsonb,'A linked store sees nothing before permission');
select is(pg_temp.photos(),0,'and cannot read the photo');

-- 2. The answer
select pg_temp.act_as(pg_temp.customer());
select throws_ok($$select public.set_profile_sharing(null,'2026-12-26')$$,'22023',null,'An answer is required');
select throws_ok($$select public.set_profile_sharing(true,null)$$,'22023',null,'and so is the text the person read');
select throws_ok($$select public.set_profile_sharing(true,'  ')$$,'22023',null,'which cannot be blank');
select lives_ok($$select public.set_profile_sharing(true,'2026-12-26')$$,'The customer allows it');
select is(public.my_profile_sharing(),'{"answered":true,"shared":true}'::jsonb,'The answer is kept');
select is(public.export_my_data()->'profile_sharing'->>'shared','true','The export has the permission');
select ok(public.export_my_data()->'profile_sharing'->>'granted_at' is not null,'and when it was given');
select ok(public.export_my_data() ?& array['profile','owned_businesses','linked_shops','entries','disputes','shop_requests','support_requests','reports','notification_preferences'],'and everything it had before');

-- 3. Who sees it
select pg_temp.act_as(pg_temp.owner());
select is(pg_temp.seen(),jsonb_build_object('shared',true,'account_name','محمد','city','صنعاء','avatar_path',pg_temp.customer()||'/avatar-1.jpg'),'The store sees the name, city and photo path once allowed, and nothing else');
select is(pg_temp.photos(),1,'and can read the current photo only');
select pg_temp.act_as('a7222222-2222-2222-2222-222222222222');
select is(pg_temp.seen()->>'city','صنعاء','A colleague in the store sees it too');
select is(pg_temp.photos(),1,'with the photo');
select pg_temp.act_as('a7233333-3333-3333-3333-333333333333');
select throws_ok($$select pg_temp.seen()$$,'42501',null,'Another store is refused');
select is(pg_temp.photos(),0,'and cannot read the photo');
select throws_ok($$select public.store_customer_profile('00000000-0000-4000-8000-000000000001')$$,'42501',null,'An unknown customer gets the same refusal');
select pg_temp.act_as(pg_temp.customer());
select throws_ok($$select pg_temp.seen()$$,'42501',null,'The customer does not use the store function');
select is(pg_temp.photos(),2,'and still reads their own files');
reset role;
update public.business_members set status='removed' where user_id='a7222222-2222-2222-2222-222222222222';
set local role authenticated;
select pg_temp.act_as('a7222222-2222-2222-2222-222222222222');
select throws_ok($$select pg_temp.seen()$$,'42501',null,'Someone who left the store is refused');
select is(pg_temp.photos(),0,'and loses the photo');

-- 4. What stops it
reset role;
update public.business_customers set link_status='pending' where id=current_setting('t.bc')::uuid;
set local role authenticated;
select pg_temp.act_as(pg_temp.owner());
select is(pg_temp.seen(),'{"shared":false}'::jsonb,'A link that went back to pending shows nothing');
select is(pg_temp.photos(),0,'and hides the photo');
reset role;
update public.business_customers set link_status='linked',is_archived=true where id=current_setting('t.bc')::uuid;
set local role authenticated;
select is(pg_temp.seen(),'{"shared":false}'::jsonb,'An archived customer shows nothing');
select is(pg_temp.photos(),0,'and hides the photo');
reset role;
update public.business_customers set is_archived=false where id=current_setting('t.bc')::uuid;
update public.businesses set status='closed' where id=current_setting('t.biz')::uuid;
set local role authenticated;
select is(pg_temp.seen(),'{"shared":false}'::jsonb,'A closed store sees nothing');
select is(pg_temp.photos(),0,'and hides the photo');
reset role;
update public.businesses set status='active' where id=current_setting('t.biz')::uuid;
set local role authenticated;
select is(pg_temp.seen()->>'shared','true','Everything back in place shows it again');

-- 5. Withdrawing
select pg_temp.act_as(pg_temp.customer());
select lives_ok($$select public.set_profile_sharing(false,'2026-12-26')$$,'The customer withdraws it');
select is(public.my_profile_sharing(),'{"answered":true,"shared":false}'::jsonb,'The answer is now no');
select pg_temp.act_as(pg_temp.owner());
select is(pg_temp.seen(),'{"shared":false}'::jsonb,'The store sees nothing at once');
select is(pg_temp.photos(),0,'and hides the photo');
reset role;
select ok((select granted_at is not null and withdrawn_at is not null from private.customer_profile_sharing where user_id=pg_temp.customer()::uuid),'Both times are kept');

-- 6. Repeating an answer does not move its time
update private.customer_profile_sharing set withdrawn_at='2026-01-01' where user_id=pg_temp.customer()::uuid;
set local role authenticated;
select pg_temp.act_as(pg_temp.customer());
select lives_ok($$select public.set_profile_sharing(false,'2026-12-26')$$,'The same answer again is accepted');
reset role;
select is((select withdrawn_at from private.customer_profile_sharing where user_id=pg_temp.customer()::uuid),'2026-01-01'::timestamptz,'without a new time');
set local role authenticated;
select lives_ok($$select public.set_profile_sharing(true,'2026-12-26')$$,'It can be allowed again');
reset role;
select is((select withdrawn_at from private.customer_profile_sharing where user_id=pg_temp.customer()::uuid),null,'which clears the withdrawal');

-- A choice made offline earlier never undoes a newer one
reset role;
update private.customer_profile_sharing set decided_at=now()-interval '1 day' where user_id=pg_temp.customer()::uuid;
set local role authenticated;
select pg_temp.act_as(pg_temp.customer());
select is(public.set_profile_sharing(false,'2026-12-26'),false,'The person says no now');
select is(public.set_profile_sharing(true,'2026-12-26',172800),false,'A yes from two days ago is passed over, and the answer says so');
select is(public.my_profile_sharing()->>'shared','false','so stores still see nothing');
reset role;
update private.customer_profile_sharing set decided_at=now()-interval '3 days' where user_id=pg_temp.customer()::uuid;
set local role authenticated;
select is(public.set_profile_sharing(true,'2026-12-26',172800),true,'The same yes counts when nothing newer was said');
reset role;
select is((select decided_at from private.customer_profile_sharing where user_id=pg_temp.customer()::uuid),now()-interval '2 days','and is dated when it was made');
set local role authenticated;
select is(public.set_profile_sharing(true,'2026-12-26',-86400),true,'A choice from the future is taken as made now');
reset role;
select is((select decided_at from private.customer_profile_sharing where user_id=pg_temp.customer()::uuid),now(),'not later');

-- 7. Without a customer name, the account name; the merchant's city never
update public.profiles set customer_display_name=null, customer_city=null where id=pg_temp.customer()::uuid;
set local role authenticated;
select pg_temp.act_as(pg_temp.owner());
select is(pg_temp.seen()->>'account_name','Account','The account name stands in for a missing customer name');
select is(pg_temp.seen()->>'city',null,'The city of the person''s own store is not shown');

-- 8. Closing the account
reset role;
set local role service_role;
select lives_ok($$select public.service_close_user_account('a7244444-4444-4444-4444-444444444444')$$,'The customer closes the account');
reset role;
select is((select count(*)::int from private.customer_profile_sharing where user_id=pg_temp.customer()::uuid),0,'Closing the account removes the permission');
set local role authenticated;
select pg_temp.act_as(pg_temp.customer());
select throws_ok($$select public.set_profile_sharing(true,'2026-12-26')$$,'42501',null,'and it cannot be given again');

-- 9. Grants
reset role;
select ok(not has_function_privilege('anon','public.store_customer_profile(uuid)','execute')
  and not has_function_privilege('anon','public.my_profile_sharing()','execute')
  and not has_function_privilege('anon','public.set_profile_sharing(boolean,text,integer)','execute'),'Visitors cannot call any of it');
select ok(not has_function_privilege('authenticated','private.shared_customer_user(uuid)','execute'),'Nor can users ask who owns a customer record');
select ok(not has_table_privilege('authenticated','private.customer_profile_sharing','select'),'or read the table');
select ok((select relrowsecurity from pg_class where oid='private.customer_profile_sharing'::regclass),'which also has row security');
select * from finish();
rollback;
