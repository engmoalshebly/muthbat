-- Itemized debt entries (فاتورة مفصلة: الصنف، الكمية، سعر الوحدة).
--
-- Items are a breakdown of a single debt entry, never ledger entries of their
-- own: balances, journals and statements keep reading ledger_entries.amount.
-- The server recomputes every line total and requires
--   sum(round(quantity * unit_price, currency scale)) = entry amount
-- so an itemized entry can never disagree with the balance it posts.
--
-- Contract:
--   * public.create_ledger_entry gains an optional trailing p_items jsonb.
--     Clients that do not send it (older app versions, queued offline
--     payloads, dispute corrections) behave exactly as before.
--   * p_items: null or [] = no items; otherwise a JSON array (1..50) of
--     {"name": text, "unit": text|null, "quantity": number|text,
--      "unit_price": number|text}.
--   * Items are only accepted on 'debt' entries.
--   * If p_description is blank and items are present, the description is
--     generated from the items ("سكر ×2، أرز ×1") so every consumer that only
--     reads the description (older apps, notifications, statements) still
--     shows something meaningful.
--   * Items are immutable, like the entry itself. Corrections are a reversal
--     plus a new entry.
--   * A replay of the same client_request_id returns the existing entry and
--     never attaches, duplicates or changes items.
--   * private.command_create_ledger_entry is intentionally unchanged: the
--     dispute-resolution paths call it positionally and must keep working.

begin;

create table public.ledger_entry_items (
  id uuid primary key default gen_random_uuid(),
  entry_id uuid not null references public.ledger_entries(id) on delete restrict,
  line_no smallint not null check (line_no between 1 and 50),
  item_name text not null check (char_length(item_name) between 1 and 120 and item_name = btrim(item_name)),
  unit text check (unit is null or (char_length(unit) between 1 and 20 and unit = btrim(unit))),
  quantity numeric(14,3) not null check (quantity > 0),
  unit_price numeric(20,4) not null check (unit_price >= 0),
  line_total numeric(20,4) not null check (line_total >= 0),
  created_at timestamptz not null default now(),
  unique (entry_id, line_no)
);

comment on table public.ledger_entry_items is
  'Immutable item breakdown of a debt ledger entry. Sum of line_total equals ledger_entries.amount.';

create trigger trg_ledger_entry_items_immutable
before update or delete on public.ledger_entry_items
for each row execute function private.prevent_update_delete();

alter table public.ledger_entry_items enable row level security;

-- Same visibility as the parent entry (see ledger_entries_select_allowed).
create policy ledger_entry_items_select_allowed on public.ledger_entry_items
for select to authenticated
using (exists(
  select 1 from public.ledger_entries le
   where le.id = ledger_entry_items.entry_id
     and (private.is_business_member(le.business_id,null)
          or private.can_customer_access_business_customer(le.business_customer_id))
));

revoke all on table public.ledger_entry_items from public, anon, authenticated;
grant select on table public.ledger_entry_items to authenticated;

