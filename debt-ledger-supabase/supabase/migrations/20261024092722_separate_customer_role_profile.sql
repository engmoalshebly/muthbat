-- Recovered on 2026-12-17 from the staging project's migration history
-- (supabase_migrations.schema_migrations). It was applied to staging on
-- 2026-10-24 but never committed to this repository.
-- The staging copy stored this literal mis-encoded ('Ø§Ù„Ø²Ø¨ÙˆÙ†');
-- it is restored here to the intended Arabic text.

alter table public.profiles
  add column customer_display_name text,
  add column customer_city text,
  add constraint profiles_customer_name_length check (customer_display_name is null or char_length(btrim(customer_display_name)) between 2 and 120),
  add constraint profiles_customer_city_length check (customer_city is null or char_length(customer_city)<=120);
-- Preserve the previous name as an initial copy; subsequent edits are independent.
update public.profiles set customer_display_name=case when char_length(btrim(display_name)) between 2 and 120 then btrim(display_name) else 'الزبون' end,customer_city=city;
grant update(customer_display_name,customer_city) on public.profiles to authenticated;
comment on column public.profiles.customer_display_name is 'Customer workspace name; independent of merchant display_name. Same authenticated phone identity.';
