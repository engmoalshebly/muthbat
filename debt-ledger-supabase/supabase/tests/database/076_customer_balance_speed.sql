-- 076_customer_balance_speed.sql
-- business_customer_balances works out one customer at a time. Its values must
-- be the ones it always gave, and asking for one customer must not gather the
-- entries of every store.
begin;
select plan(12);

insert into auth.users (
  instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
  raw_app_meta_data,raw_user_meta_data,created_at,updated_at
) values
  ('00000000-0000-0000-0000-000000000000','a7611111-1111-1111-1111-111111111111','authenticated','authenticated','cbs-merchant@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','a7622222-2222-2222-2222-222222222222','authenticated','authenticated','cbs-customer-one@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','a7633333-3333-3333-3333-333333333333','authenticated','authenticated','cbs-customer-two@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','a7644444-4444-4444-4444-444444444444','authenticated','authenticated','cbs-stranger@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now());

select set_config('test.c1',(select id::text from public.customers where user_id='a7622222-2222-2222-2222-222222222222'),true);
select set_config('test.c2',(select id::text from public.customers where user_id='a7633333-3333-3333-3333-333333333333'),true);

set local role authenticated;
select set_config('request.jwt.claim.sub','a7611111-1111-1111-1111-111111111111',true);
select set_config('test.biz',public.create_business('Balance Store','retail','YER')::text,true);
select set_config('test.bc1',public.add_business_customer(current_setting('test.biz')::uuid,current_setting('test.c1')::uuid,'CBS One',null)::text,true);
select set_config('test.bc2',public.add_business_customer(current_setting('test.biz')::uuid,current_setting('test.c2')::uuid,'CBS Two',null)::text,true);
select public.update_business_currencies(current_setting('test.biz')::uuid,array['SAR']);
reset role;

-- YER: debts 100 and 50 are late and 70 is not yet due; 120 was paid, and a
-- late debt of 500 was reversed. SAR: one late debt of 10, nothing paid.
insert into public.ledger_entries(id,business_id,business_customer_id,customer_id,entry_type,direction,amount,currency_code,description,occurred_at,due_date,reversal_of_entry_id,client_request_id,created_by_user_id)
select v.id::uuid,current_setting('test.biz')::uuid,current_setting('test.bc1')::uuid,current_setting('test.c1')::uuid,
  v.kind::public.ledger_entry_type,v.direction::public.ledger_direction,v.amount,v.currency,'CBS entry',
  now()-v.days*interval '1 day',current_date+v.due,v.reverses::uuid,gen_random_uuid(),'a7611111-1111-1111-1111-111111111111'
from (values
  ('a76e0000-0000-4000-8000-000000000001','debt','debit',100,'YER',40,-20,null),
  ('a76e0000-0000-4000-8000-000000000002','debt','debit',50,'YER',30,-10,null),
  ('a76e0000-0000-4000-8000-000000000003','debt','debit',70,'YER',20,15,null),
  ('a76e0000-0000-4000-8000-000000000004','payment','credit',120,'YER',10,null,null),
  ('a76e0000-0000-4000-8000-000000000005','debt','debit',500,'YER',35,-15,null),
  ('a76e0000-0000-4000-8000-000000000007','debt','debit',10,'SAR',25,-5,null)
) v(id,kind,direction,amount,currency,days,due,reverses);
insert into public.ledger_entries(id,business_id,business_customer_id,customer_id,entry_type,direction,amount,currency_code,description,reversal_of_entry_id,client_request_id,created_by_user_id)
values('a76e0000-0000-4000-8000-000000000006',current_setting('test.biz')::uuid,current_setting('test.bc1')::uuid,current_setting('test.c1')::uuid,'reversal','credit',500,'YER','CBS reversal','a76e0000-0000-4000-8000-000000000005',gen_random_uuid(),'a7611111-1111-1111-1111-111111111111');

create temp view b1 as select * from public.business_customer_balances where business_customer_id=current_setting('test.bc1')::uuid;
create temp view b2 as select * from public.business_customer_balances where business_customer_id=current_setting('test.bc2')::uuid;

select is((select is_reversed from public.ledger_entry_state where entry_id='a76e0000-0000-4000-8000-000000000005'),true,'CBS-01: the fixture debt is reversed');
select is((select current_balance from b1 where currency_code='YER'),100::numeric(20,4),'CBS-02: the balance keeps both sides of a reversal');
select is((select gross_overdue_debits from b1 where currency_code='YER'),30::numeric(20,4),'CBS-03: payments settle the oldest debts first and the reversed debt is not overdue');
select is((select entry_count from b1 where currency_code='YER'),6::bigint,'CBS-04: every entry is counted');
select is((select gross_overdue_debits from b1 where currency_code='SAR'),10::numeric(20,4),'CBS-05: a payment in one currency does not settle another');
select is((select count(*) from b1),2::bigint,'CBS-06: one row for each currency');
select results_eq('select currency_code::text,current_balance,gross_overdue_debits,entry_count,last_entry_at from b2',
  $$values ('YER'::text,0::numeric(20,4),0::numeric(20,4),0::bigint,null::timestamptz)$$,'CBS-07: a customer without entries has a zero row in the store currency');
select is((select last_entry_at from b1 where currency_code='SAR'),(select occurred_at from public.ledger_entries where id='a76e0000-0000-4000-8000-000000000007'),'CBS-08: the last entry time is kept');
select ok((select reloptions @> array['security_invoker=true'] from pg_class where oid='public.business_customer_balances'::regclass),'CBS-09: the view still runs with the rights of its reader');

-- A CTE scan would mean the entries of every store are gathered first.
create function pg_temp.plan_of(q text) returns text language plpgsql as $$
declare l text; r text:='';
begin for l in execute 'explain '||q loop r:=r||l||E'\n'; end loop; return r; end $$;
select ok(pg_temp.plan_of(format('select * from public.business_customer_balances where business_customer_id=%L',current_setting('test.bc1'))) not like '%CTE%','CBS-10: one customer is worked out alone');

set local role authenticated;
select is((select count(*) from public.business_customer_balances where business_id=current_setting('test.biz')::uuid),3::bigint,'CBS-11: the merchant sees the balances of the store');
select set_config('request.jwt.claim.sub','a7644444-4444-4444-4444-444444444444',true);
select is((select count(*) from public.business_customer_balances where business_id=current_setting('test.biz')::uuid),0::bigint,'CBS-12: another user sees none of them');
reset role;

select * from finish();
rollback;
