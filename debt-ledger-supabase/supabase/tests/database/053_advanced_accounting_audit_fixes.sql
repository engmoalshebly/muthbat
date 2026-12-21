-- 053_advanced_accounting_audit_fixes.sql
-- Manual journals can be reversed once, accounts can be added to the chart,
-- reconciliation reads the store's receivable account, and both new commands
-- follow the advanced_accounting plan feature once enforcement is on.
begin;
select plan(12);

insert into auth.users (
  instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
  raw_app_meta_data,raw_user_meta_data,created_at,updated_at
) values
  ('00000000-0000-0000-0000-000000000000','a5311111-1111-1111-1111-111111111111','authenticated','authenticated','acc-owner@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','a5322222-2222-2222-2222-222222222222','authenticated','authenticated','acc-accountant@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
  ('00000000-0000-0000-0000-000000000000','a5333333-3333-3333-3333-333333333333','authenticated','authenticated','acc-stranger@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now());

set local role authenticated;
select set_config('request.jwt.claim.sub','a5311111-1111-1111-1111-111111111111',true);
select set_config('test.biz',public.create_business('Audit Store','retail','YER')::text,true);
reset role;

insert into public.business_members(business_id,user_id,role)
values (current_setting('test.biz')::uuid,'a5322222-2222-2222-2222-222222222222','accountant');

create function pg_temp.post_journal(p_ref text) returns uuid language sql as $$
  select public.post_manual_journal(
    current_setting('test.biz')::uuid, current_date, 'Audit adjustment',
    jsonb_build_array(
      jsonb_build_object('account_id',(select id from public.chart_of_accounts where business_id=current_setting('test.biz')::uuid and account_code='1000'),'debit_amount',7,'credit_amount',0),
      jsonb_build_object('account_id',(select id from public.chart_of_accounts where business_id=current_setting('test.biz')::uuid and account_code='4000'),'debit_amount',0,'credit_amount',7)),
    p_ref)
$$;
grant execute on function pg_temp.post_journal(text) to authenticated;

set local role authenticated;
select set_config('request.jwt.claim.sub','a5322222-2222-2222-2222-222222222222',true);
select set_config('test.j1',pg_temp.post_journal('ACC-J1')::text,true);
select set_config('test.j2',pg_temp.post_journal('ACC-J2')::text,true);
select set_config('test.rev',public.reverse_manual_journal(
  current_setting('test.j1')::uuid,'wrong amount',null,'b5300000-0000-4000-8000-000000000001')::text,true);
reset role;

select is((select reversal_of_journal_entry_id from public.journal_entries where id=current_setting('test.rev')::uuid),
  current_setting('test.j1')::uuid,
  'ACC-01: the reversal points at the entry it reverses');
select is((select sum(jel.credit_amount)::numeric from public.journal_entry_lines jel
            join public.chart_of_accounts a on a.id=jel.account_id
           where jel.journal_entry_id=current_setting('test.rev')::uuid and a.account_code='1000'),
  7::numeric,
  'ACC-02: the reversal swaps debit and credit');

set local role authenticated;
select set_config('request.jwt.claim.sub','a5322222-2222-2222-2222-222222222222',true);
select is(public.reverse_manual_journal(current_setting('test.j1')::uuid,'retry',null,'b5300000-0000-4000-8000-000000000001'),
  current_setting('test.rev')::uuid,
  'ACC-03: a retry with the same request id returns the same reversal');
select throws_ok($$select public.reverse_manual_journal(current_setting('test.j1')::uuid,'again',null,null)$$,
  '23505', null, 'ACC-04: an entry is reversed only once');
select throws_ok($$select public.reverse_manual_journal(current_setting('test.rev')::uuid,'undo',null,null)$$,
  '22023', null, 'ACC-05: a reversal cannot itself be reversed');
select set_config('request.jwt.claim.sub','a5333333-3333-3333-3333-333333333333',true);
select throws_ok($$select public.reverse_manual_journal(current_setting('test.j2')::uuid,'x',null,null)$$,
  null, null, 'ACC-06: a stranger cannot reverse the store''s entry');
select set_config('request.jwt.claim.sub','a5322222-2222-2222-2222-222222222222',true);
select set_config('test.acct',public.create_chart_account(current_setting('test.biz')::uuid,'6910','مصروف إيجار','expense')::text,true);
reset role;

select is((select account_name from public.chart_of_accounts where id=current_setting('test.acct')::uuid),
  'مصروف إيجار', 'ACC-07: an accountant adds an account to the chart');
select is((select normal_balance::text from public.chart_of_accounts where id=current_setting('test.acct')::uuid),
  'debit', 'ACC-08: an expense account has a debit normal balance');

set local role authenticated;
select set_config('request.jwt.claim.sub','a5322222-2222-2222-2222-222222222222',true);
select throws_ok($$select public.create_chart_account(current_setting('test.biz')::uuid,'12','قصير','asset')$$,
  '22023', null, 'ACC-09: an account code must be 4 to 12 digits');
reset role;

select ok(pg_get_viewdef('public.accounting_reconciliation'::regclass) like '%accounts_receivable_account_id%'
      and pg_get_viewdef('public.accounting_reconciliation'::regclass) not like '%''1100''%',
  'ACC-10: reconciliation reads the store''s receivable account, not code 1100');

-- Free plan with enforcement on.
set local role service_role;
select public.service_grant_subscription('a5311111-1111-1111-1111-111111111111','free',null,'manual','test');
reset role;
update private.subscription_config set enforce_limits = true;

set local role authenticated;
select set_config('request.jwt.claim.sub','a5322222-2222-2222-2222-222222222222',true);
select throws_ok($$select public.create_chart_account(current_setting('test.biz')::uuid,'6920','مصروف كهرباء','expense')$$,
  'PLN01', 'plan_feature_unavailable', 'ACC-11: enforced, the free plan cannot add accounts');
select throws_ok($$select public.reverse_manual_journal(current_setting('test.j2')::uuid,'x',null,null)$$,
  'PLN01', 'plan_feature_unavailable', 'ACC-12: enforced, the free plan cannot reverse a manual entry');
reset role;

select * from finish();
rollback;
