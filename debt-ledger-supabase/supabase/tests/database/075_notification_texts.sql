-- 075_notification_texts.sql
-- Notices name the other side and the amount, for the side that reads them,
-- and a failed lookup keeps the text instead of failing the caller.
begin;
select plan(22);

insert into auth.users(id) values ('a7511111-1111-1111-1111-111111111111'),('a7521111-1111-1111-1111-111111111111');
select set_config('request.jwt.claim.sub','a7511111-1111-1111-1111-111111111111',true);
do $$
declare
 o uuid:='a7511111-1111-1111-1111-111111111111'; u uuid:='a7521111-1111-1111-1111-111111111111';
 b uuid; c uuid; bc uuid; e uuid; d uuid; l uuid; q uuid:=gen_random_uuid();
begin
 insert into public.businesses(owner_user_id,name,business_type,currency_code) values(o,'Shop75','grocery','YER') returning id into b;
 insert into public.business_members(business_id,user_id,role) values(b,o,'owner');
 select id into c from public.customers where user_id=u;
 insert into public.business_customers(business_id,customer_id,local_display_name,link_status,created_by_user_id,credit_limit)
  values(b,c,'Salem','linked',o,2500) returning id into bc;
 insert into public.ledger_entries(business_id,business_customer_id,customer_id,entry_type,direction,amount,currency_code,description,client_request_id,created_by_user_id)
  values(b,bc,c,'payment','credit',1050.5,'YER','Paid',gen_random_uuid(),o) returning id into e;
 perform set_config('t.pay',e::text,true);
 insert into public.ledger_entries(business_id,business_customer_id,customer_id,entry_type,direction,amount,currency_code,description,client_request_id,created_by_user_id)
  values(b,bc,c,'debt','debit',2000,'YER','Goods',gen_random_uuid(),o) returning id into e;
 insert into public.disputes(entry_id,business_id,customer_id,opened_by_user_id,reason,description)
  values(e,b,c,u,'wrong_amount','Wrong amount') returning id into d;
 insert into public.customer_link_requests(business_customer_id,requested_by_user_id,target_customer_id) values(bc,o,c) returning id into l;
 insert into public.shop_requests(id,business_customer_id,business_id,customer_user_id,subject) values(q,bc,b,u,'Rice');
 perform set_config('t.debt',e::text,true), set_config('t.d',d::text,true), set_config('t.l',l::text,true),
  set_config('t.q',q::text,true), set_config('t.bc',bc::text,true);
end $$;
create function pg_temp.note(p_type text,p_entity text,p_id text,p_data jsonb default '{}',p_title text default 'T',p_body text default 'B')
returns text language plpgsql as $$
declare v uuid;
begin
 v:=private.enqueue_notification('a7511111-1111-1111-1111-111111111111',p_type::public.notification_type,p_title,p_body,p_entity,p_id::uuid,p_data);
 return (select title||' | '||body||' | '||(data->>'workspace') from public.notifications where id=v);
end $$;

select is((select title||' | '||body from public.notifications where entity_id=current_setting('t.debt')::uuid and type='ledger_created'),
 'دين جديد لدى Shop75 | سُجّل عليك دين بمبلغ 2,000 ر.ي. افتح حسابك لمراجعة التفاصيل.','NT-01: a debt');
select is((select title||' | '||body from public.notifications where entity_id=current_setting('t.pay')::uuid and type='ledger_created'),
 'سداد جديد لدى Shop75 | سُجّل سدادك بمبلغ 1,050.50 ر.ي. افتح حسابك لمعرفة رصيدك.','NT-02: a payment');
select is(pg_temp.note('ledger_confirmed','ledger_entry',current_setting('t.debt')),
 'تأكيد عملية من Salem | أكّد العميل صحة دين بمبلغ 2,000 ر.ي. | merchant','NT-03: a confirmation');
select is(pg_temp.note('ledger_disputed','dispute',current_setting('t.d')),
 'اعتراض جديد من Salem | الاعتراض على دين بمبلغ 2,000 ر.ي. افتحه لمراجعته والرد عليه. | merchant','NT-04: a dispute');
select is(pg_temp.note('dispute_reply','dispute',current_setting('t.d'),'{"workspace":"merchant"}'),
 'رد على الاعتراض من Salem | الاعتراض على دين بمبلغ 2,000 ر.ي. افتحه لقراءة الرد. | merchant','NT-05: the customer replied');
