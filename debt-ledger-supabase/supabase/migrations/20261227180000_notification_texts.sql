-- Clear notification texts: who, what and how much, worded for the reader.
-- The commands keep sending their short generic text; the trigger that already
-- rewrites ledger notices now completes the others too. Whatever it cannot
-- look up keeps the text it came with: a notice must never undo the entry,
-- reply or request that caused it.
begin;

-- "2,000 YER" -> "2,000 ر.ي", as the app shows money.
create function private.notification_currency_symbols(p_text text)
returns text language sql immutable set search_path='' as $$
 select regexp_replace(regexp_replace(regexp_replace(p_text,
  '(\d) YER\M','\1 ر.ي','g'),
  '(\d) SAR\M','\1 ر.س','g'),
  '(\d) USD\M','\1 $','g')
$$;
revoke all on function private.notification_currency_symbols(text) from public,anon,authenticated;

create or replace function private.enrich_financial_notification() returns trigger
language plpgsql security definer set search_path='' as $$
declare
 e public.ledger_entries; r public.shop_requests; bc public.business_customers;
 v_store text; v_customer text; v_amount text; v_entry text; v_event text; v_balance numeric;
 v_title text; v_body text;
 v_merchant boolean:=coalesce(new.data->>'_event_workspace',new.data->>'workspace')='merchant';
begin
 if new.entity_type='ledger_entry' and new.type in ('ledger_created','ledger_confirmed') then
  select * into e from public.ledger_entries where id=new.entity_id;
 elsif new.entity_type='dispute' and new.type in ('ledger_disputed','dispute_reply','dispute_resolved') then
  select le.* into e from public.disputes d join public.ledger_entries le on le.id=d.entry_id where d.id=new.entity_id;
 end if;

 if e.id is not null then
  select name into v_store from public.businesses where id=e.business_id;
  select local_display_name into v_customer from public.business_customers where id=e.business_customer_id;
  v_amount:=private.format_notification_amount(e.amount)||' '||e.currency_code;
  v_entry:=case e.entry_type::text when 'debt' then 'دين' when 'payment' then 'سداد' when 'discount' then 'خصم'
   when 'reversal' then 'تصحيح' when 'opening_balance' then 'رصيد افتتاحي' else 'عملية' end||' بمبلغ '||v_amount;
  case new.type::text
  when 'ledger_created' then
   -- Installed apps pick the icon from the words خصم، تصحيح and سداد here.
   v_title:=case e.entry_type::text when 'debt' then 'دين جديد' when 'payment' then 'سداد جديد' when 'discount' then 'خصم جديد'
    when 'reversal' then 'تصحيح عملية' when 'opening_balance' then 'رصيد افتتاحي' else 'عملية جديدة' end||' لدى '||coalesce(v_store,'المتجر');
   v_body:=case e.entry_type::text
    when 'debt' then 'سُجّل عليك دين بمبلغ '||v_amount||'. افتح حسابك لمراجعة التفاصيل.'
    when 'payment' then 'سُجّل سدادك بمبلغ '||v_amount||'. افتح حسابك لمعرفة رصيدك.'
    when 'discount' then 'سُجّل لك خصم بمبلغ '||v_amount||'. افتح حسابك لمعرفة رصيدك.'
    when 'reversal' then 'أُلغيت عملية سابقة بمبلغ '||v_amount||' وعُدّل رصيدك.'
    else 'سُجّل '||v_entry||'. افتح حسابك لمراجعة التفاصيل.' end;
   new.data:=new.data||jsonb_build_object('business_id',e.business_id,'business_customer_id',e.business_customer_id,'entry_type',e.entry_type,'currency',e.currency_code);
  when 'ledger_confirmed' then
   v_title:='تأكيد عملية من '||v_customer;
   v_body:='أكّد العميل صحة '||v_entry||'.';
  when 'ledger_disputed' then
   v_title:='اعتراض جديد من '||v_customer;
   v_body:='الاعتراض على '||v_entry||'. افتحه لمراجعته والرد عليه.';
  when 'dispute_reply' then
   v_title:=case when v_merchant then 'رد على الاعتراض من '||v_customer else 'رد على اعتراضك من '||v_store end;
   v_body:='الاعتراض على '||v_entry||'. افتحه لقراءة الرد.';
  when 'dispute_resolved' then
   v_title:='نتيجة اعتراضك لدى '||v_store;
   v_body:=case new.data->>'resolution'
    when 'accepted' then 'قُبل اعتراضك على '
    when 'partially_accepted' then 'قُبل جزء من اعتراضك على '
    when 'rejected' then 'لم يُقبل اعتراضك على '
    else 'انتهت مراجعة اعتراضك على ' end||v_entry||'. افتحه لمعرفة التفاصيل.';
  end case;

 elsif new.type='link_request' and new.entity_type='link_request' then
  select b.name,c.local_display_name into v_store,v_customer
   from public.customer_link_requests l join public.business_customers c on c.id=l.business_customer_id
   join public.businesses b on b.id=c.business_id where l.id=new.entity_id;
  -- A title that starts with «تم » is the answer, for the store: the
  -- workspace routing reads it, so the two kinds must stay that way.
  if new.title like 'تم %' then
   v_title:=new.title||' من '||v_customer;
   v_body:=case when new.title like 'تم قبول%' then 'أصبح العميل يرى عملياته ورصيده لديك.'
    else 'لم يقبل العميل ربط حسابه بمتجرك.' end;
  else
   v_title:='طلب ربط من '||v_store;
   v_body:='اقبل الطلب لترى عملياتك ورصيدك لدى المتجر. القبول لا يعني تأكيد الديون.';
  end if;

 elsif new.entity_type='shop_request' then
  select * into r from public.shop_requests where id=new.entity_id;
  select name into v_store from public.businesses where id=r.business_id;
  select local_display_name into v_customer from public.business_customers where id=r.business_customer_id;
  select m.status_event into v_event from public.shop_request_messages m
   where m.request_id=r.id and m.sender_workspace=case when v_merchant then 'customer' else 'merchant' end
   order by m.created_at desc,m.id limit 1;
  if v_merchant then
   v_title:=case when v_event='cancelled' then 'إلغاء طلب من ' else 'رسالة من ' end||v_customer;
   v_body:=case when v_event='cancelled' then 'ألغى العميل طلبه: '||r.subject
    else 'بخصوص: '||r.subject||'. افتح المحادثة للرد.' end;
  else
   v_title:=case v_event when 'accepted' then 'تم قبول طلبك لدى ' when 'declined' then 'لم يُقبل طلبك لدى '
    when 'completed' then 'اكتمل طلبك لدى ' else 'رسالة من ' end||v_store;
   v_body:='بخصوص: '||r.subject||'. افتح المحادثة للتفاصيل.';
  end if;

 elsif new.entity_type='business_customer' and new.data ? 'currency_code' then
  -- The credit-limit alert.
  select * into bc from public.business_customers where id=new.entity_id;
  select coalesce(sum(case when direction='debit' then amount else -amount end),0) into v_balance
   from public.ledger_entries where business_customer_id=bc.id and currency_code=new.data->>'currency_code';
  v_title:='بلغ حد الائتمان: '||bc.local_display_name;
  v_body:='الرصيد '||private.format_notification_amount(v_balance)||' '||(new.data->>'currency_code')||
   '، والحد '||private.format_notification_amount(bc.credit_limit)||' '||(new.data->>'currency_code')||'. راجع الحساب قبل إضافة دين جديد.';
 end if;

 new.title:=coalesce(v_title,new.title);
 new.body:=private.notification_currency_symbols(coalesce(v_body,new.body));
 return new;
