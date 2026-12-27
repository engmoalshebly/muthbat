-- A store rates its linked customers and a customer rates the stores they are
-- linked to. Neither side ever sees a single rating about itself: a store gets
-- an average once three customers rated it, and a customer's average is shown
-- to nobody yet. Every rule is applied here, not in the app.
begin;

create table private.ratings (
  id uuid primary key default gen_random_uuid(),
  business_customer_id uuid not null references public.business_customers(id) on delete cascade,
  direction text not null check (direction in ('store_to_customer', 'customer_to_store')),
  -- Kept here because closing an account cuts customers.user_id first.
  customer_user_id uuid not null references auth.users(id) on delete cascade,
  written_by uuid references auth.users(id) on delete set null,
  -- Stars from 1 to 5. A deleted rating keeps its row without any stars, so
  -- writing it again gets around neither the waiting time nor an exclusion.
  conduct smallint check (conduct between 1 and 5),
  payment smallint check (payment between 1 and 5),
  accuracy smallint check (accuracy between 1 and 5),
  dispute_response smallint check (dispute_response between 1 and 5),
  deleted_at timestamptz,
  edited_at timestamptz,
  excluded_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (business_customer_id, direction),
  check (case
    when deleted_at is not null then num_nonnulls(conduct, payment, accuracy, dispute_response) = 0
    when direction = 'store_to_customer' then num_nonnulls(conduct, payment) = 2 and num_nonnulls(accuracy, dispute_response) = 0
    else num_nonnulls(conduct, accuracy) = 2 and payment is null end)
);
create index idx_ratings_customer_user on private.ratings(customer_user_id);
create index idx_ratings_written_by on private.ratings(written_by);
alter table private.ratings enable row level security;
revoke all on private.ratings from public, anon, authenticated;

-- The first documents that tell people about ratings. A store may not rate a
-- customer who has not accepted them, or later ones.
create function private.ratings_documents_version()
returns text language sql immutable set search_path = '' as $$ select '2027-01' $$;

-- Whether this person owns the store or works in it.
create function private.works_in_store(p_user_id uuid, p_business_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.businesses b where b.id = p_business_id and b.owner_user_id = p_user_id)
      or exists (select 1 from public.business_members m
                  where m.business_id = p_business_id and m.user_id = p_user_id and m.status = 'active')
$$;

create function private.has_opened_dispute(p_business_customer_id uuid, p_user_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.disputes d join public.ledger_entries e on e.id = d.entry_id
                  where e.business_customer_id = p_business_customer_id and d.opened_by_user_id = p_user_id)
$$;

-- Refuses everyone but the person who may write this side's rating.
create function private.rating_link(p_business_customer_id uuid, p_workspace text)
returns public.business_customers language plpgsql stable security definer set search_path = '' as $$
declare
  v_link public.business_customers;
begin
  select * into v_link from public.business_customers where id = p_business_customer_id;
  if v_link.id is null or not coalesce(case p_workspace
       when 'customer' then private.is_customer_owner(v_link.customer_id)
       when 'merchant' then private.is_business_member(v_link.business_id, array['owner','admin']::public.business_role[])
     end, false) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  return v_link;
end;
$$;

-- Why a rating can't be written now, or null when it can.
create function private.rating_refusal(p_link public.business_customers, p_workspace text)
returns text language plpgsql stable security definer set search_path = '' as $$
declare
  v_user uuid := (select c.user_id from public.customers c where c.id = p_link.customer_id);
  v_count bigint;
  v_first timestamptz;
begin
  if p_link.link_status <> 'linked' or p_link.is_archived or v_user is null
     or not exists (select 1 from public.businesses b where b.id = p_link.business_id and b.status = 'active') then
    return 'rating_not_linked';
  end if;
  if private.works_in_store(v_user, p_link.business_id) then return 'rating_own_store'; end if;
  -- When the server received them: the date on an entry is the store's to choose.
  select count(*), min(e.created_at) into v_count, v_first
    from public.ledger_entries e
    left join public.ledger_entry_state s on s.entry_id = e.id
   where e.business_customer_id = p_link.id and e.entry_type <> 'reversal' and not coalesce(s.is_reversed, false);
  if v_count < 3 or v_first > pg_catalog.now() - interval '14 days' then return 'rating_too_early'; end if;
  if p_workspace = 'merchant' and (
       select count(distinct u.type) from public.user_consents u
        where u.user_id = v_user and u.granted and u.type in ('terms', 'privacy')
          and u.document_version ~ '^\d{4}-\d{2}'
          and u.document_version collate "C" >= private.ratings_documents_version() collate "C") < 2 then
    return 'rating_not_informed';
  end if;
  return null;
