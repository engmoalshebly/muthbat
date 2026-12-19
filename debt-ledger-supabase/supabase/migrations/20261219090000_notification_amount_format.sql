-- Push and in-app notification bodies printed ledger amounts with the column's
-- full scale (e.g. "100.0000"). Format them the way the app shows money:
-- thousands separators, no decimals for whole amounts, two decimals otherwise.

create or replace function private.format_notification_amount(p_amount numeric)
returns text language sql immutable set search_path='' as $$
 select case
  when p_amount = trunc(p_amount) then pg_catalog.to_char(p_amount,'FM999,999,999,999,990')
  else pg_catalog.to_char(round(p_amount,2),'FM999,999,999,999,990.00')
 end
$$;
revoke all on function private.format_notification_amount(numeric) from public,anon,authenticated;

create or replace function private.enrich_financial_notification() returns trigger
language plpgsql security definer set search_path='' as $$
declare e public.ledger_entries; v_business text; v_label text;
begin
 if new.type='ledger_created' and new.entity_type='ledger_entry' then
  select * into e from public.ledger_entries where id=new.entity_id;
  select name into v_business from public.businesses where id=e.business_id;
  v_label:=case e.entry_type::text when 'debt' then 'دين جديد' when 'payment' then 'سداد جديد' when 'discount' then 'خصم جديد' when 'reversal' then 'تصحيح عملية' when 'opening_balance' then 'رصيد افتتاحي' else 'عملية جديدة' end;
  new.title:=v_label || ' من ' || coalesce(v_business,'المحل');
  new.body:='تم تسجيل ' || v_label || ' بمبلغ ' || private.format_notification_amount(e.amount) || ' ' || e.currency_code || '. راجع التفاصيل في حسابك.';
  new.data:=new.data || jsonb_build_object('business_id',e.business_id,'business_customer_id',e.business_customer_id,'entry_type',e.entry_type,'currency',e.currency_code);
 end if;
 return new;
end $$;
revoke all on function private.enrich_financial_notification() from public,anon,authenticated;
