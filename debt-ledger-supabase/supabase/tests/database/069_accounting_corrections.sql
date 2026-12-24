-- 069_accounting_corrections.sql
-- Loans are not sales, a correction may always lower a debt, and no entry is
-- dated after the time it reached the server.
begin;
select plan(25);
insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
values
('00000000-0000-0000-0000-000000000000','a6911111-1111-1111-1111-111111111111','authenticated','authenticated','fix-owner@example.test','unused',now(),'{}','{"display_name":"Owner"}',now(),now()),
('00000000-0000-0000-0000-000000000000','a6922222-2222-2222-2222-222222222222','authenticated','authenticated','fix-customer@example.test','unused',now(),'{}','{"display_name":"Customer"}',now(),now());
select set_config('t.c',(select id::text from public.customers where user_id='a6922222-2222-2222-2222-222222222222'),true);
set local role authenticated;
select set_config('request.jwt.claim.sub','a6911111-1111-1111-1111-111111111111',true);
select set_config('t.biz',public.create_business('Corrections shop','retail','YER')::text,true);
select set_config('t.bc',public.add_business_customer(current_setting('t.biz')::uuid,current_setting('t.c')::uuid,'Salem',null)::text,true);
reset role;

-- Net movement of one of the store's accounts for one ledger entry.
create function pg_temp.posted(p_entry uuid, p_account text) returns numeric language sql as $$
  select coalesce(sum(l.debit_amount - l.credit_amount),0)
    from public.journal_entries j
    join public.journal_entry_lines l on l.journal_entry_id = j.id
    join public.business_accounting_settings s on s.business_id = j.business_id
   where j.source_ledger_entry_id = p_entry
     and l.account_id = case p_account when 'sales' then s.sales_revenue_account_id
       when 'cash' then s.cash_account_id when 'bank' then s.bank_account_id
       when 'receivable' then s.accounts_receivable_account_id end $$;
create function pg_temp.debt(p_category text, p_method text, p_amount numeric default 100) returns uuid language sql as $$
  select public.create_ledger_entry(p_business_customer_id := current_setting('t.bc')::uuid, p_entry_type := 'debt',
    p_amount := p_amount, p_description := 'Test debt', p_category := p_category, p_payment_method := p_method) $$;

-- 1. Loans
select set_config('t.loan',pg_temp.debt('cash','cash')::text,true);
select is(pg_temp.posted(current_setting('t.loan')::uuid,'sales'),0::numeric,'A cash loan is not a sale');
select is(pg_temp.posted(current_setting('t.loan')::uuid,'cash'),-100::numeric,'It leaves the cash account');
select is(pg_temp.posted(current_setting('t.loan')::uuid,'receivable'),100::numeric,'and the customer owes it');
select set_config('t.transfer',pg_temp.debt('transfer','bank_transfer')::text,true);
select is(pg_temp.posted(current_setting('t.transfer')::uuid,'sales'),0::numeric,'A transfer is not a sale');
select is(pg_temp.posted(current_setting('t.transfer')::uuid,'bank'),-100::numeric,'It leaves the bank account');
select is(pg_temp.posted(pg_temp.debt('goods','cash'),'sales'),-100::numeric,'Goods are still a sale');
select is(pg_temp.posted(pg_temp.debt('service','cash'),'sales'),-100::numeric,'and so is a service');
select set_config('t.back',public.reverse_ledger_entry(current_setting('t.loan')::uuid,'Entered twice')::text,true);
select is(pg_temp.posted(current_setting('t.back')::uuid,'cash'),100::numeric,'Reversing a loan returns the cash');
select is(pg_temp.posted(current_setting('t.back')::uuid,'sales'),0::numeric,'and leaves sales alone');
select is(pg_temp.posted(public.create_ledger_entry(p_business_customer_id := current_setting('t.bc')::uuid,
  p_entry_type := 'payment', p_amount := 50, p_description := 'Paid', p_category := 'cash'),'cash'),50::numeric,'A payment still adds cash');

-- 2. Discount date
select set_config('t.disc',public.apply_customer_discount(current_setting('t.bc')::uuid,10,'Rounding',now()-interval '3 days')::text,true);
select is((select occurred_at from public.ledger_entries where id=current_setting('t.disc')::uuid),now()-interval '3 days','A discount keeps its own date');