end;
$$;

-- What the rating card shows its writer.
create function public.my_rating(p_business_customer_id uuid, p_workspace text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_link public.business_customers := private.rating_link(p_business_customer_id, p_workspace);
  v_rating private.ratings;
begin
  select * into v_rating from private.ratings
   where business_customer_id = v_link.id
     and direction = case p_workspace when 'merchant' then 'store_to_customer' else 'customer_to_store' end;
  return pg_catalog.jsonb_build_object(
    'refusal', private.rating_refusal(v_link, p_workspace),
    'asks_disputes', p_workspace = 'customer' and private.has_opened_dispute(v_link.id, (select auth.uid())),
    'editable_from', case when v_rating.edited_at > pg_catalog.now() - interval '24 hours'
                          then v_rating.edited_at + interval '24 hours' end,
    'rating', case when v_rating.id is not null and v_rating.deleted_at is null then pg_catalog.jsonb_build_object(
      'conduct', v_rating.conduct, 'payment', v_rating.payment, 'accuracy', v_rating.accuracy,
      'dispute_response', v_rating.dispute_response, 'updated_at', v_rating.updated_at) end);
end;
$$;

create function public.save_rating(
  p_business_customer_id uuid, p_workspace text, p_conduct integer,
  p_payment integer default null, p_accuracy integer default null, p_dispute_response integer default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_link public.business_customers := private.rating_link(p_business_customer_id, p_workspace);
  v_direction text := case p_workspace when 'merchant' then 'store_to_customer' else 'customer_to_store' end;
  v_refusal text;
  v_old private.ratings;
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('rating:' || v_link.id::text || v_direction, 0));
  v_refusal := private.rating_refusal(v_link, p_workspace);
  if v_refusal is not null then raise exception '%', v_refusal using errcode = '55000'; end if;
  if p_conduct is null
     or (p_workspace = 'merchant') <> (p_payment is not null)
     or (p_workspace = 'customer') <> (p_accuracy is not null)
     or (p_workspace = 'customer' and private.has_opened_dispute(v_link.id, (select auth.uid()))) <> (p_dispute_response is not null)
     or least(p_conduct, p_payment, p_accuracy, p_dispute_response) < 1
     or greatest(p_conduct, p_payment, p_accuracy, p_dispute_response) > 5 then
    raise exception 'rating_incomplete' using errcode = '22023';
  end if;
  select * into v_old from private.ratings where business_customer_id = v_link.id and direction = v_direction for update;
  if v_old.id is null then
    insert into private.ratings(business_customer_id, direction, customer_user_id, written_by, conduct, payment, accuracy, dispute_response)
    select v_link.id, v_direction, c.user_id, (select auth.uid()), p_conduct, p_payment, p_accuracy, p_dispute_response
      from public.customers c where c.id = v_link.customer_id;
  -- The same stars again is a repeated send, not an edit.
  elsif (v_old.conduct, v_old.payment, v_old.accuracy, v_old.dispute_response)
        is distinct from (p_conduct::smallint, p_payment::smallint, p_accuracy::smallint, p_dispute_response::smallint) then
    if v_old.edited_at > pg_catalog.now() - interval '24 hours' then
      raise exception 'rating_edited_today' using errcode = '55000';
    end if;
    update private.ratings
       set conduct = p_conduct, payment = p_payment, accuracy = p_accuracy, dispute_response = p_dispute_response,
           written_by = (select auth.uid()), deleted_at = null, edited_at = pg_catalog.now(), updated_at = pg_catalog.now()
     where id = v_old.id;
  end if;
  return public.my_rating(p_business_customer_id, p_workspace);
end;
$$;

-- Always allowed to its writer, also after the link ended.
create function public.delete_rating(p_business_customer_id uuid, p_workspace text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_link public.business_customers := private.rating_link(p_business_customer_id, p_workspace);
begin
  update private.ratings
     set conduct = null, payment = null, accuracy = null, dispute_response = null,
         deleted_at = pg_catalog.now(), updated_at = pg_catalog.now()
   where business_customer_id = v_link.id and deleted_at is null
     and direction = case p_workspace when 'merchant' then 'store_to_customer' else 'customer_to_store' end;
  return public.my_rating(p_business_customer_id, p_workspace);
end;
$$;

-- ---------- A store's average ----------
-- One vote for each customer. Null until three count: a number of one or two
-- would say who wrote it.
create function private.store_rating(p_business_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select case when count(*) >= 3 then pg_catalog.jsonb_build_object(
           'average', round(avg((r.conduct + r.accuracy + coalesce(r.dispute_response, 0))::numeric
                                / num_nonnulls(r.conduct, r.accuracy, r.dispute_response)), 1),
           'count', count(*)) end
    from private.ratings r
    join public.business_customers bc on bc.id = r.business_customer_id
   where bc.business_id = p_business_id and r.direction = 'customer_to_store'
     and r.deleted_at is null and r.excluded_at is null
     and not private.works_in_store(r.customer_user_id, p_business_id)
     -- A relation that ended still counts for a year after its last entry or
     -- change. Archiving is a change: if it dropped the vote at once, the store
     -- could archive a dormant customer and read their rating in the difference.
     and ((bc.link_status = 'linked' and not bc.is_archived)
          or bc.updated_at > pg_catalog.now() - interval '12 months'
          or exists (select 1 from public.ledger_entries e
                      where e.business_customer_id = bc.id and e.created_at > pg_catalog.now() - interval '12 months'))
$$;

-- For the store's own members. Null while there are too few.
create function public.my_store_rating(p_business_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_business_member(p_business_id) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  return pg_catalog.jsonb_build_object(
    'rating', private.store_rating(p_business_id),
    'can_report', private.is_business_member(p_business_id, array['owner','admin']::public.business_role[]),
    'reported', exists (select 1 from private.platform_cases c
                         where c.kind = 'rating' and c.business_id = p_business_id and c.handled_at is null));
end;
$$;

create or replace function public.customer_store_profile(p_business_customer_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_result jsonb;
begin
  select pg_catalog.jsonb_build_object(
      'name', b.name, 'business_type', b.business_type, 'city', b.city,
      'address', b.address, 'contact_phone', b.contact_phone_display,
      'logo_path', b.logo_path, 'since', bc.created_at,
      'disputes_waiting_store', d.waiting_store, 'disputes_waiting_me', d.waiting_me,
      'rating', private.store_rating(b.id))
    into v_result
    from public.business_customers bc
    join public.businesses b on b.id = bc.business_id
    cross join lateral (
      select count(*) filter (where ds.status in ('awaiting_merchant', 'open', 'escalated')) as waiting_store,
             count(*) filter (where ds.status = 'awaiting_customer') as waiting_me
        from public.disputes x
        join public.dispute_state ds on ds.dispute_id = x.id
        join public.ledger_entries e on e.id = x.entry_id
       where e.business_customer_id = bc.id) d
   where bc.id = p_business_customer_id
     and bc.customer_id = private.current_customer_id()
     and bc.link_status = 'linked' and not bc.is_archived and b.status = 'active';
  if v_result is null then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  return v_result;
end;
$$;

-- One column at the end; the snapshot reads whole rows and carries it along.
drop function public.customer_pending_link_requests();
create function public.customer_pending_link_requests()
returns table(id uuid,status text,created_at timestamptz,business_name text,business_city text,
              business_type text,business_logo_path text,business_rating jsonb)
language sql stable security definer set search_path='' as $$
  select r.id,r.status::text,r.created_at,b.name,b.city,b.business_type,b.logo_path,private.store_rating(b.id)
  from public.customer_link_requests r
  join public.customers c on c.id=r.target_customer_id
  join public.business_customers bc on bc.id=r.business_customer_id
  join public.businesses b on b.id=bc.business_id
  where c.user_id=auth.uid() and c.status='active' and r.status='pending'
    and r.expires_at>now() and not bc.is_archived and b.status='active'
  order by r.created_at desc
$$;

-- ---------- When someone leaves ----------
create function private.clear_closed_account_ratings()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  -- What the customer wrote and what was written about them, then everything
  -- of the stores that closed with the account.
  delete from private.ratings where customer_user_id = new.user_id;
  delete from private.ratings r using public.business_customers bc, public.businesses b
   where bc.id = r.business_customer_id and b.id = bc.business_id
     and b.owner_user_id = new.user_id and b.status = 'closed';
  -- A manager's rating belongs to the store and stays, without their name.
  update private.ratings set written_by = null where written_by = new.user_id;
  return new;
end;
$$;
create trigger trg_closed_account_ratings after insert on private.account_deletions
for each row execute function private.clear_closed_account_ratings();

-- ---------- Objecting to an average ----------
-- About the whole average: the store does not know who rated it.
alter table private.platform_cases drop constraint platform_cases_kind_check;
alter table private.platform_cases add constraint platform_cases_kind_check check (kind in ('escalation', 'report', 'rating'));
create unique index uq_platform_cases_open_rating on private.platform_cases(business_id)
  where kind = 'rating' and handled_at is null;

create function public.report_store_rating(p_business_id uuid, p_message text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := (select auth.uid());
  v_message text := pg_catalog.btrim(coalesce(p_message, ''));
  v_id uuid;
begin
  if not private.is_business_member(p_business_id, array['owner','admin']::public.business_role[]) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  if char_length(v_message) not between 5 and 2000 then raise exception 'message_required' using errcode = '22023'; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('rating-report:' || p_business_id::text, 0));
  if exists (select 1 from private.platform_cases where kind = 'rating' and business_id = p_business_id and handled_at is null) then
    raise exception 'already_reported' using errcode = '55000';
  end if;
  if private.store_rating(p_business_id) is null then raise exception 'rating_not_shown' using errcode = '55000'; end if;
  if (select count(*) from private.platform_cases
       where kind = 'rating' and business_id = p_business_id and created_at > pg_catalog.now() - interval '1 day') >= 5 then
    raise exception 'daily_limit' using errcode = '54000';
  end if;
  insert into private.platform_cases(kind, opened_by, opener_workspace, business_id, message)
  values ('rating', v_user, 'merchant', p_business_id, v_message) returning id into v_id;
  perform private.notify_platform_staff(array['owner','support'], 'اعتراض على متوسط تقييم', 'افتح «البلاغات والتصعيد» في المنصة لمراجعته.');
  return v_id;
end;
$$;

create or replace function public.my_reports()
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'reason', coalesce(c.reason, c.kind), 'message', c.message,
           'about', case when c.kind = 'rating' then 'متوسط تقييم ' || b.name
                         when c.reported_user_id is null then b.name else 'عميل في ' || b.name end,
           'created_at', c.created_at, 'outcome', c.outcome, 'handled_at', c.handled_at) order by c.created_at desc), '[]'::jsonb)
    from (select * from private.platform_cases x where x.kind in ('report', 'rating') and x.opened_by = (select auth.uid())
           order by x.created_at desc limit 50) c
    join public.businesses b on b.id = c.business_id
$$;

-- ---------- Platform staff ----------
-- Single ratings are open to staff only through an open case about them, and
-- never to someone on either side of it.
create function private.require_rating_case(p_case_id uuid)
returns private.platform_cases language plpgsql stable security definer set search_path = '' as $$
declare
  v_case private.platform_cases;
begin
  perform private.require_staff(array['owner','support']);
  select * into v_case from private.platform_cases where id = p_case_id and kind = 'rating';
  if v_case.id is null then raise exception 'case_not_found' using errcode = 'P0002'; end if;
  if v_case.handled_at is not null then raise exception 'already_reviewed' using errcode = '55000'; end if;
  if (select auth.uid()) = v_case.opened_by or private.works_in_store((select auth.uid()), v_case.business_id)
     or exists (select 1 from private.ratings r join public.business_customers bc on bc.id = r.business_customer_id
                 where bc.business_id = v_case.business_id and r.customer_user_id = (select auth.uid())) then
    raise exception 'own_case' using errcode = '42501';
  end if;
  return v_case;
end;
$$;

create function public.admin_case_ratings(p_case_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_case private.platform_cases := private.require_rating_case(p_case_id);
begin
  perform private.log_admin_action('case.ratings_read', 'case', p_case_id::text);
  return pg_catalog.jsonb_build_object(
    'current', private.store_rating(v_case.business_id),
    'ratings', coalesce((
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
          'id', r.id, 'customer_id', r.customer_user_id, 'customer', private.person_name(r.customer_user_id),
          'conduct', r.conduct, 'accuracy', r.accuracy, 'dispute_response', r.dispute_response,
          'created_at', r.created_at, 'updated_at', r.updated_at, 'excluded_at', r.excluded_at,
          'entries', (select count(*) from public.ledger_entries e where e.business_customer_id = bc.id),
          'since', bc.created_at) order by r.updated_at desc)
        from private.ratings r join public.business_customers bc on bc.id = r.business_customer_id
       where bc.business_id = v_case.business_id and r.direction = 'customer_to_store' and r.deleted_at is null), '[]'::jsonb));
end;
$$;

-- Leaves the stars as they were written. The reason stays in the action log.
create function public.admin_exclude_rating(p_case_id uuid, p_rating_id uuid, p_excluded boolean, p_reason text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_case private.platform_cases := private.require_rating_case(p_case_id);
begin
  if p_excluded is null or char_length(pg_catalog.btrim(coalesce(p_reason, ''))) not between 3 and 500 then
    raise exception 'reason_required' using errcode = '22023';
  end if;
  update private.ratings r
     set excluded_at = case when p_excluded then pg_catalog.now() end
    from public.business_customers bc
   where r.id = p_rating_id and bc.id = r.business_customer_id and bc.business_id = v_case.business_id
     and r.direction = 'customer_to_store' and r.deleted_at is null and (r.excluded_at is not null) <> p_excluded;
  if not found then raise exception 'rating_not_found' using errcode = 'P0002'; end if;
  perform private.log_admin_action(case when p_excluded then 'rating.exclude' else 'rating.restore' end,
    'case', p_case_id::text, p_reason, null, pg_catalog.jsonb_build_object('rating', p_rating_id));
end;
$$;

revoke all on function private.ratings_documents_version() from public, anon, authenticated;
revoke all on function private.works_in_store(uuid, uuid) from public, anon, authenticated;
revoke all on function private.has_opened_dispute(uuid, uuid) from public, anon, authenticated;
revoke all on function private.rating_link(uuid, text) from public, anon, authenticated;
revoke all on function private.rating_refusal(public.business_customers, text) from public, anon, authenticated;
revoke all on function private.store_rating(uuid) from public, anon, authenticated;
revoke all on function private.clear_closed_account_ratings() from public, anon, authenticated;
revoke all on function private.require_rating_case(uuid) from public, anon, authenticated;
revoke all on function public.my_rating(uuid, text) from public, anon, authenticated;
revoke all on function public.save_rating(uuid, text, integer, integer, integer, integer) from public, anon, authenticated;
revoke all on function public.delete_rating(uuid, text) from public, anon, authenticated;
revoke all on function public.my_store_rating(uuid) from public, anon, authenticated;
revoke all on function public.report_store_rating(uuid, text) from public, anon, authenticated;
revoke all on function public.customer_pending_link_requests() from public, anon, authenticated;
revoke all on function public.admin_case_ratings(uuid) from public, anon, authenticated;
revoke all on function public.admin_exclude_rating(uuid, uuid, boolean, text) from public, anon, authenticated;
grant execute on function public.my_rating(uuid, text) to authenticated;
grant execute on function public.save_rating(uuid, text, integer, integer, integer, integer) to authenticated;
grant execute on function public.delete_rating(uuid, text) to authenticated;
grant execute on function public.my_store_rating(uuid) to authenticated;
grant execute on function public.report_store_rating(uuid, text) to authenticated;
grant execute on function public.customer_pending_link_requests() to authenticated;
grant execute on function public.admin_case_ratings(uuid) to authenticated;
grant execute on function public.admin_exclude_rating(uuid, uuid, boolean, text) to authenticated;

-- The person's copy of their data includes the ratings they wrote and their
-- stores' averages, never a single rating about them.
CREATE OR REPLACE FUNCTION public.export_my_data()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user uuid := (select auth.uid());
  v_customer uuid;
  v_result jsonb;
begin
  if v_user is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  select c.id into v_customer from public.customers c where c.user_id = v_user;

  select pg_catalog.jsonb_build_object(
    'format', 'muthbat-personal-data-v1',
    'exported_at', pg_catalog.now(),
    'profile', (
      select pg_catalog.jsonb_build_object(
        'display_name', p.display_name, 'city', p.city,
        'customer_display_name', p.customer_display_name,
        'customer_city', p.customer_city, 'preferred_language', p.preferred_language,
        'created_at', p.created_at)
      from public.profiles p where p.id = v_user),
    'owned_businesses', coalesce((
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
        'name', b.name, 'business_type', b.business_type, 'city', b.city,
        'currency_code', b.currency_code, 'status', b.status, 'created_at', b.created_at)
        order by b.created_at)
      from public.businesses b where b.owner_user_id = v_user), '[]'::jsonb),
    'linked_shops', coalesce((
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
        'shop', b.name, 'currency_code', bal.currency_code,
        'current_balance', bal.current_balance, 'entry_count', bal.entry_count,
        'last_entry_at', bal.last_entry_at)
        order by b.name, bal.currency_code)
      from public.business_customers bc
      join public.businesses b on b.id = bc.business_id
      join public.business_customer_balances bal on bal.business_customer_id = bc.id
      where bc.customer_id = v_customer and bc.link_status = 'linked'), '[]'::jsonb),
    'entries', coalesce((
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
        'shop', b.name, 'entry_type', t.entry_type, 'direction', t.direction,
        'amount', t.amount, 'currency_code', t.currency_code,
        'description', t.description, 'occurred_at', t.occurred_at,
        'due_date', t.due_date, 'confirmation_status', t.confirmation_status,
        'dispute_status', t.dispute_status, 'is_reversed', t.is_reversed)
        order by t.occurred_at, t.id)
      from (
        select t.* from public.ledger_timeline t
        join public.business_customers bc on bc.id = t.business_customer_id
        where bc.customer_id = v_customer and bc.link_status = 'linked'
        order by t.occurred_at desc, t.id desc
        limit 20000
      ) t
      join public.businesses b on b.id = t.business_id), '[]'::jsonb),
    'disputes', coalesce((
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
        'shop', b.name, 'reason', d.reason, 'description', d.description,
        'status', ds.status, 'resolution_note', ds.resolution_note,
        'created_at', d.created_at, 'resolved_at', ds.resolved_at,
        'messages', coalesce((
          select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'from', case when m.sender_user_id = v_user then 'me' else 'shop' end,
            'message', m.message, 'created_at', m.created_at) order by m.created_at)
          from public.dispute_messages m where m.dispute_id = d.id), '[]'::jsonb))
        order by d.created_at)
      from public.disputes d
      join public.businesses b on b.id = d.business_id
      left join public.dispute_state ds on ds.dispute_id = d.id
      where d.opened_by_user_id = v_user), '[]'::jsonb),
    'shop_requests', coalesce((
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
        'shop', b.name, 'subject', r.subject, 'status', r.status,
        'created_at', r.created_at,
        'messages', coalesce((
          select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'from', case when m.sender_user_id = v_user then 'me' else 'shop' end,
            'body', m.body, 'created_at', m.created_at) order by m.created_at)
          from public.shop_request_messages m where m.request_id = r.id), '[]'::jsonb))
        order by r.created_at)
      from public.shop_requests r
      join public.businesses b on b.id = r.business_id
      where r.customer_user_id = v_user), '[]'::jsonb),
    'support_requests', coalesce((
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
        'kind', s.kind, 'status', s.status, 'message', s.message,
        'response', s.response, 'created_at', s.created_at) order by s.created_at)
      from public.account_service_requests s where s.user_id = v_user), '[]'::jsonb),
    'reports', public.my_reports(),
    'profile_sharing', (
      select pg_catalog.jsonb_build_object(
        'shared', ps.shared, 'granted_at', ps.granted_at, 'withdrawn_at', ps.withdrawn_at)
      from private.customer_profile_sharing ps where ps.user_id = v_user),
    'ratings_written', coalesce((
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
        'about', case r.direction when 'customer_to_store' then b.name else bc.local_display_name end,
        'shop', b.name, 'as', case r.direction when 'customer_to_store' then 'customer' else 'shop' end,
        'conduct', r.conduct, 'payment', r.payment, 'accuracy', r.accuracy, 'dispute_response', r.dispute_response,
        'created_at', r.created_at, 'updated_at', r.updated_at) order by r.created_at)
      from private.ratings r
      join public.business_customers bc on bc.id = r.business_customer_id
      join public.businesses b on b.id = bc.business_id
      where r.written_by = v_user and r.deleted_at is null
        -- Someone who left a store no longer reads its customers' names.
        and (r.direction = 'customer_to_store' or private.is_business_member(b.id))), '[]'::jsonb),
    'shop_ratings', coalesce((
      select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object('shop', b.name, 'rating', private.store_rating(b.id)) order by b.created_at)
      from public.businesses b where b.owner_user_id = v_user and b.status <> 'closed'), '[]'::jsonb),
    'notification_preferences', (
      select pg_catalog.to_jsonb(np) - 'user_id'
      from public.notification_preferences np where np.user_id = v_user)
  ) into v_result;
  return v_result;
end;
$function$;

commit;
