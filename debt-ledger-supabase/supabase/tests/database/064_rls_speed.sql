-- 064_rls_speed.sql
-- Policies look the user's stores and accounts up once for each query. Everyone
-- still sees exactly what the row-by-row checks allow.
begin;
select plan(15);

insert into auth.users (instance_id,id,aud,role,phone,encrypted_password,phone_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
select '00000000-0000-0000-0000-000000000000', ('a64' || n || '1111-1111-1111-1111-111111111111')::uuid,
       'authenticated','authenticated','96770000065' || n,'not-used',now(),'{}','{}',now(),now()
  from generate_series(1, 8) n;
create function pg_temp.person(n int) returns uuid language sql as $$ select ('a64' || n || '1111-1111-1111-1111-111111111111')::uuid $$;
create function pg_temp.act_as(n int) returns void language sql as $$
  select set_config('request.jwt.claim.sub', pg_temp.person(n)::text, true),
         set_config('request.jwt.claims', json_build_object('sub', pg_temp.person(n), 'role', 'authenticated')::text, true);
$$;

-- 1 owns store A, 2 is its accountant, 3 was removed from it, 4 owns store B.
-- 5 is linked to A and pending at B, 6 is pending at A, 7 is linked to A with a
-- closed record, 8 is nobody.
do $$
declare a uuid; b uuid; c uuid; bc uuid; e uuid; d uuid; m uuid; f uuid; s uuid; r record;
begin
  insert into public.businesses(owner_user_id,name,business_type,currency_code) values(pg_temp.person(1),'A64','grocery','YER') returning id into a;
  insert into public.businesses(owner_user_id,name,business_type,currency_code) values(pg_temp.person(4),'B64','grocery','YER') returning id into b;
  insert into public.business_members(business_id,user_id,role,status) values
    (a,pg_temp.person(1),'owner','active'), (a,pg_temp.person(2),'accountant','active'),
    (a,pg_temp.person(3),'admin','removed'), (b,pg_temp.person(4),'owner','active');
  for r in select * from (values (5,a,1,'linked'), (5,b,4,'pending'), (6,a,1,'pending'), (7,a,1,'linked')) v(who, store, owner, link) loop
    select id into c from public.customers where user_id = pg_temp.person(r.who);
    if c is null then insert into public.customers(user_id) values (pg_temp.person(r.who)) returning id into c; end if;
    perform pg_temp.act_as(r.owner);
    insert into public.business_customers(business_id,customer_id,local_display_name,link_status,created_by_user_id)
      values(r.store,c,'Customer ' || r.who,r.link::public.customer_link_status,pg_temp.person(r.owner)) returning id into bc;
    insert into public.customer_link_requests(business_customer_id,requested_by_user_id,target_customer_id) values (bc,pg_temp.person(r.owner),c);
    e := public.create_ledger_entry(p_business_customer_id := bc, p_entry_type := 'debt', p_amount := 100, p_description := 'Goods');
    insert into public.ledger_entry_items(entry_id,line_no,item_name,quantity,unit_price,line_total) values (e,1,'Rice',1,100,100);
    insert into public.disputes(entry_id,business_id,customer_id,opened_by_user_id,reason,description)
      values (e,r.store,c,pg_temp.person(r.who),'wrong_amount','Not this much') returning id into d;
    insert into public.dispute_messages(dispute_id,sender_user_id,message) values (d,pg_temp.person(r.who),'Please look') returning id into m;
    insert into public.files(business_id,customer_id,bucket_id,object_path,original_filename,mime_type,size_bytes,uploaded_by_user_id)
      values (r.store,c,'ledger-documents','t64/' || e,'a.pdf','application/pdf',10,pg_temp.person(r.owner)) returning id into f;
    insert into public.ledger_entry_files(entry_id,file_id) values (e,f);
    insert into public.dispute_message_files(message_id,file_id) values (m,f);
    insert into public.statements(scope,business_id,business_customer_id,customer_id,period_from,period_to,opening_balance,total_debits,total_credits,closing_balance,verification_code,generated_by_user_id)
      values ('business_customer',r.store,bc,c,now() - interval '1 day',now(),0,100,0,100,'t64-' || e,pg_temp.person(r.owner)) returning id into s;
    insert into public.statement_items(statement_id,entry_id,item_order,occurred_at,description_snapshot,debit_amount,running_balance,confirmation_status)
      values (s,e,1,now(),'Goods',100,100,(enum_range(null::public.entry_confirmation_status))[1]);
    insert into public.shop_requests(id,business_customer_id,business_id,customer_user_id,subject) values (gen_random_uuid(),bc,r.store,pg_temp.person(r.who),'Question');
    insert into public.entry_confirmations(entry_id,customer_id,confirmed_by_user_id) values (e,c,pg_temp.person(r.who));
    insert into public.dispute_events(dispute_id,event_type,actor_user_id) values (d,'opened',pg_temp.person(r.who));
    insert into public.dispute_state(dispute_id) values (d) on conflict do nothing;
    insert into public.reminders(business_id,business_customer_id,sent_by_user_id,channel,message_snapshot)
      values (r.store,bc,pg_temp.person(r.owner),(enum_range(null::public.reminder_channel))[1],'Due');
    f := public.create_ledger_entry(p_business_customer_id := bc, p_entry_type := 'debt', p_amount := 5, p_description := 'Second');
    s := public.create_ledger_entry(p_business_customer_id := bc, p_entry_type := 'debt', p_amount := 5, p_description := 'Third');
    insert into public.ledger_entry_amendments(id,business_id,user_id,original_entry_id,reversal_entry_id,replacement_entry_id,before_data,after_data,reason)
      values (gen_random_uuid(),r.store,pg_temp.person(r.owner),e,f,s,'{}','{}','Fix');
  end loop;
  insert into public.accounting_periods(business_id,period_start,period_end) values (a,'2020-01-01','2020-01-31'), (b,'2020-01-01','2020-01-31') on conflict do nothing;
  insert into public.business_automation_settings(business_id) values (a), (b) on conflict do nothing;
  insert into public.automation_rules(business_id,rule_key,trigger_type,offset_days,message_template,created_by_user_id)
    select x.id, 'rule-064', 'dispute_sla', 2, 'Text', x.owner_user_id
      from public.businesses x where x.id in (a, b) on conflict do nothing;
  insert into public.automation_runs(rule_id,run_key) select id, 'run-064' from public.automation_rules where business_id in (a, b) on conflict do nothing;
  update public.customers set status = 'closed' where user_id = pg_temp.person(7);
end $$;

-- What each row-by-row check allows, beside what the policy shows.
create temp table _rules(t text, rule text) on commit drop;
insert into _rules values
  ('businesses', $$private.is_business_member(t.id,null) or exists(select 1 from public.business_customers bc where bc.business_id=t.id and bc.link_status='linked' and private.is_customer_owner(bc.customer_id))$$),
  ('business_customers', $$private.is_business_member(t.business_id,null) or (t.link_status='linked' and private.is_customer_owner(t.customer_id))$$),
  ('customers', $$private.is_customer_owner(t.id) or exists(select 1 from public.business_customers bc where bc.customer_id=t.id and private.is_business_member(bc.business_id,null))$$),
  ('customer_link_requests', $$private.is_customer_owner(t.target_customer_id) or exists(select 1 from public.business_customers bc where bc.id=t.business_customer_id and private.is_business_member(bc.business_id,null))$$),
  ('customer_currency_balances', $$private.is_business_member(t.business_id,null) or private.can_customer_access_business_customer(t.business_customer_id)$$),
  ('ledger_entries', $$private.is_business_member(t.business_id,null) or private.can_customer_access_business_customer(t.business_customer_id)$$),
  ('ledger_entry_state', $$private.can_access_ledger_entry(t.entry_id)$$),
  ('ledger_entry_events', $$private.can_access_ledger_entry(t.entry_id)$$),
  ('ledger_entry_items', $$private.can_access_ledger_entry(t.entry_id)$$),
  ('ledger_entry_files', $$private.can_access_ledger_entry(t.entry_id)$$),
  ('disputes', $$private.can_access_ledger_entry(t.entry_id)$$),
  ('dispute_messages', $$exists(select 1 from public.disputes d where d.id=t.dispute_id and private.can_access_ledger_entry(d.entry_id))$$),
  ('files', $$coalesce(private.is_business_member(t.business_id,null),false) or coalesce(private.is_customer_owner(t.customer_id),false)$$),
  ('statements', $$private.is_customer_owner(t.customer_id) or (t.scope='business_customer' and private.is_business_member(t.business_id,null))$$),
  ('statement_items', $$exists(select 1 from public.statements s where s.id=t.statement_id and (private.is_customer_owner(s.customer_id) or private.is_business_member(s.business_id,null)))$$),
  ('shop_requests', $$(t.customer_user_id=auth.uid() and private.can_customer_access_business_customer(t.business_customer_id)) or private.is_business_member(t.business_id,array['owner','admin']::public.business_role[])$$),
  ('journal_entries', $$private.is_business_member(t.business_id,array['owner','admin','accountant']::public.business_role[])$$),
  ('chart_of_accounts', $$private.is_business_member(t.business_id,null)$$),
  ('journal_entry_lines', $$exists(select 1 from public.journal_entries j where j.id=t.journal_entry_id and private.is_business_member(j.business_id,array['owner','admin','accountant']::public.business_role[]))$$),
  ('business_accounting_settings', $$private.is_business_member(t.business_id,null)$$),
  ('business_automation_settings', $$private.is_business_member(t.business_id,null)$$),
  ('accounting_periods', $$private.is_business_member(t.business_id,null)$$),
  ('automation_rules', $$private.is_business_member(t.business_id,null)$$),
  ('automation_runs', $$exists(select 1 from public.automation_rules r where r.id=t.rule_id and private.is_business_member(r.business_id,null))$$),
  ('reminders', $$private.is_business_member(t.business_id,null)$$),
  ('entry_confirmations', $$private.can_access_ledger_entry(t.entry_id)$$),
  ('ledger_entry_amendments', $$private.is_business_member(t.business_id,null) or private.can_access_ledger_entry(t.original_entry_id) or private.can_access_ledger_entry(t.replacement_entry_id)$$),
  ('dispute_state', $$exists(select 1 from public.disputes d where d.id=t.dispute_id and private.can_access_ledger_entry(d.entry_id))$$),
  ('dispute_events', $$exists(select 1 from public.disputes d where d.id=t.dispute_id and private.can_access_ledger_entry(d.entry_id))$$),
  ('dispute_message_files', $$exists(select 1 from public.dispute_messages m join public.disputes d on d.id=m.dispute_id where m.id=t.message_id and private.can_access_ledger_entry(d.entry_id) and (private.is_business_member(d.business_id,null) or private.is_customer_owner(d.customer_id)))$$);
create temp table _seen(n int, t text, shown bigint, allowed bigint, same boolean) on commit drop;
do $$
declare r record; n int; v_shown text; v_allowed text; k1 bigint; k2 bigint;
begin
  for n in 1..8 loop
    perform pg_temp.act_as(n);
    for r in select * from _rules loop
      set local role authenticated;
      execute format('select count(*), md5(coalesce(string_agg(md5(t::text), '''' order by md5(t::text)), '''')) from (select %s from public.%I) t',
        case when r.t = 'business_customers' then 'id, business_id, customer_id, link_status' else '*' end, r.t) into k1, v_shown;
      reset role;
      execute format('select count(*), md5(coalesce(string_agg(md5(x::text), '''' order by md5(x::text)), '''')) from (select %s from public.%I t where %s) x',
        case when r.t = 'business_customers' then 'id, business_id, customer_id, link_status' else 't.*' end, r.t, r.rule) into k2, v_allowed;
      insert into _seen values (n, r.t, k1, k2, v_shown = v_allowed);
    end loop;
  end loop;
end $$;

select is((select string_agg(n || ' ' || t || ' shown ' || shown || ' allowed ' || allowed, ', ') from _seen where not same), null,
  'SPD-01: all eight see exactly the rows the checks allow');
select is((select string_agg(t, ', ') from _rules r where not exists (select 1 from _seen s where s.t = r.t and s.shown > 0)), null,
  'SPD-02: and every table had something to see');
select is((select shown from _seen where n = 1 and t = 'ledger_entries'), 9::bigint, 'SPD-03: the owner sees all of the store''s entries');
select is((select shown from _seen where n = 2 and t = 'ledger_entries'), 9::bigint, 'SPD-04: so does the accountant');
select is((select shown from _seen where n = 2 and t = 'shop_requests'), 0::bigint, 'SPD-05: who does not see requests, for owner and admin');
select is((select sum(shown) from _seen where n = 3 and t <> 'customers'), 0::numeric, 'SPD-06: a removed member sees nothing');
select is((select shown from _seen where n = 4 and t = 'ledger_entries'), 3::bigint, 'SPD-07: another owner sees only that store''s');
select is((select shown from _seen where n = 5 and t = 'ledger_entries'), 3::bigint, 'SPD-08: a customer sees the linked store''s, not the pending one''s');
select is((select shown from _seen where n = 6 and t = 'ledger_entries'), 0::bigint, 'SPD-09: a pending customer sees none');
select is((select shown from _seen where n = 7 and t = 'ledger_entries'), 0::bigint, 'SPD-10: nor does a closed record');
select is((select sum(shown) from _seen where n = 8 and t <> 'customers'), 0::numeric, 'SPD-11: a stranger sees nothing');

select is(
  (select string_agg(tablename || '.' || policyname, ', ') from pg_policies
    where schemaname = 'public' and cmd in ('SELECT', 'ALL')
      and qual ~ 'private\.(is_business_member|is_customer_owner|can_customer_access_business_customer|can_access_ledger_entry)\('),
  null, 'SPD-12: no read policy calls a check for every row');
select ok(not has_function_privilege('anon', 'private.my_business_ids(public.business_role[])', 'execute')
      and not has_function_privilege('anon', 'private.my_customer_ids()', 'execute')
      and not has_function_privilege('anon', 'private.my_linked_account_ids()', 'execute'), 'SPD-13: not callable without signing in');
select set_config('request.jwt.claim.sub', '', true), set_config('request.jwt.claims', '', true);
select is((select count(*)::int from private.my_business_ids()), 0, 'SPD-14: no user, no stores');
select is((select count(*)::int from private.my_customer_ids()) + (select count(*)::int from private.my_linked_account_ids()), 0, 'SPD-15: and no accounts');

select * from finish();
rollback;
