-- Additive closure for DB-vs-UI gaps:
-- 1) Linked customers can read ledger_entry_amendments (before/after + reason)
--    for entries belonging to their relationship.
-- 2) amend_ledger_entry gains an optional trailing p_items jsonb parameter:
--      * When p_items is provided, replacement entry receives normalized items.
--      * When p_items is null and an itemized debt's description-only is
--        amended (amount unchanged), its items are preserved on the replacement.
-- 3) Revoke stray execute grants from anon on functions in schema public.

begin;

drop policy if exists amendments_read_member on public.ledger_entry_amendments;
create policy amendments_read_allowed on public.ledger_entry_amendments
for select to authenticated
using (
  private.is_business_member(business_id, null)
  or exists (
    select 1 from public.ledger_entries le
     where (le.id = ledger_entry_amendments.original_entry_id
            or le.id = ledger_entry_amendments.replacement_entry_id)
       and private.can_customer_access_business_customer(le.business_customer_id)
  )
);

drop function if exists public.amend_ledger_entry(uuid,numeric,text,uuid,uuid,text,uuid);

create function public.amend_ledger_entry(
  p_entry_id uuid,
  p_amount numeric,
  p_description text,
  p_request_id uuid,
  p_reversal_request_id uuid,
  p_reason text,
  p_expected_request_id uuid,
  p_items jsonb default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_original public.ledger_entries%rowtype;
  v_saved public.ledger_entry_amendments%rowtype;
  v_reversal uuid;
  v_new uuid;
  v_balance numeric;
  v_allow boolean;
  v_has_items boolean := false;
begin
  if auth.uid() is null then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  if p_request_id is null or p_reversal_request_id is null or p_request_id = p_reversal_request_id then
    raise exception 'Invalid amendment identifiers' using errcode = '22023';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_request_id::text, 0));

  select * into v_saved from public.ledger_entry_amendments where id = p_request_id;
  if found then
    if v_saved.user_id <> auth.uid()
       or v_saved.original_entry_id <> p_entry_id
       or (v_saved.after_data->>'amount')::numeric is distinct from p_amount
       or v_saved.after_data->>'description' is distinct from btrim(p_description)
       or v_saved.reason is distinct from btrim(p_reason) then
      raise exception 'Amendment request changed' using errcode = '22023';
    end if;
    return jsonb_build_object(
      'replacement_id', v_saved.replacement_entry_id,
      'reversal_id', v_saved.reversal_entry_id
    );
  end if;

  select * into v_original from public.ledger_entries where id = p_entry_id;
  if not found then
    raise exception 'Entry not found' using errcode = '22023';
  end if;

  perform 1 from public.business_customers where id = v_original.business_customer_id for update;
  select * into v_original from public.ledger_entries where id = p_entry_id for update;

  if v_original.created_by_user_id <> auth.uid()
     or not private.is_business_member(
       v_original.business_id,
       array['owner','admin','accountant','cashier']::public.business_role[]
     ) then
    raise exception 'Only the author can amend this entry' using errcode = '42501';
  end if;

  if p_expected_request_id is distinct from v_original.client_request_id
     or v_original.entry_type not in ('debt','payment','discount','opening_balance')
     or exists (select 1 from public.ledger_entries where reversal_of_entry_id = p_entry_id) then
    raise exception 'Entry changed or already corrected; refresh before editing' using errcode = '40001';
  end if;

  if exists (
    select 1
      from public.disputes d
      join public.dispute_state ds on ds.dispute_id = d.id
     where d.entry_id = p_entry_id
       and ds.status in ('open','awaiting_merchant','awaiting_customer','escalated')
  ) then
    raise exception 'Resolve the active dispute first' using errcode = '22023';
  end if;

  if p_amount is null
     or p_amount <= 0
     or length(btrim(coalesce(p_description, ''))) not between 2 and 500
     or length(btrim(coalesce(p_reason, ''))) not between 2 and 500 then
    raise exception 'Invalid amendment data' using errcode = '22023';
  end if;

  if exists (
    select 1 from public.ledger_entries
     where business_id = v_original.business_id
       and client_request_id in (p_request_id, p_reversal_request_id)
  ) then
    raise exception 'Amendment identifier already used' using errcode = '22023';
  end if;

  insert into public.ledger_entries(
    business_id, business_customer_id, customer_id, entry_type, direction,
    amount, currency_code, description, occurred_at, reversal_of_entry_id,
    client_request_id, created_by_user_id
  ) values (
    v_original.business_id,
    v_original.business_customer_id,
    v_original.customer_id,
    'reversal',
    case when v_original.direction = 'debit'
         then 'credit'::public.ledger_direction
         else 'debit'::public.ledger_direction end,
    v_original.amount,
    v_original.currency_code,
    'تصحيح: ' || btrim(p_reason),
    v_original.occurred_at,
    p_entry_id,
    p_reversal_request_id,
    auth.uid()
  ) returning id into v_reversal;

  if v_original.entry_type = 'discount' then
    if p_items is not null then
      raise exception 'Items are only supported for debt entries' using errcode = '22023';
    end if;
    v_new := private.command_apply_customer_discount(
      v_original.business_customer_id,
      p_amount,
      btrim(p_description),
      v_original.occurred_at,
      p_request_id,
      v_original.currency_code
    );
  elsif p_items is not null then
    v_new := private.command_create_ledger_entry_with_items(
      p_business_customer_id := v_original.business_customer_id,
      p_entry_type := v_original.entry_type,
      p_amount := p_amount,
      p_description := btrim(p_description),
      p_category := v_original.category::text,
      p_payment_method := v_original.payment_method::text,
      p_reference_number := v_original.reference_number,
      p_bank_or_agent_name := v_original.bank_or_agent_name,
      p_attachment_url := v_original.attachment_url,
      p_occurred_at := v_original.occurred_at,
      p_due_date := v_original.due_date,
      p_external_reference := v_original.external_reference,
      p_client_request_id := p_request_id,
      p_source_device_id := null,
      p_currency_code := v_original.currency_code,
      p_items := p_items
    );
  else
    v_new := private.command_create_ledger_entry(
      v_original.business_customer_id,
      v_original.entry_type,
      p_amount,
      btrim(p_description),
      v_original.occurred_at,
      v_original.due_date,
      v_original.external_reference,
      p_request_id,
      null,
      v_original.category::text,
      v_original.payment_method::text,
      v_original.reference_number,
      v_original.bank_or_agent_name,
      v_original.attachment_url,
      v_original.currency_code
    );
    if v_original.entry_type = 'debt' and p_amount = v_original.amount then
      select exists (
        select 1 from public.ledger_entry_items where entry_id = p_entry_id
      ) into v_has_items;
      if v_has_items then
        insert into public.ledger_entry_items(
          entry_id, line_no, item_name, unit, quantity, unit_price, line_total
        )
        select v_new, line_no, item_name, unit, quantity, unit_price, line_total
          from public.ledger_entry_items
         where entry_id = p_entry_id
         order by line_no;
      end if;
    end if;
  end if;

  select coalesce(sum(case when direction = 'debit' then amount else -amount end), 0)
    into v_balance
    from public.ledger_entries
   where business_customer_id = v_original.business_customer_id
     and currency_code = v_original.currency_code;
  select allow_customer_credit_balance
    into v_allow
    from public.business_accounting_settings
   where business_id = v_original.business_id;
  if v_balance < 0 and not coalesce(v_allow, true) then
    raise exception 'Correction would push the customer balance below zero' using errcode = '22023';
  end if;

  insert into public.ledger_entry_amendments values (
    p_request_id,
    v_original.business_id,
    auth.uid(),
    p_entry_id,
    v_reversal,
    v_new,
    to_jsonb(v_original),
    (select to_jsonb(e) from public.ledger_entries e where id = v_new),
    btrim(p_reason),
    now()
  );

  return jsonb_build_object('replacement_id', v_new, 'reversal_id', v_reversal);
