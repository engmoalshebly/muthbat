begin;
select plan(24);
insert into auth.users(instance_id,id,aud,role,email,phone,phone_confirmed_at,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
values
('00000000-0000-0000-0000-000000000000','67111111-1111-4111-8111-111111111111','authenticated','authenticated','Owner-67@example.test','96776700001',now(),'unused',now(),'{}','{"display_name":"Owner"}',now(),now()),
('00000000-0000-0000-0000-000000000000','67222222-1111-4111-8111-222222222222','authenticated','authenticated','Accountant-67@example.test','96776700002',now(),'unused',now(),'{}','{"display_name":"Accountant"}',now(),now()),
('00000000-0000-0000-0000-000000000000','67333333-1111-4111-8111-333333333333','authenticated','authenticated','Cashier-67@example.test','96776700003',now(),'unused',now(),'{}','{"display_name":"Cashier"}',now(),now()),
('00000000-0000-0000-0000-000000000000','67444444-1111-4111-8111-444444444444','authenticated','authenticated','Outsider-67@example.test','96776700004',now(),'unused',now(),'{}','{"display_name":"Outsider"}',now(),now()),
('00000000-0000-0000-0000-000000000000','67555555-1111-4111-8111-555555555555','authenticated','authenticated','Removed-67@example.test','96776700005',now(),'unused',now(),'{}','{"display_name":"Removed"}',now(),now());

set local role authenticated;
select set_config('request.jwt.claim.sub','67111111-1111-4111-8111-111111111111',true);
select set_config('test.b',public.create_business('Cash shop','retail','YER')::text,true);
reset role;
insert into public.business_members(business_id,user_id,role,status) values
(current_setting('test.b')::uuid,'67222222-1111-4111-8111-222222222222','accountant','active'),(current_setting('test.b')::uuid,'67333333-1111-4111-8111-333333333333','cashier','active'),(current_setting('test.b')::uuid,'67555555-1111-4111-8111-555555555555','accountant','removed');
-- The app's own preset code, opened by the store before its first expense.
set local role authenticated;
select lives_ok($$select public.create_chart_account(current_setting('test.b')::uuid,'5200','My costs','expense')$$,'The store opened 5200 itself');
select lives_ok($$select public.record_store_cash_entry(current_setting('test.b')::uuid,'expense','rent',100,'YER','cash','note',current_date,'67e00000-0000-4000-8000-000000000001')$$,'Owner records an expense');
select is(public.record_store_cash_entry(current_setting('test.b')::uuid,'expense','rent',100,'YER','cash','note',current_date,'67e00000-0000-4000-8000-000000000001'),(select id from public.store_cash_entries),'A repeated request returns the same entry');
select is((select count(*)::int from public.store_cash_entries),1,'and records nothing twice');
select throws_ok($$select public.record_store_cash_entry(current_setting('test.b')::uuid,'expense','rent',90,'YER','cash','note',current_date,'67e00000-0000-4000-8000-000000000001')$$,'22023',null,'The same id with another amount is refused');
select lives_ok($$select public.record_store_cash_entry(current_setting('test.b')::uuid,'income','sales',500,'YER','cash','note',current_date,'67e00000-0000-4000-8000-000000000002')$$,'Owner records cash sales');
select lives_ok($$select public.record_store_cash_entry(current_setting('test.b')::uuid,'expense','goods',250,'YER','cash','note',current_date,'67e00000-0000-4000-8000-000000000003')$$,'Owner records a purchase');
select is((select string_agg(a.account_code||':'||(l.debit_amount-l.credit_amount)::int,',' order by j.entry_number,l.line_number)
  from public.journal_entry_lines l join public.journal_entries j on j.id=l.journal_entry_id join public.chart_of_accounts a on a.id=l.account_id),
  '5200:100,1000:-100,1000:500,4000:-500,5000:250,1000:-250','Each entry is posted to its accounts');
select throws_ok($$select public.record_store_cash_entry(current_setting('test.b')::uuid,'expense','sales',100,'YER','cash','note',current_date,'67e00000-0000-4000-8000-000000000009')$$,'23514',null,'An income category is not an expense');
select throws_ok($$select public.record_store_cash_entry(current_setting('test.b')::uuid,'expense','rent',0,'YER','cash','note',current_date,'67e00000-0000-4000-8000-000000000009')$$,'22023',null,'Zero is refused');
select throws_ok($$select public.record_store_cash_entry(current_setting('test.b')::uuid,'expense','rent',1.123,'YER','cash','note',current_date,'67e00000-0000-4000-8000-000000000009')$$,null,null,'More decimals than the currency has are refused');
select throws_ok($$select public.record_store_cash_entry(current_setting('test.b')::uuid,'expense','rent',100,'USD','cash','note',current_date,'67e00000-0000-4000-8000-000000000009')$$,'22023',null,'A currency the store does not use is refused');
select throws_ok($$select public.record_store_cash_entry(current_setting('test.b')::uuid,'expense','rent',100,'YER','cash','note',current_date+5,'67e00000-0000-4000-8000-000000000009')$$,'22023',null,'A future date is refused');
select throws_ok($$insert into public.store_cash_entries(business_id) values(current_setting('test.b')::uuid)$$,'42501',null,'No direct writes');
select set_config('request.jwt.claim.sub','67333333-1111-4111-8111-333333333333',true);
select lives_ok($$select public.record_store_cash_entry(current_setting('test.b')::uuid,'expense','rent',30,'YER','cash','note',current_date,'67e00000-0000-4000-8000-000000000004')$$,'A cashier records an expense');
select is((select sum(amount)::int from public.store_cash_entries),30,'and sees only their own');
select is((select count(*)::int from public.journal_entries)+(select count(*)::int from public.journal_entry_lines),0,'and no journals');
select throws_ok($$select public.void_store_cash_entry(current_setting('test.b')::uuid,'67e00000-0000-4000-8000-000000000004','mistake')$$,'42501',null,'and cannot cancel');
select set_config('request.jwt.claim.sub','67222222-1111-4111-8111-222222222222',true);
select is((select count(*)::int from public.store_cash_entries),4,'The accountant sees all');
select lives_ok($$select public.void_store_cash_entry(current_setting('test.b')::uuid,'67e00000-0000-4000-8000-000000000001','mistake'); select public.void_store_cash_entry(current_setting('test.b')::uuid,'67e00000-0000-4000-8000-000000000001','mistake')$$,'and cancels one, twice without harm');
select is((select sum(l.debit_amount-l.credit_amount)::int from public.journal_entry_lines l join public.chart_of_accounts a on a.id=l.account_id where a.account_code='5200'),30,'Cancelling takes the expense out of the books');
select set_config('request.jwt.claim.sub','67444444-1111-4111-8111-444444444444',true);
select throws_ok($$select public.record_store_cash_entry(current_setting('test.b')::uuid,'expense','rent',100,'YER','cash','note',current_date,'67e00000-0000-4000-8000-000000000009')$$,'42501',null,'An outsider cannot record');
select set_config('request.jwt.claim.sub','67555555-1111-4111-8111-555555555555',true);
select throws_ok($$select public.record_store_cash_entry(current_setting('test.b')::uuid,'expense','rent',100,'YER','cash','note',current_date,'67e00000-0000-4000-8000-000000000009')$$,'42501',null,'nor someone removed');
select is((select count(*)::int from public.store_cash_entries),0,'who sees nothing');
select * from finish();
rollback;
