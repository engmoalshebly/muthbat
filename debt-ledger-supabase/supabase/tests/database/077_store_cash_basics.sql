-- 077_store_cash_basics.sql
-- Payee, recorder's name, receipt and amendment of a store's cash entries. An
-- amendment is a reversing journal and a replacement, together or not at all.
begin;
select plan(72);

insert into auth.users(instance_id,id,aud,role,email,phone,phone_confirmed_at,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
select '00000000-0000-0000-0000-000000000000', ('76' || n || '11111-1111-4111-8111-111111111111')::uuid, 'authenticated', 'authenticated',
       'user-76-' || n || '@example.test', '9677760000' || n, now(), 'unused', now(), '{}', jsonb_build_object('display_name', name), now(), now()
  from (values (1,'Owner'),(2,'Accountant'),(3,'Cashier profile'),(4,'Second cashier'),(5,'Removed'),(6,'Outsider')) u(n, name);

create function pg_temp.act_as(n int) returns void language sql as $$
  select set_config('request.jwt.claim.sub', '76' || n || '11111-1111-4111-8111-111111111111', true),
         set_config('request.jwt.claims', json_build_object('sub', '76' || n || '11111-1111-4111-8111-111111111111', 'role', 'authenticated')::text, true);
$$;
create function pg_temp.b() returns uuid language sql as $$ select current_setting('t.b')::uuid $$;
create function pg_temp.req(n int) returns uuid language sql as $$
  select ('76e00000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
-- The store's own day, which is not always the server's.
create function pg_temp.today() returns date language sql as $$
  select (now() at time zone current_setting('t.zone'))::date $$;
-- The call the released app makes: nine named arguments.
create function pg_temp.old_record(n int, p_category text, p_amount numeric, p_date date default pg_temp.today()) returns uuid language sql as $$
  select public.record_store_cash_entry(p_business_id := pg_temp.b(), p_kind := 'expense', p_category := p_category, p_amount := p_amount,
    p_currency_code := 'YER', p_payment_method := 'cash', p_note := 'note', p_entry_date := p_date, p_client_request_id := pg_temp.req(n)) $$;
create function pg_temp.amend(p_from int, p_to int, p_amount numeric, p_category text default 'rent', p_receipt text default 'keep',
  p_date date default pg_temp.today(), p_payee text default null) returns uuid language sql as $$
  select public.amend_store_cash_entry(p_business_id := pg_temp.b(), p_client_request_id := pg_temp.req(p_from),
    p_new_client_request_id := pg_temp.req(p_to), p_category := p_category, p_amount := p_amount, p_currency_code := 'YER',
    p_payment_method := 'cash', p_note := 'fixed', p_payee := p_payee, p_entry_date := p_date, p_receipt := p_receipt, p_reason := 'typo') $$;
create function pg_temp.balance(p_code text) returns int language sql as $$
  select coalesce(sum(l.debit_amount - l.credit_amount), 0)::int
    from public.journal_entry_lines l
    join public.journal_entries j on j.id = l.journal_entry_id
    join public.chart_of_accounts a on a.id = l.account_id
   where j.business_id = pg_temp.b() and a.account_code = p_code $$;
create function pg_temp.journals() returns int language sql as $$
  select count(*)::int from public.journal_entries where business_id = pg_temp.b() $$;
create function pg_temp.entry(n int) returns public.store_cash_entries language sql as $$
  select * from public.store_cash_entries where business_id = pg_temp.b() and client_request_id = pg_temp.req(n) $$;

set local role authenticated;
select pg_temp.act_as(1);
select set_config('t.b', public.create_business('Cash shop 76', 'retail', 'YER')::text, true);
reset role;
select set_config('t.zone', (select timezone from public.businesses where id = pg_temp.b()), true);
insert into public.business_members(business_id,user_id,role,status) values
  (pg_temp.b(),'76211111-1111-4111-8111-111111111111','accountant','active'),
  (pg_temp.b(),'76311111-1111-4111-8111-111111111111','cashier','active'),
  (pg_temp.b(),'76411111-1111-4111-8111-111111111111','cashier','active'),
  (pg_temp.b(),'76511111-1111-4111-8111-111111111111','accountant','removed');
insert into public.business_member_invites(business_id,target_user_id,target_phone,invited_name,role,status,invited_by_user_id,expires_at,responded_at)
values (pg_temp.b(),'76311111-1111-4111-8111-111111111111','+96777600003','Invited cashier','cashier','accepted',
  '76111111-1111-4111-8111-111111111111', now() + interval '1 day', now());

-- Recording
set local role authenticated;
select pg_temp.act_as(3);
select lives_ok($$select pg_temp.old_record(1, 'rent', 100)$$, 'CB-01: the released app still records with nine arguments');
select is((pg_temp.entry(1)).created_by_name, 'Invited cashier', 'CB-02: under the name the owner invited them by');
select is((select payee is null and not has_receipt and receipt_file_id is null from pg_temp.entry(1)), true, 'CB-03: with no payee and no receipt');
select pg_temp.act_as(4);
select lives_ok($$select pg_temp.old_record(2, 'rent', 7)$$, 'CB-04: another cashier records one');
select is((pg_temp.entry(2)).created_by_name, 'Second cashier', 'CB-05: under their profile name when there was no invitation');
select pg_temp.act_as(1);
select throws_ok(format($$select public.record_store_cash_entry(%L,'expense','rent',5,'YER','cash',null,%L,%L,%L)$$,
  pg_temp.b(), pg_temp.today(), pg_temp.req(3), repeat('a', 81)), '23514', null, 'CB-06: a payee of 81 letters is refused');
select lives_ok(format($$select public.record_store_cash_entry(%L,'expense','rent',5,'YER','cash',null,%L,%L,%L,true)$$,
  pg_temp.b(), pg_temp.today(), pg_temp.req(3), ' ' || repeat('a', 80) || ' '), 'CB-07: one of 80 is accepted');
select is((select char_length(payee) || ' ' || has_receipt from pg_temp.entry(3)), '80 true', 'CB-08: and kept, trimmed, waiting for its receipt');
select is(pg_temp.balance('5200'), 112, 'CB-09: all three are in the books');

-- Amending the cashier's entry
select set_config('t.r10', pg_temp.amend(1, 10, 60, p_payee := ' Landlord ')::text, true);
select is((select id::text from pg_temp.entry(10)), current_setting('t.r10'), 'CB-10: the owner amends it and gets the replacement');
select is((select voided_at is not null and voided_by_user_id = '76111111-1111-4111-8111-111111111111' and void_reason = 'typo' from pg_temp.entry(1)),
  true, 'CB-11: the original is cancelled by the owner');
select is((pg_temp.entry(10)).replaces_entry_id, (pg_temp.entry(1)).id, 'CB-12: the replacement points at it');
select is((select amount::int || ' ' || kind || ' ' || note || ' ' || payee || ' ' || amend_reason from pg_temp.entry(10)),
  '60 expense fixed Landlord typo', 'CB-13: and carries the new details');
select is((select created_by_user_id || ' ' || created_by_name from pg_temp.entry(10)),
  '76311111-1111-4111-8111-111111111111 Invited cashier', 'CB-14: still recorded by the cashier');
select is((select posted_by_user_id from public.journal_entries where id = (pg_temp.entry(10)).journal_entry_id),
  '76111111-1111-4111-8111-111111111111'::uuid, 'CB-15: while its journal names who amended it');
select is((select reversal_of_journal_entry_id from public.journal_entries where id = (pg_temp.entry(1)).void_journal_entry_id),
  (pg_temp.entry(1)).journal_entry_id, 'CB-16: the original journal is reversed, not changed');
select is(pg_temp.balance('5200'), 72, 'CB-17: the books hold only the new amount');
select is(pg_temp.balance('1000'), -72, 'CB-18: and so does the cash box');

-- Sent again after the reply was lost
select set_config('t.journals', pg_temp.journals()::text, true);
select is(pg_temp.amend(1, 10, 60, p_payee := ' Landlord ')::text, current_setting('t.r10'), 'CB-19: the same request returns the same replacement');
select is((select count(*)::int from public.store_cash_entries where business_id = pg_temp.b()), 4, 'CB-20: with no second replacement');
select is(pg_temp.journals()::text, current_setting('t.journals'), 'CB-21: and no second reversal');
select throws_ok($$select pg_temp.amend(1, 10, 61)$$, '22023', null, 'CB-22: that id with another amount is refused');
select throws_ok($$select pg_temp.amend(2, 10, 60)$$, '22023', null, 'CB-23: and so is that id for another original');
select throws_ok($$select pg_temp.amend(2, 2, 60)$$, '22023', null, 'CB-24: or an entry replacing itself');

-- Refusals
select throws_ok($$select pg_temp.amend(1, 11, 60)$$, 'P0001', 'Entry is already cancelled', 'CB-25: an amended entry is not amended again');
select throws_ok($$select pg_temp.amend(99, 11, 60)$$, 'P0002', null, 'CB-26: nor one that does not exist');
select pg_temp.act_as(3);
select throws_ok($$select pg_temp.amend(10, 11, 60)$$, '42501', 'Not authorized', 'CB-27: the cashier cannot amend, not even their own');
select is((select string_agg(amount::int::text, ',' order by amount) from public.store_cash_entries), '60,100', 'CB-28: but still sees the original and its replacement');
select pg_temp.act_as(5);
select throws_ok($$select pg_temp.amend(10, 11, 60)$$, '42501', 'Not authorized', 'CB-29: nor can someone removed');
select pg_temp.act_as(6);
select throws_ok($$select pg_temp.amend(10, 11, 60)$$, '42501', 'Not authorized', 'CB-30: nor an outsider');

-- Another type moves the amount to another account
select pg_temp.act_as(2);
select lives_ok($$select pg_temp.amend(10, 12, 60, 'goods')$$, 'CB-31: the accountant turns rent into goods');
select is(pg_temp.balance('5200') || ' ' || pg_temp.balance('5000'), '12 60', 'CB-32: and the amount moves between the accounts');
select throws_ok($$select pg_temp.amend(12, 13, 60, 'sales')$$, '23514', null, 'CB-33: an expense stays an expense');
select is((select voided_at is null from pg_temp.entry(12)), true, 'CB-34: and a refused amendment cancels nothing');
select lives_ok($$select public.void_store_cash_entry(pg_temp.b(), pg_temp.req(12), 'mistake')$$, 'CB-35: a replacement can be cancelled');
select throws_ok($$select pg_temp.amend(12, 13, 60)$$, 'P0001', 'Entry is already cancelled', 'CB-36: and then not amended');
select is(pg_temp.balance('5000'), 0, 'CB-37: leaving nothing in the books');

-- Cash income, corrected to a bank transfer
select public.record_store_cash_entry(pg_temp.b(),'income','sales',500,'YER','cash',null,pg_temp.today(),pg_temp.req(50));
select lives_ok($$select public.amend_store_cash_entry(pg_temp.b(),pg_temp.req(50),pg_temp.req(51),'service',450,'YER','bank_transfer',null,null,pg_temp.today(),'none')$$,
  'CB-67: income is amended too, without a reason');
select is((pg_temp.entry(51)).kind, 'income', 'CB-68: and stays income');
select is((select string_agg(case l.account_id when s.bank_account_id then 'bank' when s.sales_revenue_account_id then 'sales' else 'other' end
      || ':' || (l.debit_amount - l.credit_amount)::int, ',' order by l.line_number)
    from public.journal_entry_lines l join public.business_accounting_settings s on s.business_id = pg_temp.b()
   where l.journal_entry_id = (pg_temp.entry(51)).journal_entry_id), 'bank:450,sales:-450', 'CB-69: received by the bank, not the cash box');

-- Closed books
select pg_temp.old_record(20, 'rent', 40, pg_temp.today() - 10);
reset role;
insert into public.accounting_periods(business_id,period_start,period_end,status,closed_by_user_id,closed_at)
values (pg_temp.b(), pg_temp.today() - 10, pg_temp.today() - 10, 'closed', '76111111-1111-4111-8111-111111111111', now());
set local role authenticated;
select set_config('t.journals', pg_temp.journals()::text, true);
select throws_like($$select pg_temp.amend(20, 21, 45, p_date := pg_temp.today() - 10)$$, '%period is closed%', 'CB-38: a date in a closed period is refused');
select is((select voided_at is null from pg_temp.entry(20)), true, 'CB-39: the original stays as it was');
select is(pg_temp.journals()::text, current_setting('t.journals'), 'CB-40: and nothing is posted');
select lives_ok($$select pg_temp.amend(20, 21, 45)$$, 'CB-41: moving it to an open day works');
select is((select entry_date from public.journal_entries where id = (pg_temp.entry(20)).void_journal_entry_id), pg_temp.today(), 'CB-42: and the reversal is dated today');

-- Receipts. A file reaches its entry through the upload functions.
select pg_temp.act_as(3);
select pg_temp.old_record(30, 'fees', 1);
select pg_temp.old_record(31, 'fees', 2);
select pg_temp.act_as(4);
select pg_temp.old_record(40, 'fees', 4);
reset role;
select lives_ok($$insert into public.upload_sessions(user_id,entity_type,entity_id,object_path,original_filename,mime_type,expected_size_bytes)
  values('76311111-1111-4111-8111-111111111111','store_cash_entry',gen_random_uuid(),'store_cash_entry/x76','x.jpg','image/jpeg',10)$$, 'CB-43: a receipt can be uploaded for an entry');
insert into public.files(id,business_id,bucket_id,object_path,original_filename,mime_type,size_bytes,uploaded_by_user_id)
select ('76f00000-0000-4000-8000-00000000000' || n)::uuid, pg_temp.b(), 'ledger-documents', case n when 4 then 'store_cash_entry/' else '' end || 'r76/' || n, 'r.jpg', 'image/jpeg', 10, '76111111-1111-4111-8111-111111111111'
  from generate_series(1, 4) n;
insert into storage.objects(bucket_id,name) select bucket_id, object_path from public.files where object_path like '%r76/%';
-- 1 belongs to the first cashier's entry, 2 to the second's, 3 to a debt. 4 is
-- a receipt saved but not linked to its entry yet: nobody reads it.
update public.store_cash_entries set receipt_file_id = '76f00000-0000-4000-8000-000000000001', has_receipt = true where client_request_id = pg_temp.req(30);
update public.store_cash_entries set receipt_file_id = '76f00000-0000-4000-8000-000000000002', has_receipt = true where client_request_id = pg_temp.req(40);
create function pg_temp.seen_files() returns text language sql as $$
  select string_agg(right(id::text, 1), ',' order by id) from public.files where object_path like '%r76/%' $$;
create function pg_temp.seen_objects() returns text language sql as $$
  select string_agg(right(name, 1), ',' order by name) from storage.objects where bucket_id = 'ledger-documents' and name like '%r76/%' $$;
set local role authenticated;
select pg_temp.act_as(3);
select is(pg_temp.seen_files(), '1,3', 'CB-44: a cashier reads their own receipt and the debt''s file, not another''s');
select is(pg_temp.seen_objects(), '1,3', 'CB-45: and the same for the photos themselves');
select pg_temp.act_as(4);
select is(pg_temp.seen_files(), '2,3', 'CB-46: the other cashier likewise');
select pg_temp.act_as(2);
select is(pg_temp.seen_files(), '1,2,3', 'CB-47: the accountant reads all');
select is(pg_temp.seen_objects(), '1,2,3', 'CB-48: and all the photos');
select pg_temp.act_as(5);
select is(pg_temp.seen_files(), null, 'CB-49: someone removed reads none');

select pg_temp.act_as(1);
select throws_ok($$select pg_temp.amend(30, 32, 1, 'fees', 'other')$$, '22023', null, 'CB-50: an unknown receipt choice is refused');
select throws_ok($$select pg_temp.amend(30, 32, 1, 'fees', null)$$, '22023', null, 'CB-51: and a missing one');
select pg_temp.amend(30, 32, 1, 'fees', 'keep');
select is((select has_receipt || ' ' || right(receipt_file_id::text, 1) from pg_temp.entry(32)), 'true 1', 'CB-52: keep carries the file over');
select pg_temp.act_as(3);
select is(pg_temp.seen_files(), '1,3', 'CB-53: and the cashier still reads it');
select pg_temp.act_as(1);
select pg_temp.amend(32, 33, 1, 'fees', 'replace');
select is((select has_receipt and receipt_file_id is null from pg_temp.entry(33)), true, 'CB-54: replace waits for a new one');
select pg_temp.amend(33, 34, 1, 'fees', 'keep');
select is((select has_receipt and receipt_file_id is null from pg_temp.entry(34)), true, 'CB-55: keep goes on waiting when nothing arrived yet');
select pg_temp.amend(40, 41, 4, 'fees', 'none');
select is((select not has_receipt and receipt_file_id is null from pg_temp.entry(41)), true, 'CB-56: none drops it');
select is((select right(receipt_file_id::text, 1) from pg_temp.entry(40)), '2', 'CB-57: while the original keeps its file');

-- Giving up on a receipt that will never arrive
select pg_temp.act_as(4);
select throws_ok($$select public.clear_store_cash_receipt(pg_temp.b(), pg_temp.req(34))$$, '42501', 'Not authorized', 'CB-58: not for another cashier''s entry');
select pg_temp.act_as(3);
select lives_ok($$select public.clear_store_cash_receipt(pg_temp.b(), pg_temp.req(34))$$, 'CB-59: whoever recorded it may');
select is((pg_temp.entry(34)).has_receipt, false, 'CB-60: and nothing is awaited any more');
select lives_ok($$select public.clear_store_cash_receipt(pg_temp.b(), pg_temp.req(30))$$, 'CB-61: with a file already there');
select is((select has_receipt and receipt_file_id is not null from pg_temp.entry(30)), true, 'CB-62: nothing changes');
select public.clear_store_cash_receipt(pg_temp.b(), pg_temp.req(33));
select is((select voided_at is not null and has_receipt and receipt_file_id is null from pg_temp.entry(33)), true, 'CB-70: nor on an amended original');
select pg_temp.act_as(1);
select throws_ok($$select public.clear_store_cash_receipt(pg_temp.b(), pg_temp.req(99))$$, 'P0002', null, 'CB-63: an unknown entry is reported');
select pg_temp.act_as(5);
select throws_ok($$select public.clear_store_cash_receipt(pg_temp.b(), pg_temp.req(34))$$, '42501', 'Not authorized', 'CB-64: and someone removed cannot');

reset role;
update public.store_cash_entries set receipt_file_id = '76f00000-0000-4000-8000-000000000004', has_receipt = true where client_request_id = pg_temp.req(31);
set local role authenticated;
select pg_temp.act_as(3);
select matches(pg_temp.seen_files(), '4$', 'CB-71: a receipt is read by its recorder once linked');
select pg_temp.act_as(4);
select doesnt_match(pg_temp.seen_files(), '4', 'CB-72: and still not by another cashier');
reset role;
select is((select count(*)::int from pg_proc where pronamespace = 'public'::regnamespace
    and proname in ('record_store_cash_entry','amend_store_cash_entry','clear_store_cash_receipt')
    and has_function_privilege('authenticated', oid, 'execute') and not has_function_privilege('anon', oid, 'execute')),
  3, 'CB-65: one version of each, for signed-in people only');
select lives_ok('set constraints all immediate', 'CB-66: every journal balances');
select * from finish();
rollback;
