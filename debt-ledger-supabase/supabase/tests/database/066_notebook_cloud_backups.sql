begin;
select plan(14);
insert into auth.users(instance_id,id,aud,role,email,phone,phone_confirmed_at,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
values
('00000000-0000-0000-0000-000000000000','66111111-1111-4111-8111-111111111111','authenticated','authenticated','Owner-66@example.test','96776600001',now(),'unused',now(),'{}','{"display_name":"Owner"}',now(),now()),
('00000000-0000-0000-0000-000000000000','66222222-1111-4111-8111-222222222222','authenticated','authenticated','Other-66@example.test','96776600002',now(),'unused',now(),'{}','{"display_name":"Other"}',now(),now());

set local role service_role;
select lives_ok($$select public.service_save_notebook_backup('66111111-1111-4111-8111-111111111111','66d00000-0000-4000-8000-000000000001','Phone',repeat('a',64),1,5,decode(repeat('ab',40),'hex'),1::smallint)$$,'The function saves a copy');
select lives_ok($$select public.service_save_notebook_backup('66111111-1111-4111-8111-111111111111','66d00000-0000-4000-8000-000000000001','Phone',repeat('a',64),1,8,decode(repeat('ab',40),'hex'),1::smallint)$$,'A second copy the same day');
reset role;
select is((select count(*)::int from private.notebook_backups where user_id='66111111-1111-4111-8111-111111111111'),1,'replaces the first');
select is((select entry_count from private.notebook_backups where user_id='66111111-1111-4111-8111-111111111111'),8,'and keeps the newer content');
update private.notebook_backups set backup_day=backup_day-1;
insert into private.notebook_backups(user_id,device_id,backup_day,fingerprint,notebook_count,entry_count,ciphertext,key_version,saved_at)
select '66111111-1111-4111-8111-111111111111','66d00000-0000-4000-8000-000000000001',current_date-n,repeat('a',64),1,1,decode(repeat('ab',40),'hex'),1,now()-make_interval(days=>n) from generate_series(3,12) n;
set local role service_role;
select lives_ok($$select public.service_save_notebook_backup('66111111-1111-4111-8111-111111111111','66d00000-0000-4000-8000-000000000001','Phone',repeat('a',64),1,9,decode(repeat('ab',40),'hex'),1::smallint)$$,'Saves again after many days');
reset role;
select is((select count(*)::int from private.notebook_backups where user_id='66111111-1111-4111-8111-111111111111'),7,'Seven days are kept');
select is((select max(entry_count) from private.notebook_backups where user_id='66111111-1111-4111-8111-111111111111'),9,'including the newest');
select set_config('test.copy',(select id::text from private.notebook_backups order by saved_at desc limit 1),true);
set local role authenticated;
select set_config('request.jwt.claim.sub','66111111-1111-4111-8111-111111111111',true);
select is((select count(*)::int from public.my_notebook_backups()),7,'The owner lists their copies');
select throws_ok($$select public.service_save_notebook_backup('66111111-1111-4111-8111-111111111111','66d00000-0000-4000-8000-000000000001','Phone',repeat('a',64),1,5,decode(repeat('ab',40),'hex'),1::smallint)$$,'42501',null,'An account cannot write a copy directly');
select throws_ok($$select * from private.notebook_backups$$,'42501',null,'nor read the table');
select set_config('request.jwt.claim.sub','66222222-1111-4111-8111-222222222222',true);
select is((select count(*)::int from public.my_notebook_backups())+public.delete_my_notebook_backups(),0,'Another account sees and deletes nothing');
set local role service_role;
select is((select count(*)::int from public.service_read_notebook_backup('66222222-1111-4111-8111-222222222222',current_setting('test.copy')::uuid)),0,'nor opens the copy by its id');
select lives_ok($$select public.service_close_user_account('66111111-1111-4111-8111-111111111111')$$,'Closing the account');
reset role;
select is((select count(*)::int from private.notebook_backups where user_id='66111111-1111-4111-8111-111111111111'),0,'removes its copies');
select * from finish();
rollback;
