-- 063_rls_hardening.sql
-- Reminders stay the server's, a balance shows only while linked, and no table
-- is left with spare privileges or without row-level security.
begin;
select plan(20);

insert into auth.users (instance_id,id,aud,role,phone,encrypted_password,phone_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
select '00000000-0000-0000-0000-000000000000', ('a63' || n || '1111-1111-1111-1111-111111111111')::uuid,
       'authenticated','authenticated','96770000064' || n,'not-used',now(),'{}','{}',now(),now()
  from generate_series(1, 3) n;
create function pg_temp.act_as(n int) returns void language sql as $$
  select set_config('request.jwt.claim.sub', 'a63' || n || '1111-1111-1111-1111-111111111111', true),
         set_config('request.jwt.claims', json_build_object('sub', 'a63' || n || '1111-1111-1111-1111-111111111111', 'role', 'authenticated')::text, true);
$$;

-- 1 and 2 each own a store; 3 is a customer of store 1.
select pg_temp.act_as(1);
do $$
declare b1 uuid; b2 uuid; c uuid; bc uuid;
begin
  insert into public.businesses(owner_user_id,name,business_type,currency_code)
    values('a6311111-1111-1111-1111-111111111111','First63','grocery','YER') returning id into b1;
  insert into public.businesses(owner_user_id,name,business_type,currency_code)
    values('a6321111-1111-1111-1111-111111111111','Second63','grocery','YER') returning id into b2;
  insert into public.business_members(business_id,user_id,role) values
    (b1,'a6311111-1111-1111-1111-111111111111','owner'), (b2,'a6321111-1111-1111-1111-111111111111','owner');
  select id into c from public.customers where user_id = 'a6331111-1111-1111-1111-111111111111';
  if c is null then
    insert into public.customers(user_id) values ('a6331111-1111-1111-1111-111111111111') returning id into c;
  end if;
  insert into public.business_customers(business_id,customer_id,local_display_name,link_status,created_by_user_id)
    values(b1,c,'Customer','linked','a6311111-1111-1111-1111-111111111111') returning id into bc;
  perform public.create_ledger_entry(p_business_customer_id := bc, p_entry_type := 'debt', p_amount := 500, p_description := 'Goods');
  perform set_config('t.b1', b1::text, true);
  perform set_config('t.b2', b2::text, true);
  perform set_config('t.bc', bc::text, true);
end $$;

-- Reminders
set local role authenticated;
select pg_temp.act_as(2);
select throws_ok(format($$insert into public.reminders(business_id,business_customer_id,sent_by_user_id,channel,message_snapshot)
  values(%L,%L,'a6321111-1111-1111-1111-111111111111','in_app','x')$$, current_setting('t.b2'), current_setting('t.bc')),
  '42501', null, 'RLS-01: a store cannot write a reminder');
select throws_ok($$update public.reminders set message_snapshot = 'x'$$, '42501', null, 'RLS-02: or rewrite one');
reset role;
select throws_ok(format($$insert into public.reminders(business_id,business_customer_id,sent_by_user_id,channel,message_snapshot)
  values(%L,%L,'a6321111-1111-1111-1111-111111111111','in_app','x')$$, current_setting('t.b2'), current_setting('t.bc')),
  '23503', null, 'RLS-03: even the server cannot name another store''s customer');
select lives_ok(format($$insert into public.reminders(business_id,business_customer_id,sent_by_user_id,channel,message_snapshot)
  values(%L,%L,'a6311111-1111-1111-1111-111111111111','in_app','x')$$, current_setting('t.b1'), current_setting('t.bc')),
  'RLS-04: the server still reminds a store''s own customer');

-- Balances
set local role authenticated;
select pg_temp.act_as(3);
select is((select count(*)::int from public.customer_currency_balances), 1, 'RLS-05: a linked customer sees the balance');
select is((select count(*)::int from public.customer_business_summary), 1, 'RLS-06: and the summary');
reset role;
update public.business_customers set link_status = 'pending' where id = current_setting('t.bc')::uuid;
set local role authenticated;
select is((select count(*)::int from public.customer_currency_balances), 0, 'RLS-07: not while the link is pending');
reset role;
update public.business_customers set link_status = 'unlinked' where id = current_setting('t.bc')::uuid;
set local role authenticated;
select is((select count(*)::int from public.customer_currency_balances), 0, 'RLS-08: nor after it ended');
select is((select count(*)::int from public.customer_business_summary), 0, 'RLS-09: nor in the summary');
select pg_temp.act_as(1);
select is((select count(*)::int from public.customer_currency_balances where business_id = current_setting('t.b1')::uuid), 1, 'RLS-10: the store still sees it');
select pg_temp.act_as(2);
select is((select count(*)::int from public.customer_currency_balances where business_id = current_setting('t.b1')::uuid), 0, 'RLS-11: another store does not');

-- Sync positions
select throws_ok(format($$insert into public.sync_checkpoints(user_id,device_id,business_id)
  values('a6321111-1111-1111-1111-111111111111',gen_random_uuid(),%L)$$, current_setting('t.b1')),
  '42501', null, 'RLS-12: a sync position cannot name another store');
select lives_ok(format($$insert into public.sync_checkpoints(user_id,device_id,business_id)
  values('a6321111-1111-1111-1111-111111111111',gen_random_uuid(),%L)$$, current_setting('t.b2')), 'RLS-13: only one''s own');

-- Settings the app writes itself
select lives_ok($$insert into public.notification_preferences(user_id) values('a6321111-1111-1111-1111-111111111111')
  on conflict (user_id) do update set updated_at = now()$$, 'RLS-14: notification settings still save');
reset role;

-- Privileges
select is(
  (select count(*)::int from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind in ('r','p','v','m','f')
      and has_table_privilege('authenticated', c.oid, 'TRUNCATE,REFERENCES,TRIGGER,MAINTAIN')),
  0, 'RLS-15: users cannot truncate or attach to any table');
select is(
  (select count(*)::int from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind in ('v','m')
      and has_table_privilege('authenticated', c.oid, 'INSERT,UPDATE,DELETE')),
  0, 'RLS-16: views are for reading');
create table public._grant_probe63 (id int);
select ok(not has_table_privilege('authenticated', 'public._grant_probe63', 'SELECT,INSERT,UPDATE,DELETE'),
  'RLS-17: a new table gives users nothing until it is granted');

-- Row-level security everywhere
select is(
  (select string_agg(c.oid::regclass::text, ', ') from pg_class c
    where c.relnamespace in ('public'::regnamespace, 'private'::regnamespace) and c.relkind in ('r','p')
      and not c.relrowsecurity and c.relname <> '_grant_probe63'),
  null, 'RLS-18: every table has it');
select is(
  (select string_agg(c.oid::regclass::text, ', ') from pg_class c
    where c.relnamespace = 'private'::regnamespace and c.relkind in ('r','p','v')
      and (has_table_privilege('authenticated', c.oid, 'SELECT,INSERT,UPDATE,DELETE') or has_table_privilege('anon', c.oid, 'SELECT,INSERT,UPDATE,DELETE'))),
  null, 'RLS-19: users reach no private table');
select is(
  (select string_agg(c.oid::regclass::text, ', ') from pg_class c
    where c.relnamespace = 'public'::regnamespace and c.relkind = 'v'
      and not coalesce('security_invoker=true' = any(c.reloptions), false)),
  null, 'RLS-20: every view obeys the reader''s own rows');

select * from finish();
rollback;