end $$;
revoke all on function private.enrich_financial_notification() from public,anon,authenticated;

-- Installed apps read "2,000 YER" as "2,0 ر.ي"; the symbol is left alone.
-- Only grouped amounts: the apps still tidy older raw ones ("100.0000 YER"),
-- and could not once the code is gone.
update public.notifications set body=private.notification_currency_symbols(body)
where body ~ '\d,\d{3}(\.\d+)? (YER|SAR|USD)\M';

create or replace function private.install_default_notification_rules(p_business_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare b public.businesses;
begin
 select * into b from public.businesses where id=p_business_id;
 if not found then return; end if;
 insert into public.business_automation_settings(business_id,timezone)
 values(b.id,b.timezone) on conflict(business_id) do nothing;
 insert into public.automation_rules(business_id,rule_key,trigger_type,offset_days,channel,message_template,created_by_user_id)
 values
 (b.id,'default_due_day','on_due',0,'push','مرحبًا {customer_name}، حلّ اليوم موعد سداد {amount} {currency} لدى {business_name}. افتح حسابك لمراجعة التفاصيل.',b.owner_user_id),
 (b.id,'default_overdue_three_days','after_due',3,'push','مرحبًا {customer_name}، مضى موعد سداد {amount} {currency} لدى {business_name}. نرجو السداد أو التواصل مع المتجر.',b.owner_user_id),
 (b.id,'default_dispute_two_days','dispute_sla',2,'push','ما زال اعتراض أحد عملائك دون رد. افتحه لمراجعته والرد عليه.',b.owner_user_id)
 on conflict(business_id,rule_key) do nothing;
end $$;
revoke all on function private.install_default_notification_rules(uuid) from public,anon,authenticated;

-- Stores that never edited a default text get the new one; edited texts stay.
update public.automation_rules a set message_template=t.new_text
from (values
 ('default_due_day','مرحباً {customer_name}، لديك استحقاق اليوم لدى {business_name}. راجع حسابك للاطلاع على العمليات والرصيد الحالي.',
  'مرحبًا {customer_name}، حلّ اليوم موعد سداد {amount} {currency} لدى {business_name}. افتح حسابك لمراجعة التفاصيل.'),
 ('default_overdue_three_days','مرحباً {customer_name}، لديك استحقاق سابق لدى {business_name}. يرجى مراجعة حسابك والتواصل مع المحل عند الحاجة.',
  'مرحبًا {customer_name}، مضى موعد سداد {amount} {currency} لدى {business_name}. نرجو السداد أو التواصل مع المتجر.'),
 ('default_dispute_two_days','يوجد اعتراض لم تتم معالجته منذ {sla_days} أيام لدى {business_name}. راجع الاعتراض ورد على العميل.',
  'ما زال اعتراض أحد عملائك دون رد. افتحه لمراجعته والرد عليه.')
) t(rule_key,old_text,new_text)
where a.rule_key=t.rule_key and a.message_template=t.old_text;

commit;