-- 3. The limit. Old debts are written as earlier transactions, as in real use:
-- only a reversal made together with the new amount makes room for it.
create function pg_temp.old_debt(n int, p_amount numeric) returns void language plpgsql as $$
declare v_c uuid; v_bc uuid; v_e uuid; v_r uuid := ('a69'||n||'0000-0000-4000-8000-000000000001')::uuid;
begin
  if n = 1 then v_c := current_setting('t.c')::uuid; v_bc := current_setting('t.bc')::uuid;
  else
    insert into public.customers default values returning id into v_c;
    insert into public.business_customers(business_id,customer_id,local_display_name,link_status,created_by_user_id)
      values(current_setting('t.biz')::uuid,v_c,'Customer '||n,'unlinked','a6911111-1111-1111-1111-111111111111') returning id into v_bc;
  end if;
  insert into public.ledger_entries(business_id,business_customer_id,customer_id,entry_type,direction,amount,currency_code,category,payment_method,description,client_request_id,created_by_user_id,created_at,occurred_at)
    values(current_setting('t.biz')::uuid,v_bc,v_c,'debt','debit',p_amount,'YER','goods','cash','Old debt',v_r,'a6911111-1111-1111-1111-111111111111',now()-interval '2 days',now()-interval '2 days') returning id into v_e;
  update public.business_customers set credit_limit = 500 where id = v_bc;
  perform set_config('t.bc'||n,v_bc::text,true); perform set_config('t.e'||n,v_e::text,true); perform set_config('t.r'||n,v_r::text,true);
end $$;
create function pg_temp.amend(n int, p_amount numeric) returns jsonb language sql as $$
  select public.amend_ledger_entry(current_setting('t.e'||n)::uuid,p_amount,'Right amount',gen_random_uuid(),gen_random_uuid(),'Typing mistake',current_setting('t.r'||n)::uuid) $$;
create function pg_temp.balance(n int) returns numeric language sql as $$
  select sum(case when direction='debit' then amount else -amount end) from public.ledger_entries where business_customer_id=current_setting('t.bc'||n)::uuid $$;
do $$ begin for n in 2..6 loop perform pg_temp.old_debt(n,1000); end loop; end $$;

select lives_ok('select pg_temp.amend(2,800)','A debt above the limit can be lowered');
select is(pg_temp.balance(2),800::numeric,'to the right balance');
select lives_ok('select pg_temp.amend(3,1000)','Its text can be corrected at the same amount');
select throws_ok('select pg_temp.amend(4,1001)','P0001','Credit limit exceeded','It cannot be raised');
select is(pg_temp.balance(4),1000::numeric,'and a refusal changes nothing');
select throws_ok($$select public.create_ledger_entry(p_business_customer_id := current_setting('t.bc5')::uuid,p_entry_type := 'debt',p_amount := 1,p_description := 'More')$$,'P0001','Credit limit exceeded','A new debt above the limit is refused');
select lives_ok($$select public.amend_ledger_entry(current_setting('t.e5')::uuid,600,'Right amount',gen_random_uuid(),gen_random_uuid(),'Typing mistake',current_setting('t.r5')::uuid,
  '[{"name":"Rice","quantity":2,"unit_price":300}]')$$,'A debt with items can be lowered too');

-- A dispute decision that lowers the amount.
do $$ declare d uuid; begin
  insert into public.disputes(entry_id,business_id,customer_id,opened_by_user_id,reason,description)
    select id,business_id,customer_id,'a6911111-1111-1111-1111-111111111111','wrong_amount','Too much' from public.ledger_entries where id=current_setting('t.e6')::uuid returning id into d;
  insert into public.dispute_state(dispute_id,status) values(d,'open') on conflict (dispute_id) do nothing;
  perform set_config('t.d',d::text,true);
end $$;
select lives_ok($$select public.resolve_dispute(current_setting('t.d')::uuid,'partially_accepted','Agreed on 700',700,gen_random_uuid())$$,'A dispute can lower a debt above the limit');
select is(pg_temp.balance(6),700::numeric,'to the agreed balance');

-- 4. Dates after the server's clock
select set_config('t.ahead',public.create_ledger_entry(p_business_customer_id := current_setting('t.bc')::uuid,p_entry_type := 'debt',
  p_amount := 5,p_description := 'Fast clock',p_occurred_at := now()+interval '3 days')::text,true);
select is((select occurred_at from public.ledger_entries where id=current_setting('t.ahead')::uuid),now(),'A date ahead of the server becomes the time of arrival');
select is((select entry_date from public.journal_entries where source_ledger_entry_id=current_setting('t.ahead')::uuid),
  (now() at time zone (select timezone from public.businesses where id=current_setting('t.biz')::uuid))::date,'and so does its journal');
select set_config('t.ahead2',public.apply_customer_discount(current_setting('t.bc')::uuid,1,'Fast clock',now()+interval '1 day')::text,true);
select is((select occurred_at from public.ledger_entries where id=current_setting('t.ahead2')::uuid),now(),'The same goes for a discount');
select set_config('t.past',public.create_ledger_entry(p_business_customer_id := current_setting('t.bc')::uuid,p_entry_type := 'debt',
  p_amount := 5,p_description := 'Yesterday',p_occurred_at := now()-interval '1 day')::text,true);
select is((select occurred_at from public.ledger_entries where id=current_setting('t.past')::uuid),now()-interval '1 day','An earlier date is kept');
select is((select count(*)::int from public.journal_entries j where j.business_id=current_setting('t.biz')::uuid
  and (select sum(debit_amount)-sum(credit_amount) from public.journal_entry_lines l where l.journal_entry_id=j.id) <> 0),0,'Every journal balances');
select * from finish();
rollback;
