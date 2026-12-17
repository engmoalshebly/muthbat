-- Recovered on 2026-12-17 from the staging project's migration history
-- (supabase_migrations.schema_migrations). It was applied to staging on
-- 2026-10-24 but never committed to this repository.

create table public.account_service_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete restrict,
  kind text not null check (kind in ('support','data_export','account_deletion')),
  status text not null default 'pending' check (status in ('pending','in_progress','completed','cancelled')),
  message text not null default '' check (char_length(message)<=2000),
  response text check (char_length(response)<=4000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  handled_at timestamptz,
  check (status not in ('completed','cancelled') or handled_at is not null)
);
create unique index uq_account_service_open_request
  on public.account_service_requests(user_id,kind) where status in ('pending','in_progress');
create index idx_account_service_requests_queue on public.account_service_requests(status,created_at);
create index idx_account_service_requests_owner on public.account_service_requests(user_id,created_at desc);
alter table public.account_service_requests enable row level security;
revoke all on public.account_service_requests from public,anon,authenticated;
grant select on public.account_service_requests to authenticated;
grant select,insert,update on public.account_service_requests to service_role;
create policy account_service_requests_read_own on public.account_service_requests
  for select to authenticated using (user_id=(select auth.uid()));
create trigger trg_account_service_requests_updated_at before update on public.account_service_requests
for each row execute function private.set_updated_at();

create function private.command_request_account_service(p_kind text,p_message text default '')
returns uuid language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=(select auth.uid()); v_id uuid;
begin
  if v_user is null then raise exception 'Authentication required' using errcode='42501'; end if;
  if p_kind is null or p_kind not in ('support','data_export','account_deletion') then
    raise exception 'Invalid request kind' using errcode='22023';
  end if;
  if char_length(coalesce(p_message,''))>2000 then
    raise exception 'Message exceeds 2000 characters' using errcode='22023';
  end if;
  -- Serialize retries and clicks across devices without duplicating requests.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_user::text||'/account-service',0));
  select id into v_id from public.account_service_requests
  where user_id=v_user and kind=p_kind and status in ('pending','in_progress');
  if v_id is not null then return v_id; end if;
  if (select count(*) from public.account_service_requests where user_id=v_user and created_at>now()-interval '1 day')>=10 then
    raise exception 'Daily request limit reached' using errcode='54000';
  end if;
  insert into public.account_service_requests(user_id,kind,message)
  values(v_user,p_kind,btrim(coalesce(p_message,''))) returning id into v_id;
  return v_id;
end;
$$;
create function public.request_account_service(p_kind text,p_message text default '')
returns uuid language sql security invoker set search_path=''
as $$ select private.command_request_account_service(p_kind,p_message) $$;
revoke all on function private.command_request_account_service(text,text) from public,anon,authenticated;
revoke all on function public.request_account_service(text,text) from public,anon,authenticated;
grant execute on function private.command_request_account_service(text,text) to authenticated;
grant execute on function public.request_account_service(text,text) to authenticated;

-- Authenticated ownership checks exist in the function; anon needs no access.
revoke execute on function public.update_business_currencies(uuid,text[]) from public,anon;
notify pgrst,'reload schema';
