-- A linked customer tells the store "I paid", with the amount, the method and a
-- receipt. A notice never moves the balance: a store member confirms it by
-- recording the payment, or refuses it with a reason.
--
-- One notice becomes one payment. The entry carries the notice id as its
-- client_request_id, which ledger_entries already keeps unique per store, so a
-- double tap, two members or an offline retry all end in the same entry. The
-- notice id is made here, never by the customer.
begin;

create table public.payment_notices (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete restrict,
  business_customer_id uuid not null references public.business_customers(id) on delete restrict,
  customer_user_id uuid not null references auth.users(id) on delete restrict,
  client_request_id uuid not null,
  amount numeric(20,4) not null check (amount > 0),
  currency_code varchar(3) not null,
  payment_method text not null check (payment_method in ('cash','bank_transfer','cheque')),
  reference_number text check (char_length(reference_number) between 1 and 120),
  note text check (char_length(note) between 1 and 500),
  -- The customer attached a photo; the file itself arrives after the notice.
  has_receipt boolean not null default false,
  receipt_file_id uuid references public.files(id) on delete restrict,
  status text not null default 'pending' check (status in ('pending','confirmed','rejected')),
  reject_reason text check (char_length(reject_reason) between 2 and 500),
  ledger_entry_id uuid references public.ledger_entries(id) on delete restrict,
  decided_by_user_id uuid references auth.users(id) on delete restrict,
  decided_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (customer_user_id, client_request_id),
  check ((status = 'confirmed') = (ledger_entry_id is not null)),
  check (status <> 'rejected' or reject_reason is not null)
);
create index idx_payment_notices_business on public.payment_notices (business_id, status, created_at desc);
create index idx_payment_notices_account on public.payment_notices (business_customer_id, created_at desc);
create index idx_payment_notices_entry on public.payment_notices (ledger_entry_id) where ledger_entry_id is not null;
create index idx_payment_notices_file on public.payment_notices (receipt_file_id) where receipt_file_id is not null;
create index idx_payment_notices_decided_by on public.payment_notices (decided_by_user_id) where decided_by_user_id is not null;

create trigger trg_payment_notices_updated_at before update on public.payment_notices
for each row execute function private.set_updated_at();

alter table public.payment_notices enable row level security;
revoke all on public.payment_notices from public, anon, authenticated;
grant select on public.payment_notices to authenticated;
-- The upload functions read the notice and attach its receipt.
grant select, update on public.payment_notices to service_role;

-- The roles that may record a payment, and the customer while still linked.
create policy payment_notices_read on public.payment_notices for select to authenticated using (
  business_id = any (array(select private.my_business_ids(array['owner','admin','accountant','cashier']::public.business_role[])))
  or (customer_user_id = (select auth.uid())
      and business_customer_id = any (array(select private.my_linked_account_ids())))
);

alter table public.upload_sessions drop constraint if exists upload_sessions_entity_type_check;
alter table public.upload_sessions add constraint upload_sessions_entity_type_check
  check (entity_type in ('ledger_entry','dispute_message','payment_notice'));

create function private.command_submit_payment_notice(
  p_client_request_id uuid, p_business_customer_id uuid, p_amount numeric, p_currency_code text,
  p_payment_method text, p_reference_number text, p_note text, p_has_receipt boolean
) returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := (select auth.uid());
  v_bc public.business_customers%rowtype;
  v_currency text := upper(btrim(coalesce(p_currency_code, '')));
  v_scale int;
  v_id uuid;
  v_target uuid;
begin
  if v_user is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  if p_client_request_id is null then
    raise exception 'Request id is required' using errcode = '22023';
  end if;

  -- The same person sending twice at once waits here, so the repeat and the
  -- limit below both see the first notice.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('payment-notice:' || v_user::text, 0));
  select id into v_id from public.payment_notices
   where customer_user_id = v_user and client_request_id = p_client_request_id;
  if v_id is not null then return v_id; end if;

  if not private.can_customer_access_business_customer(p_business_customer_id) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  select * into v_bc from public.business_customers where id = p_business_customer_id;
  if v_bc.is_archived then
    raise exception 'payment_notice_account_archived' using errcode = '55000';
  end if;
  if not private.business_allows_currency(v_bc.business_id, v_currency) then
    raise exception 'Currency not allowed for this business' using errcode = '22023';
  end if;
  select decimal_scale into v_scale from public.currencies where code = v_currency;
  if p_amount is null or p_amount <= 0 or p_amount >= 1000000000000000
     or p_amount <> round(p_amount, coalesce(v_scale, 4)) then
    raise exception 'Invalid amount' using errcode = '22023';
  end if;
  if p_payment_method is null or p_payment_method not in ('cash','bank_transfer','cheque') then
    raise exception 'Invalid payment method' using errcode = '22023';
  end if;
  if char_length(btrim(coalesce(p_reference_number, ''))) > 120 or char_length(btrim(coalesce(p_note, ''))) > 500 then
    raise exception 'Text is too long' using errcode = '22023';
  end if;
  if (select count(*) from public.payment_notices
       where business_customer_id = p_business_customer_id and status = 'pending') >= 5 then
    raise exception 'too_many_pending_notices' using errcode = '54000';
  end if;

  insert into public.payment_notices(business_id, business_customer_id, customer_user_id, client_request_id,
    amount, currency_code, payment_method, reference_number, note, has_receipt)
  values (v_bc.business_id, v_bc.id, v_user, p_client_request_id, p_amount, v_currency, p_payment_method,
    nullif(btrim(coalesce(p_reference_number, '')), ''), nullif(btrim(coalesce(p_note, '')), ''),
    coalesce(p_has_receipt, false))
  returning id into v_id;

  -- Everyone who can record the payment hears about it.
  for v_target in
    select b.owner_user_id from public.businesses b where b.id = v_bc.business_id
    union
    select m.user_id from public.business_members m
     where m.business_id = v_bc.business_id and m.status = 'active'
       and m.role in ('owner','admin','accountant','cashier')
  loop
    perform private.enqueue_notification(v_target, 'system',
      'بلاغ سداد من ' || v_bc.local_display_name,
      'أبلغ عن سداد ' || private.format_notification_amount(p_amount) || ' ' || v_currency
        || '. راجعه ثم أكّد الاستلام أو ارفضه.',
      'payment_notice', v_id, jsonb_build_object('workspace', 'merchant',
        'business_id', v_bc.business_id, 'business_customer_id', v_bc.id));
  end loop;
  return v_id;