end;
$$;

revoke all on function public.amend_ledger_entry(uuid,numeric,text,uuid,uuid,text,uuid,jsonb) from public, anon;
grant execute on function public.amend_ledger_entry(uuid,numeric,text,uuid,uuid,text,uuid,jsonb) to authenticated;

-- Remove anon execute permissions on public RPCs.
-- Functions get EXECUTE for PUBLIC by default, and anon inherits PUBLIC, so
-- revoking from anon alone changes nothing. Each function that still relies on
-- the PUBLIC grant first gets explicit grants for the roles that use it, then
-- loses the PUBLIC grant. Event-trigger and extension functions are skipped.
do $$
declare
  r record;
begin
  for r in
    select p.oid::regprocedure as sig
      from pg_catalog.pg_proc p
      join pg_catalog.pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.prokind = 'f'
       and p.prorettype <> 'pg_catalog.event_trigger'::pg_catalog.regtype
       and not exists (
         select 1 from pg_catalog.pg_depend d
          where d.classid = 'pg_catalog.pg_proc'::pg_catalog.regclass
            and d.objid = p.oid
            and d.deptype = 'e'
       )
       and exists (
         select 1
           from pg_catalog.aclexplode(coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))) a
          where a.grantee = 0 and a.privilege_type = 'EXECUTE'
       )
  loop
    execute format('grant execute on function %s to authenticated, service_role', r.sig);
    execute format('revoke execute on function %s from public, anon', r.sig);
  end loop;
end
$$;

revoke execute on all functions in schema public from anon;

notify pgrst, 'reload schema';

commit;
