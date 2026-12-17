-- Recovered on 2026-12-17 from the staging project's migration history
-- (supabase_migrations.schema_migrations). It was applied to staging on
-- 2026-10-25 but never committed to this repository.

create table public.ledger_entry_amendments (
 id uuid primary key,
 business_id uuid not null references public.businesses(id),
 user_id uuid not null references auth.users(id),
 original_entry_id uuid not null unique references public.ledger_entries(id),
 reversal_entry_id uuid not null references public.ledger_entries(id),
 replacement_entry_id uuid not null references public.ledger_entries(id),
 before_data jsonb not null, after_data jsonb not null,
 reason text not null, created_at timestamptz not null default now()
);
alter table public.ledger_entry_amendments enable row level security;
revoke all on public.ledger_entry_amendments from public,anon,authenticated;
grant select on public.ledger_entry_amendments to authenticated;
create policy amendments_read_member on public.ledger_entry_amendments for select to authenticated
 using(private.is_business_member(business_id,null));

create function public.amend_ledger_entry(p_entry_id uuid,p_amount numeric,p_description text,
 p_request_id uuid,p_reversal_request_id uuid,p_reason text,p_expected_request_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_original public.ledger_entries%rowtype; v_saved public.ledger_entry_amendments%rowtype;
 v_reversal uuid; v_new uuid; v_balance numeric; v_allow boolean;
begin
 if auth.uid() is null then raise exception 'Not authorized' using errcode='42501'; end if;
 if p_request_id is null or p_reversal_request_id is null or p_request_id=p_reversal_request_id then
  raise exception 'Invalid amendment identifiers' using errcode='22023'; end if;
 perform pg_advisory_xact_lock(hashtextextended(p_request_id::text,0));
 select * into v_saved from public.ledger_entry_amendments where id=p_request_id;
 if found then
  if v_saved.user_id<>auth.uid() or v_saved.original_entry_id<>p_entry_id
    or (v_saved.after_data->>'amount')::numeric is distinct from p_amount
    or v_saved.after_data->>'description' is distinct from btrim(p_description)
    or v_saved.reason is distinct from btrim(p_reason) then
   raise exception 'Amendment request changed' using errcode='22023'; end if;
  return jsonb_build_object('replacement_id',v_saved.replacement_entry_id,'reversal_id',v_saved.reversal_entry_id);
 end if;
 select * into v_original from public.ledger_entries where id=p_entry_id;
 if not found then raise exception 'Entry not found' using errcode='22023'; end if;
 perform 1 from public.business_customers where id=v_original.business_customer_id for update;
 select * into v_original from public.ledger_entries where id=p_entry_id for update;
 if v_original.created_by_user_id<>auth.uid() or not private.is_business_member(v_original.business_id,array['owner','admin','accountant','cashier']::public.business_role[]) then
  raise exception 'Only the author can amend this entry' using errcode='42501'; end if;
 if p_expected_request_id is distinct from v_original.client_request_id
  or v_original.entry_type not in ('debt','payment','discount','opening_balance')
  or exists(select 1 from public.ledger_entries where reversal_of_entry_id=p_entry_id) then
  raise exception 'Entry changed or already corrected; refresh before editing' using errcode='40001'; end if;
 if exists(select 1 from public.disputes d join public.dispute_state ds on ds.dispute_id=d.id
  where d.entry_id=p_entry_id and ds.status in ('open','awaiting_merchant','awaiting_customer','escalated')) then
  raise exception 'Resolve the active dispute first' using errcode='22023'; end if;
 if p_amount is null or p_amount<=0 or length(btrim(coalesce(p_description,''))) not between 2 and 500
  or length(btrim(coalesce(p_reason,''))) not between 2 and 500 then
  raise exception 'Invalid amendment data' using errcode='22023'; end if;
 if exists(select 1 from public.ledger_entries where business_id=v_original.business_id and client_request_id in(p_request_id,p_reversal_request_id)) then
  raise exception 'Amendment identifier already used' using errcode='22023'; end if;
 -- Both rows and the audit record commit atomically. Validate the FINAL balance,
 -- rather than forbidding the transient balance between reversal and replacement.
 insert into public.ledger_entries(business_id,business_customer_id,customer_id,entry_type,direction,amount,currency_code,description,occurred_at,reversal_of_entry_id,client_request_id,created_by_user_id)
 values(v_original.business_id,v_original.business_customer_id,v_original.customer_id,'reversal',case when v_original.direction='debit' then 'credit'::public.ledger_direction else 'debit'::public.ledger_direction end,
 v_original.amount,v_original.currency_code,'تصحيح: '||btrim(p_reason),v_original.occurred_at,p_entry_id,p_reversal_request_id,auth.uid()) returning id into v_reversal;
 if v_original.entry_type='discount' then
  v_new:=private.command_apply_customer_discount(v_original.business_customer_id,p_amount,btrim(p_description),v_original.occurred_at,p_request_id,v_original.currency_code);
 else
  v_new:=private.command_create_ledger_entry(v_original.business_customer_id,v_original.entry_type,p_amount,btrim(p_description),v_original.occurred_at,v_original.due_date,v_original.external_reference,p_request_id,null,
   v_original.category::text,v_original.payment_method::text,v_original.reference_number,v_original.bank_or_agent_name,v_original.attachment_url,v_original.currency_code);
 end if;
 select coalesce(sum(case when direction='debit' then amount else -amount end),0) into v_balance from public.ledger_entries where business_customer_id=v_original.business_customer_id and currency_code=v_original.currency_code;
 select allow_customer_credit_balance into v_allow from public.business_accounting_settings where business_id=v_original.business_id;
 if v_balance<0 and not coalesce(v_allow,true) then raise exception 'Correction would push the customer balance below zero' using errcode='22023'; end if;
 insert into public.ledger_entry_amendments values(p_request_id,v_original.business_id,auth.uid(),p_entry_id,v_reversal,v_new,to_jsonb(v_original),(select to_jsonb(e) from public.ledger_entries e where id=v_new),btrim(p_reason),now());
 return jsonb_build_object('replacement_id',v_new,'reversal_id',v_reversal);
end $$;
revoke all on function public.amend_ledger_entry(uuid,numeric,text,uuid,uuid,text,uuid) from public,anon;
grant execute on function public.amend_ledger_entry(uuid,numeric,text,uuid,uuid,text,uuid) to authenticated;

create table private.credit_limit_alert_state (
 business_customer_id uuid not null references public.business_customers(id),
 currency_code text not null,
 is_reached boolean not null default false,
 primary key(business_customer_id,currency_code)
);
alter table private.credit_limit_alert_state enable row level security;
revoke all on private.credit_limit_alert_state from public,anon,authenticated;
create function private.check_credit_limit(p_customer uuid) returns void language plpgsql security definer set search_path='' as $$
declare v_customer public.business_customers%rowtype; v_currency text; v_owner uuid;
 v_balance numeric; v_before boolean; v_reached boolean;
begin
 select * into v_customer from public.business_customers where id=p_customer for update;
 if not found then return; end if;
 select owner_user_id into v_owner from public.businesses where id=v_customer.business_id;
 for v_currency in select currency_code::text from public.businesses where id=v_customer.business_id
  union select currency_code::text from public.ledger_entries where business_customer_id=p_customer loop
 select coalesce(sum(case when direction='debit' then amount else -amount end),0) into v_balance from public.ledger_entries where business_customer_id=p_customer and currency_code=v_currency;
 v_reached:=v_customer.credit_limit is not null and v_balance>=v_customer.credit_limit;
 insert into private.credit_limit_alert_state values(p_customer,v_currency,false) on conflict do nothing;
 select is_reached into v_before from private.credit_limit_alert_state where business_customer_id=p_customer and currency_code=v_currency for update;
 update private.credit_limit_alert_state set is_reached=v_reached where business_customer_id=p_customer and currency_code=v_currency;
 if v_reached and not v_before then
  perform private.enqueue_notification(v_owner,'system','تنبيه الحد الائتماني',v_customer.local_display_name||' • الرصيد: '||v_balance::text||' '||v_currency||' • الحد: '||v_customer.credit_limit::text,'business_customer',p_customer,jsonb_build_object('business_id',v_customer.business_id,'currency_code',v_currency));
 end if;
 end loop;
end $$;
create function private.credit_limit_changed() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if tg_table_name='ledger_entries' then
  perform private.check_credit_limit(new.business_customer_id);
 else
  perform private.check_credit_limit(new.id);
 end if;
 return new;
end $$;
revoke all on function private.check_credit_limit(uuid),private.credit_limit_changed() from public,anon,authenticated;
-- Deferred evaluation prevents a correction's intermediate reversal from
-- creating a false recovery/threshold-crossing notification.
create constraint trigger trg_credit_limit_entry after insert on public.ledger_entries
 deferrable initially deferred for each row execute function private.credit_limit_changed();
create constraint trigger trg_credit_limit_profile after update on public.business_customers
 deferrable initially deferred for each row when(old.credit_limit is distinct from new.credit_limit) execute function private.credit_limit_changed();
notify pgrst,'reload schema';
