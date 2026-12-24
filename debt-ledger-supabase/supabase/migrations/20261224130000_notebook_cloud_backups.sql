-- Cloud copies of the device notebook, for the person who turned them on.
-- Rows hold ciphertext only: the notebook-backup function encrypts before
-- saving, so names and phones in a notebook are not readable in the database.
begin;

create table private.notebook_backups (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  device_id uuid not null,
  device_name text check (char_length(device_name) <= 80),
  -- One copy a day for each device: work lost today is still in yesterday's.
  backup_day date not null,
  fingerprint text not null check (fingerprint ~ '^[0-9a-f]{64}$'),
  notebook_count integer not null check (notebook_count between 1 and 1000),
  entry_count integer not null check (entry_count >= 0),
  ciphertext bytea not null check (octet_length(ciphertext) between 29 and 4194400),
  key_version smallint not null check (key_version > 0),
  saved_at timestamptz not null default now(),
  unique (user_id, device_id, backup_day)
);
alter table private.notebook_backups enable row level security;
revoke all on private.notebook_backups from public, anon, authenticated;

create function public.service_save_notebook_backup(
  p_user_id uuid, p_device_id uuid, p_device_name text, p_fingerprint text,
  p_notebook_count integer, p_entry_count integer, p_ciphertext bytea, p_key_version smallint
) returns timestamptz
language plpgsql security definer set search_path = ''
as $$
declare
  v_saved timestamptz := pg_catalog.clock_timestamp();
begin
  -- The same lock as account closure: a late copy must not outlive the account.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('account-deletion:' || p_user_id::text, 0));
  if exists (select 1 from private.account_deletions where user_id = p_user_id)
     or not exists (select 1 from public.profiles where id = p_user_id) then
    raise exception 'account_closed' using errcode = '42501';
  end if;
  insert into private.notebook_backups as b(
    user_id, device_id, device_name, backup_day, fingerprint,
    notebook_count, entry_count, ciphertext, key_version, saved_at)
  values (p_user_id, p_device_id, nullif(pg_catalog.btrim(p_device_name), ''),
    (v_saved at time zone 'Asia/Aden')::date, p_fingerprint,
    p_notebook_count, p_entry_count, p_ciphertext, p_key_version, v_saved)
  on conflict (user_id, device_id, backup_day) do update
    set device_name = excluded.device_name, fingerprint = excluded.fingerprint,
        notebook_count = excluded.notebook_count, entry_count = excluded.entry_count,
        ciphertext = excluded.ciphertext, key_version = excluded.key_version,
        saved_at = excluded.saved_at;
  -- Seven days kept for each device, for the three devices used last.
  delete from private.notebook_backups b
   using (
     select id,
            row_number() over (partition by device_id order by backup_day desc) as day_rank,
            dense_rank() over (order by device_last desc, device_id) as device_rank
       from (select id, device_id, backup_day,
                    max(saved_at) over (partition by device_id) as device_last
               from private.notebook_backups where user_id = p_user_id) x
   ) r
   where b.id = r.id and (r.day_rank > 7 or r.device_rank > 3);
  return v_saved;
end;
$$;

create function public.service_read_notebook_backup(p_user_id uuid, p_backup_id uuid)
returns table(ciphertext bytea, key_version smallint, fingerprint text)
language sql stable security definer set search_path = ''
as $$
  select b.ciphertext, b.key_version, b.fingerprint
    from private.notebook_backups b
   where b.id = p_backup_id and b.user_id = p_user_id
$$;

create function public.my_notebook_backups()
returns table(id uuid, device_id uuid, device_name text, saved_at timestamptz,
              notebook_count integer, entry_count integer, size_bytes integer)
language sql stable security definer set search_path = ''
as $$
  select b.id, b.device_id, b.device_name, b.saved_at,
         b.notebook_count, b.entry_count, octet_length(b.ciphertext)
    from private.notebook_backups b
   where b.user_id = (select auth.uid())
   order by b.saved_at desc
$$;

create function public.delete_my_notebook_backups()
returns integer
language plpgsql security definer set search_path = ''
as $$
declare v_count integer;
begin
  if (select auth.uid()) is null then
    raise exception 'Authentication required' using errcode = '42501';
  end if;
  delete from private.notebook_backups where user_id = (select auth.uid());
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

revoke all on function public.service_save_notebook_backup(uuid,uuid,text,text,integer,integer,bytea,smallint) from public, anon, authenticated;
revoke all on function public.service_read_notebook_backup(uuid,uuid) from public, anon, authenticated;
revoke all on function public.my_notebook_backups() from public, anon, authenticated;
revoke all on function public.delete_my_notebook_backups() from public, anon, authenticated;
grant execute on function public.service_save_notebook_backup(uuid,uuid,text,text,integer,integer,bytea,smallint) to service_role;
grant execute on function public.service_read_notebook_backup(uuid,uuid) to service_role;
grant execute on function public.my_notebook_backups() to authenticated;
grant execute on function public.delete_my_notebook_backups() to authenticated;

-- Closing an account keeps the auth row, so the cascade alone is not enough.
create function private.clear_closed_account_backups()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  delete from private.notebook_backups where user_id = new.user_id;
  return new;
end;
$$;
revoke all on function private.clear_closed_account_backups() from public, anon, authenticated;
create trigger trg_closed_account_backups after insert on private.account_deletions
for each row execute function private.clear_closed_account_backups();

commit;