end;
$$;

create function private.command_reject_payment_notice(p_notice_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_notice public.payment_notices%rowtype;
  v_reason text := btrim(coalesce(p_reason, ''));
  v_business text;
begin
  select * into v_notice from public.payment_notices where id = p_notice_id for update;
  if not found or not private.is_business_member(v_notice.business_id,
       array['owner','admin','accountant','cashier']::public.business_role[]) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  if char_length(v_reason) not between 2 and 500 then
    raise exception 'A reason is required' using errcode = '22023';
  end if;
  if v_notice.status = 'rejected' then return; end if;
  if v_notice.status <> 'pending' then
    raise exception 'payment_notice_already_confirmed' using errcode = '55000';
  end if;
  update public.payment_notices
     set status = 'rejected', reject_reason = v_reason, decided_by_user_id = (select auth.uid()), decided_at = now()
   where id = p_notice_id;
  select name into v_business from public.businesses where id = v_notice.business_id;
  perform private.enqueue_notification(v_notice.customer_user_id, 'system',
    'لم يؤكد ' || coalesce(v_business, 'المحل') || ' السداد',
    'بلاغ سداد ' || private.format_notification_amount(v_notice.amount) || ' ' || v_notice.currency_code
      || ' لم يُقبل. السبب: ' || v_reason,
    'payment_notice', p_notice_id, jsonb_build_object('workspace', 'customer',
      'business_id', v_notice.business_id, 'business_customer_id', v_notice.business_customer_id,
      'currency', v_notice.currency_code));
end;
$$;

-- Recording the payment is the confirmation. The customer already hears of it
-- from the entry's own notification. A notice refused by one member while
-- another recorded it offline ends confirmed: the payment is in the books.
create function private.confirm_payment_notice() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update public.payment_notices
     set status = 'confirmed', ledger_entry_id = new.id, reject_reason = null,
         decided_by_user_id = new.created_by_user_id, decided_at = now()
   where id = new.client_request_id and business_customer_id = new.business_customer_id
     and status <> 'confirmed';
  return null;
end;
$$;
create trigger trg_confirm_payment_notice after insert on public.ledger_entries
for each row when (new.entry_type = 'payment') execute function private.confirm_payment_notice();

-- The receipt stays with the payment as its document, whichever came first.
create function private.keep_payment_notice_receipt() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.ledger_entry_files(entry_id, file_id)
  values (new.ledger_entry_id, new.receipt_file_id) on conflict do nothing;
  return null;
end;
$$;
create trigger trg_keep_payment_notice_receipt after update of ledger_entry_id, receipt_file_id on public.payment_notices
for each row when (new.ledger_entry_id is not null and new.receipt_file_id is not null)
execute function private.keep_payment_notice_receipt();

create function public.submit_payment_notice(
  p_client_request_id uuid, p_business_customer_id uuid, p_amount numeric, p_currency_code text,
  p_payment_method text, p_reference_number text default null, p_note text default null,
  p_has_receipt boolean default false
) returns uuid language sql set search_path = '' as $$
  select private.command_submit_payment_notice(p_client_request_id, p_business_customer_id, p_amount,
    p_currency_code, p_payment_method, p_reference_number, p_note, p_has_receipt)
$$;
create function public.reject_payment_notice(p_notice_id uuid, p_reason text)
returns void language sql set search_path = '' as $$
  select private.command_reject_payment_notice(p_notice_id, p_reason)
$$;

revoke all on function private.confirm_payment_notice() from public, anon, authenticated;
revoke all on function private.keep_payment_notice_receipt() from public, anon, authenticated;
revoke all on function private.command_submit_payment_notice(uuid,uuid,numeric,text,text,text,text,boolean) from public, anon;
revoke all on function private.command_reject_payment_notice(uuid,text) from public, anon;
revoke all on function public.submit_payment_notice(uuid,uuid,numeric,text,text,text,text,boolean) from public, anon;
revoke all on function public.reject_payment_notice(uuid,text) from public, anon;
grant execute on function private.command_submit_payment_notice(uuid,uuid,numeric,text,text,text,text,boolean) to authenticated;
grant execute on function private.command_reject_payment_notice(uuid,text) to authenticated;
grant execute on function public.submit_payment_notice(uuid,uuid,numeric,text,text,text,text,boolean) to authenticated;
grant execute on function public.reject_payment_notice(uuid,text) to authenticated;

notify pgrst, 'reload schema';
commit;
