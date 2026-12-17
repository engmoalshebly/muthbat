-- 041_account_deletion_customer_profile.sql
-- Closing an account erases the customer-workspace name and city too
-- (profiles.customer_display_name / customer_city), not only display_name/city.
begin;
select plan(4);

insert into auth.users (
  instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
  raw_app_meta_data,raw_user_meta_data,created_at,updated_at
) values
  ('00000000-0000-0000-0000-000000000000','a9411111-1111-1111-1111-111111111111','authenticated','authenticated','adcp-customer@example.test','not-used',now(),'{"provider":"email","providers":["email"]}','{}',now(),now());

update public.profiles
   set customer_display_name = 'Customer Name', customer_city = 'Sanaa'
 where id = 'a9411111-1111-1111-1111-111111111111';

select is(
  (select customer_display_name from public.profiles where id = 'a9411111-1111-1111-1111-111111111111'),
  'Customer Name', 'ADCP-01: fixture has a customer-workspace name');

set local role service_role;
select is(
  public.service_close_user_account('a9411111-1111-1111-1111-111111111111')->>'status',
  'closed', 'ADCP-02: the account is closed');
reset role;

select is(
  (select customer_display_name from public.profiles where id = 'a9411111-1111-1111-1111-111111111111'),
  null, 'ADCP-03: the customer-workspace name is erased');
select is(
  (select customer_city from public.profiles where id = 'a9411111-1111-1111-1111-111111111111'),
  null, 'ADCP-04: the customer-workspace city is erased');

select * from finish();
rollback;