select is(pg_temp.note('dispute_reply','dispute',current_setting('t.d'),'{"workspace":"customer"}'),
 'رد على اعتراضك من Shop75 | الاعتراض على دين بمبلغ 2,000 ر.ي. افتحه لقراءة الرد. | customer','NT-06: the store replied');
select is(pg_temp.note('dispute_resolved','dispute',current_setting('t.d'),'{"resolution":"accepted"}'),
 'نتيجة اعتراضك لدى Shop75 | قُبل اعتراضك على دين بمبلغ 2,000 ر.ي. افتحه لمعرفة التفاصيل. | customer','NT-07: accepted');
select matches(pg_temp.note('dispute_resolved','dispute',current_setting('t.d'),'{"resolution":"partially_accepted"}'),'قُبل جزء من اعتراضك','NT-08: partly accepted');
select matches(pg_temp.note('dispute_resolved','dispute',current_setting('t.d'),'{"resolution":"rejected"}'),'لم يُقبل اعتراضك','NT-09: rejected');
select matches(pg_temp.note('dispute_resolved','dispute',current_setting('t.d')),'انتهت مراجعة اعتراضك','NT-10: an unknown result claims nothing');
select is(pg_temp.note('link_request','link_request',current_setting('t.l')),
 'طلب ربط من Shop75 | اقبل الطلب لترى عملياتك ورصيدك لدى المتجر. القبول لا يعني تأكيد الديون. | customer','NT-11: a link request goes to the customer');
select is(pg_temp.note('link_request','link_request',current_setting('t.l'),'{}','تم قبول الربط'),
 'تم قبول الربط من Salem | أصبح العميل يرى عملياته ورصيده لديك. | merchant','NT-12: its answer to the store');
select is(pg_temp.note('link_request','link_request',current_setting('t.l'),'{}','تم رفض الربط'),
 'تم رفض الربط من Salem | لم يقبل العميل ربط حسابه بمتجرك. | merchant','NT-13: a refusal too');
select is(pg_temp.note('system','shop_request',current_setting('t.q'),'{"workspace":"merchant"}'),
 'رسالة من Salem | بخصوص: Rice. افتح المحادثة للرد. | merchant','NT-14: a customer wrote');
insert into public.shop_request_messages(id,request_id,sender_user_id,sender_workspace,body,status_event)
 values(gen_random_uuid(),current_setting('t.q')::uuid,'a7511111-1111-1111-1111-111111111111','merchant','Yes','accepted');
select is(pg_temp.note('system','shop_request',current_setting('t.q'),'{"workspace":"customer"}'),
 'تم قبول طلبك لدى Shop75 | بخصوص: Rice. افتح المحادثة للتفاصيل. | customer','NT-15: the store accepted');
select is(pg_temp.note('system','business_customer',current_setting('t.bc'),'{"currency_code":"YER"}'),
 'بلغ حد الائتمان: Salem | الرصيد 949.50 ر.ي، والحد 2,500 ر.ي. راجع الحساب قبل إضافة دين جديد. | merchant','NT-16: the credit limit');
select is(pg_temp.note('system','payment_notice',gen_random_uuid()::text,'{"workspace":"merchant"}','T','سداد 3,000 SAR ثم 5 USD.'),
 'T | سداد 3,000 ر.س ثم 5 $. | merchant','NT-17: other texts show symbols');
select is(pg_temp.note('ledger_disputed','dispute',gen_random_uuid()::text),'T | B | merchant','NT-18: a missing dispute keeps the text');
select is(pg_temp.note('link_request','link_request',gen_random_uuid()::text),'T | اقبل الطلب لترى عملياتك ورصيدك لدى المتجر. القبول لا يعني تأكيد الديون. | customer','NT-19: a missing link keeps the title');
select is(pg_temp.note('system','shop_request',gen_random_uuid()::text,'{"workspace":"customer"}'),'T | B | customer','NT-20: a missing request keeps the text');
select is((select count(*)::int from public.automation_rules r join public.business_customers c using(business_id)
 where c.id=current_setting('t.bc')::uuid and r.rule_key like 'default_%due%' and r.message_template like '%{amount} {currency}%'),2,'NT-21: default reminders name the amount');
select is((select count(*)::int from public.automation_rules where message_template like '%منذ {sla_days} أيام لدى {business_name}. راجع الاعتراض ورد على العميل.'),0,'NT-22: no store keeps the old default');

select * from finish();
rollback;
