-- The oldest app build the server still wants, and the newest one on offer.
-- The app is handed out as APK files, so old builds stay installed until
-- something tells them to update: the app reads this policy and decides.
-- Ships switched off: with min_build = 0 no build is ever asked to update.
begin;

create table private.app_version_policy (
  platform text primary key check (platform in ('android', 'ios')),
  -- Builds below this must update before they synchronise again. 0 = none.
  min_build integer not null default 0 check (min_build >= 0),
  -- Builds below this are told, once, that a newer one exists. 0 = none.
  latest_build integer not null default 0 check (latest_build >= 0),
  -- Where the newer build is downloaded.
  update_url text check (update_url ~ '^https://[^[:space:]]+$' and char_length(update_url) <= 500),
  -- Shown to the user in place of the app's own text.
  message text check (char_length(message) <= 300),
  updated_at timestamptz not null default now(),
  constraint app_version_policy_latest_not_below_min check (latest_build >= min_build)
);
alter table private.app_version_policy enable row level security;
revoke all on private.app_version_policy from public, anon, authenticated;
insert into private.app_version_policy(platform) values ('android');

-- What a signed-in app reads. A platform without a row requires nothing.
create function public.app_version_policy(p_platform text default 'android')
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select jsonb_build_object(
              'minBuild', p.min_build,
              'latestBuild', p.latest_build,
              'updateUrl', p.update_url,
              'message', p.message)
       from private.app_version_policy p
      where p.platform = lower(btrim(coalesce(p_platform, 'android')))),
    jsonb_build_object('minBuild', 0, 'latestBuild', 0, 'updateUrl', null, 'message', null))
$$;

-- Sets the policy of one platform. Run by the operator only.
create function public.service_set_app_version_policy(
  p_platform text,
  p_min_build integer,
  p_latest_build integer,
  p_update_url text,
  p_message text
)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_platform text := lower(btrim(coalesce(p_platform, '')));
  v_url text := nullif(btrim(p_update_url), '');
  v_message text := nullif(btrim(p_message), '');
begin
  if v_platform not in ('android', 'ios') then
    raise exception 'Unknown platform' using errcode = '22023';
  end if;
  if p_min_build is null or p_latest_build is null or p_min_build < 0 or p_latest_build < 0 then
    raise exception 'Builds must be zero or more' using errcode = '22023';
  end if;
  if p_latest_build < p_min_build then
    raise exception 'latest_build cannot be below min_build' using errcode = '22023';
  end if;
  if v_url is not null and (v_url !~ '^https://[^[:space:]]+$' or char_length(v_url) > 500) then
    raise exception 'update_url must be an https link' using errcode = '22023';
  end if;
  if char_length(v_message) > 300 then
    raise exception 'message exceeds 300 characters' using errcode = '22023';
  end if;

  insert into private.app_version_policy(platform, min_build, latest_build, update_url, message, updated_at)
  values (v_platform, p_min_build, p_latest_build, v_url, v_message, now())
  on conflict (platform) do update
    set min_build = excluded.min_build,
        latest_build = excluded.latest_build,
        update_url = excluded.update_url,
        message = excluded.message,
        updated_at = excluded.updated_at;
  return public.app_version_policy(v_platform);
end;
$$;

revoke all on function public.app_version_policy(text) from public, anon;
grant execute on function public.app_version_policy(text) to authenticated;
revoke all on function public.service_set_app_version_policy(text, integer, integer, text, text) from public, anon, authenticated;
grant execute on function public.service_set_app_version_policy(text, integer, integer, text, text) to service_role;

commit;
