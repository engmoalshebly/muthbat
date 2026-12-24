begin;
select plan(40);
insert into auth.users(instance_id,id,aud,role,email,phone,phone_confirmed_at,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
values
('00000000-0000-0000-0000-000000000000','68111111-1111-4111-8111-111111111111','authenticated','authenticated','Owner-68@example.test','96776800001',now(),'unused',now(),'{}','{"display_name":"Owner"}',now(),now()),
('00000000-0000-0000-0000-000000000000','68222222-1111-4111-8111-222222222222','authenticated','authenticated','Worker-68@example.test','96776800002',now(),'unused',now(),'{}','{"display_name":"Worker"}',now(),now()),
('00000000-0000-0000-0000-000000000000','68333333-1111-4111-8111-333333333333','authenticated','authenticated','Owner2-68@example.test','96776800003',now(),'unused',now(),'{}','{"display_name":"Owner2"}',now(),now()),
('00000000-0000-0000-0000-000000000000','68444444-1111-4111-8111-444444444444','authenticated','authenticated','Outsider-68@example.test','96776800004',now(),'unused',now(),'{}','{"display_name":"Outsider"}',now(),now()),
('00000000-0000-0000-0000-000000000000','68555555-1111-4111-8111-555555555555','authenticated','authenticated','Admin-68@example.test','96776800005',now(),'unused',now(),'{}','{"display_name":"Admin"}',now(),now());

set local role authenticated;
select set_config('request.jwt.claim.sub','68333333-1111-4111-8111-333333333333',true);
select set_config('test.b2',public.create_business('Second shop','retail','YER')::text,true);
select set_config('request.jwt.claim.sub','68111111-1111-4111-8111-111111111111',true);
select set_config('test.b',public.create_business('Team shop','retail','YER')::text,true);
select throws_ok($$select public.invite_store_member(current_setting('test.b')::uuid,'+96776800001','Worker','cashier')$$,'22023','own_phone','The owner cannot invite themselves');
select throws_ok($$select public.invite_store_member(current_setting('test.b')::uuid,'+96776800002','Worker','owner')$$,'22023','invalid_role','No second owner');
select throws_ok($$select public.invite_store_member(current_setting('test.b')::uuid,'+96776800002','Worker','viewer')$$,'22023','invalid_role','Only the roles on offer');
select set_config('test.i',public.invite_store_member(current_setting('test.b')::uuid,'+96776800002','Worker','cashier')::text,true);
select lives_ok($$select public.invite_store_member(current_setting('test.b')::uuid,'+967768999999','Stranger','cashier')$$,'A number without an account is invited the same way');
select is(jsonb_array_length(public.store_team(current_setting('test.b')::uuid)->'invites'),2,'Both show as waiting, with nothing to tell them apart');
select is((select count(*)::int from jsonb_array_elements(public.store_team(current_setting('test.b')::uuid)->'invites') x where (select array_agg(k order by k) from jsonb_object_keys(x) k)<>array['expires_at','id','name','phone','role']),0,'and no hint about registration');
select set_config('request.jwt.claim.sub','68444444-1111-4111-8111-444444444444',true);
select is((select count(*)::int from public.my_store_invites()),0,'Someone else has no invitation');
select throws_ok($$select public.respond_store_invite(current_setting('test.i')::uuid,true)$$,'42501',null,'and cannot take this one');
select throws_ok($$select public.invite_store_member(current_setting('test.b')::uuid,'+96776800002','Worker','cashier')$$,'42501',null,'An outsider cannot invite');
select throws_ok($$select public.store_team(current_setting('test.b')::uuid)$$,'42501',null,'nor list the team');
select throws_ok($$select public.cancel_store_invite(current_setting('test.i')::uuid)$$,'42501',null,'nor cancel');
select set_config('request.jwt.claim.sub','68222222-1111-4111-8111-222222222222',true);
select is((select data->>'workspace' from public.notifications where entity_type='store_invite' and entity_id::text=current_setting('test.i')),'customer','The invitation reaches the inbox every account has');
select is((select store_name||':'||role from public.my_store_invites()),'Team shop:cashier','The worker sees who invited them');
select is((select count(*)::int from public.business_members)+(select count(*)::int from public.businesses),0,'but nothing of the store yet');
select is(public.respond_store_invite(current_setting('test.i')::uuid,true),current_setting('test.b')::uuid,'The worker accepts');
select is(public.respond_store_invite(current_setting('test.i')::uuid,true),current_setting('test.b')::uuid,'A repeated answer is the same');
select is((select role::text from public.business_members),'cashier','The worker reads their own membership only');
select is((select count(*)::int from public.businesses),1,'and the store');
select set_config('test.bc',public.create_business_customer_direct(current_setting('test.b')::uuid,'Buyer')::text,true);
select lives_ok($$select public.create_ledger_entry(p_business_customer_id=>current_setting('test.bc')::uuid,p_entry_type=>'debt',p_amount=>50,p_description=>'debt',p_occurred_at=>now(),p_client_request_id=>'68e00000-0000-4000-8000-000000000001',p_currency_code=>'YER')$$,'A cashier records a debt');
select throws_ok($$select public.reverse_ledger_entry((select id from public.ledger_entries limit 1),'no','68e00000-0000-4000-8000-000000000002')$$,'42501',null,'but cannot reverse one');
select throws_ok($$select public.archive_business_customer(current_setting('test.bc')::uuid)$$,'42501',null,'nor archive a customer');
select throws_ok($$select public.invite_store_member(current_setting('test.b')::uuid,'+96776800005','Worker','cashier')$$,'42501',null,'nor invite');
select throws_ok($$select public.update_store_member(current_setting('test.b')::uuid,'68222222-1111-4111-8111-222222222222','admin','active')$$,'42501',null,'nor raise their own role');
select set_config('request.jwt.claim.sub','68111111-1111-4111-8111-111111111111',true);
select throws_ok($$select public.invite_store_member(current_setting('test.b')::uuid,'+96776800002','Worker','cashier')$$,'23505','already_member','A member is not invited twice');
select lives_ok($$select public.update_store_member(current_setting('test.b')::uuid,'68222222-1111-4111-8111-222222222222','admin','active')$$,'The owner changes the role');
select set_config('request.jwt.claim.sub','68222222-1111-4111-8111-222222222222',true);
select throws_ok($$select public.invite_store_member(current_setting('test.b')::uuid,'+96776800005','Worker','cashier')$$,'42501',null,'An admin does not manage the team');
select throws_ok($$select public.update_store_member(current_setting('test.b')::uuid,'68111111-1111-4111-8111-111111111111','cashier','removed')$$,'42501',null,'and cannot touch the owner');
select set_config('request.jwt.claim.sub','68111111-1111-4111-8111-111111111111',true);
select throws_ok($$select public.update_store_member(current_setting('test.b')::uuid,'68111111-1111-4111-8111-111111111111','cashier','removed')$$,'P0002',null,'The owner is not a staff member to remove');
select lives_ok($$select public.update_store_member(current_setting('test.b')::uuid,'68222222-1111-4111-8111-222222222222','cashier','suspended')$$,'The owner suspends the worker');
select set_config('request.jwt.claim.sub','68222222-1111-4111-8111-222222222222',true);
select is((select count(*)::int from public.businesses)+(select count(*)::int from public.ledger_entries)+(select count(*)::int from public.business_customers)+(select count(*)::int from public.business_members),0,'who loses everything at once');
select set_config('request.jwt.claim.sub','68111111-1111-4111-8111-111111111111',true);
select lives_ok($$select public.update_store_member(current_setting('test.b')::uuid,'68222222-1111-4111-8111-222222222222','cashier','removed')$$,'The owner removes them');
select throws_ok($$select public.update_store_member(current_setting('test.b')::uuid,'68222222-1111-4111-8111-222222222222','cashier','active')$$,'P0002',null,'Someone removed needs a new invitation');
select set_config('test.i3',public.invite_store_member(current_setting('test.b')::uuid,'+96776800003','Two','cashier')::text,true);
select set_config('request.jwt.claim.sub','68333333-1111-4111-8111-333333333333',true);
select throws_ok($$select public.respond_store_invite(current_setting('test.i3')::uuid,true)$$,'55000','owns_a_store','A store owner cannot join another store');
select is(public.respond_store_invite(current_setting('test.i3')::uuid,false),null,'but can refuse');
select throws_ok($$select public.invite_store_member(current_setting('test.b')::uuid,'+96776800004','X Y','cashier')$$,'42501',null,'Another owner cannot invite to this store');
select set_config('request.jwt.claim.sub','68111111-1111-4111-8111-111111111111',true);
select set_config('test.i4',public.invite_store_member(current_setting('test.b')::uuid,'+96776800004','Late','cashier')::text,true);
reset role;
update public.business_member_invites set expires_at=now()-interval '1 minute' where id=current_setting('test.i4')::uuid;
set local role authenticated;
select set_config('request.jwt.claim.sub','68444444-1111-4111-8111-444444444444',true);
select throws_ok($$select public.respond_store_invite(current_setting('test.i4')::uuid,true)$$,'55000','invite_expired','A late answer is refused');
select throws_ok($$select * from public.business_member_invites$$,'42501',null,'The invitations table is closed');
select set_config('request.jwt.claim.sub','68111111-1111-4111-8111-111111111111',true);
select set_config('test.i5',public.invite_store_member(current_setting('test.b')::uuid,'+96776800005','Gone','cashier')::text,true);
reset role;
select lives_ok($$select public.service_close_user_account('68111111-1111-4111-8111-111111111111')$$,'The owner closes the account');
select is((select count(*)::int from public.business_member_invites where business_id=current_setting('test.b')::uuid and status='pending' and id<>current_setting('test.i4')::uuid),0,'Open invitations are cancelled');
set local role authenticated;
select set_config('request.jwt.claim.sub','68555555-1111-4111-8111-555555555555',true);
select is((select count(*)::int from public.my_store_invites()),0,'and disappear for the person invited');
select * from finish();
rollback;