-- Returns null for anything that is not a plain decimal number, so the caller
-- can raise a stable, user-mappable error instead of a raw cast failure.
create or replace function private.parse_item_number(p_value jsonb)
returns numeric
language plpgsql
immutable
set search_path = ''
as $$
declare v_text text;
begin
  if p_value is null or jsonb_typeof(p_value) not in ('number','string') then
    return null;
  end if;
  v_text := btrim(p_value #>> '{}');
  if v_text !~ '^[0-9]+(\.[0-9]+)?$' then
    return null;
  end if;
  return v_text::numeric;
end;
$$;

-- Validates the shape of p_items without touching any table. Returns null when
-- there are no items, otherwise a normalized array:
--   [{"line_no":1,"name":"سكر","unit":"كيس","quantity":2,"unit_price":15000}, ...]
create or replace function private.normalize_ledger_entry_items(p_items jsonb)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_item jsonb;
  v_line integer := 0;
  v_name text;
  v_unit text;
  v_quantity numeric;
  v_price numeric;
  v_result jsonb := '[]'::jsonb;
begin
  if p_items is null or jsonb_typeof(p_items) = 'null' then
    return null;
  end if;
  if jsonb_typeof(p_items) <> 'array' then
    raise exception 'Items must be a list' using errcode='22023';
  end if;
  if jsonb_array_length(p_items) = 0 then
    return null;
  end if;
  if jsonb_array_length(p_items) > 50 then
    raise exception 'Too many items (max 50)' using errcode='22023';
  end if;

  for v_item in select value from jsonb_array_elements(p_items) loop
    v_line := v_line + 1;
    if jsonb_typeof(v_item) <> 'object' then
      raise exception 'Invalid item at line %', v_line using errcode='22023';
    end if;

    v_name := btrim(coalesce(v_item->>'name',''));
    if char_length(v_name) not between 1 and 120 then
      raise exception 'Item name is required (max 120 characters) at line %', v_line using errcode='22023';
    end if;

    v_unit := nullif(btrim(coalesce(v_item->>'unit','')),'');
    if v_unit is not null and char_length(v_unit) > 20 then
      raise exception 'Item unit is too long (max 20 characters) at line %', v_line using errcode='22023';
    end if;

    v_quantity := private.parse_item_number(v_item->'quantity');
    if v_quantity is null or v_quantity <= 0 or v_quantity <> round(v_quantity,3) or v_quantity >= 100000000000 then
      raise exception 'Invalid item quantity at line %', v_line using errcode='22023';
    end if;

    v_price := private.parse_item_number(v_item->'unit_price');
    if v_price is null or v_price <> round(v_price,4) or v_price >= 10000000000000000 then
      raise exception 'Invalid item unit price at line %', v_line using errcode='22023';
    end if;

    v_result := v_result || jsonb_build_array(jsonb_build_object(
      'line_no', v_line,
      'name', v_name,
      'unit', v_unit,
      'quantity', v_quantity,
      'unit_price', v_price
    ));
  end loop;

  return v_result;
end;
$$;

-- "سكر ×2، أرز ×1.5" — trimmed to the 500-character description limit.
create or replace function private.ledger_items_description(p_items jsonb)
returns text
language sql
immutable
set search_path = ''
as $$
  select left(string_agg(
           (i->>'name') || ' ×' || trim_scale((i->>'quantity')::numeric)::text,
           '، ' order by (i->>'line_no')::integer),
         500)
    from jsonb_array_elements(p_items) as i
$$;

create or replace function private.command_create_ledger_entry_with_items(
  p_business_customer_id uuid,
  p_entry_type public.ledger_entry_type,
  p_amount numeric,
  p_description text,
  p_category text default 'goods',
  p_payment_method text default 'cash',
  p_reference_number text default null,
  p_bank_or_agent_name text default null,
  p_attachment_url text default null,
  p_occurred_at timestamptz default now(),
  p_due_date date default null,
  p_external_reference text default null,
  p_client_request_id uuid default gen_random_uuid(),
  p_source_device_id uuid default null,
  p_currency_code varchar default null,
  p_items jsonb default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_items jsonb := private.normalize_ledger_entry_items(p_items);
  v_request_id uuid := coalesce(p_client_request_id, gen_random_uuid());
  v_description text := p_description;
  v_existing uuid;
  v_id uuid;
  v_entry public.ledger_entries%rowtype;
  v_scale smallint;
  v_total numeric := 0;
  v_item jsonb;
begin
  if v_items is not null then
    if p_entry_type is distinct from 'debt' then
      raise exception 'Items are only allowed on debt entries' using errcode='22023';
    end if;
    if length(trim(coalesce(p_description,''))) < 2 then
      v_description := private.ledger_items_description(v_items);
    end if;
  end if;

  -- Serialize with concurrent replays of the same request on this customer
  -- (command_create_ledger_entry takes the same row lock), so "was this entry
  -- created by this call?" is decided reliably below.
  perform 1 from public.business_customers where id = p_business_customer_id for update;
  select le.id into v_existing
    from public.ledger_entries le
   where le.business_customer_id = p_business_customer_id
     and le.client_request_id = v_request_id;

  -- All authorization, currency, limit and idempotency rules live here.
  v_id := private.command_create_ledger_entry(
    p_business_customer_id := p_business_customer_id,
    p_entry_type := p_entry_type,
    p_amount := p_amount,
    p_description := v_description,
    p_occurred_at := p_occurred_at,
    p_due_date := p_due_date,
    p_external_reference := p_external_reference,
    p_client_request_id := v_request_id,
    p_source_device_id := p_source_device_id,
    p_category := p_category,
    p_payment_method := p_payment_method,
    p_reference_number := p_reference_number,
    p_bank_or_agent_name := p_bank_or_agent_name,
    p_attachment_url := p_attachment_url,
    p_currency_code := p_currency_code
  );

  -- Replays return the original entry untouched.
  if v_items is null or v_existing is not null then
    return v_id;
  end if;

  select * into v_entry from public.ledger_entries where id = v_id;
  select decimal_scale into v_scale from public.currencies where code = v_entry.currency_code;
  if v_scale is null then
    raise exception 'Currency % is not active', v_entry.currency_code using errcode='22023';
  end if;

  select coalesce(sum(round((i->>'quantity')::numeric * (i->>'unit_price')::numeric, v_scale)),0)
    into v_total
    from jsonb_array_elements(v_items) as i;
  if v_total <> v_entry.amount then
    raise exception 'Items total % does not match amount %', v_total, v_entry.amount using errcode='22023';
  end if;

  for v_item in select value from jsonb_array_elements(v_items) loop
    insert into public.ledger_entry_items(entry_id,line_no,item_name,unit,quantity,unit_price,line_total)
    values(
      v_id,
      (v_item->>'line_no')::smallint,
      v_item->>'name',
      v_item->>'unit',
      (v_item->>'quantity')::numeric,
      (v_item->>'unit_price')::numeric,
      round((v_item->>'quantity')::numeric * (v_item->>'unit_price')::numeric, v_scale)
    );
  end loop;

  return v_id;
end;
$$;

-- Replace the public contract with one that has a trailing optional p_items.
-- Dropping first avoids two overloads that PostgREST could not disambiguate.
drop function if exists public.create_ledger_entry(
  uuid,public.ledger_entry_type,numeric,text,text,text,text,text,text,
  timestamptz,date,text,uuid,uuid,varchar
);

create function public.create_ledger_entry(
  p_business_customer_id uuid,
  p_entry_type public.ledger_entry_type,
  p_amount numeric,
  p_description text,
  p_category text default 'goods',
  p_payment_method text default 'cash',
  p_reference_number text default null,
  p_bank_or_agent_name text default null,
  p_attachment_url text default null,
  p_occurred_at timestamptz default now(),
  p_due_date date default null,
  p_external_reference text default null,
  p_client_request_id uuid default gen_random_uuid(),
  p_source_device_id uuid default null,
  p_currency_code varchar default null,
  p_items jsonb default null
)
returns uuid
language sql
set search_path = ''
as $$
  select private.command_create_ledger_entry_with_items(
    p_business_customer_id := p_business_customer_id,
    p_entry_type := p_entry_type,
    p_amount := p_amount,
    p_description := p_description,
    p_category := p_category,
    p_payment_method := p_payment_method,
    p_reference_number := p_reference_number,
    p_bank_or_agent_name := p_bank_or_agent_name,
    p_attachment_url := p_attachment_url,
    p_occurred_at := p_occurred_at,
    p_due_date := p_due_date,
    p_external_reference := p_external_reference,
    p_client_request_id := p_client_request_id,
    p_source_device_id := p_source_device_id,
    p_currency_code := p_currency_code,
    p_items := p_items
  )
$$;

revoke all on function private.parse_item_number(jsonb) from public, anon, authenticated;
revoke all on function private.normalize_ledger_entry_items(jsonb) from public, anon, authenticated;
revoke all on function private.ledger_items_description(jsonb) from public, anon, authenticated;
-- The helpers above run only inside the SECURITY DEFINER command below.

revoke all on function private.command_create_ledger_entry_with_items(
  uuid,public.ledger_entry_type,numeric,text,text,text,text,text,text,
  timestamptz,date,text,uuid,uuid,varchar,jsonb
) from public, anon;
grant execute on function private.command_create_ledger_entry_with_items(
  uuid,public.ledger_entry_type,numeric,text,text,text,text,text,text,
  timestamptz,date,text,uuid,uuid,varchar,jsonb
) to authenticated;

revoke all on function public.create_ledger_entry(
  uuid,public.ledger_entry_type,numeric,text,text,text,text,text,text,
  timestamptz,date,text,uuid,uuid,varchar,jsonb
) from public, anon;
grant execute on function public.create_ledger_entry(
  uuid,public.ledger_entry_type,numeric,text,text,text,text,text,text,
  timestamptz,date,text,uuid,uuid,varchar,jsonb
) to authenticated;

commit;
