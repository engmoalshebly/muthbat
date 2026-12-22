-- 058_admin_staff_authenticator_label.sql
-- Without a label in the email field, Auth cannot enrol an authenticator.
begin;
select plan(5);

insert into auth.users (instance_id,id,aud,role,phone,email,encrypted_password,phone_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
values
 ('00000000-0000-0000-0000-000000000000','a5811111-1111-1111-1111-111111111111','authenticated','authenticated','967700000581',null,'not-used',now(),'{}','{}',now(),now()),
 ('00000000-0000-0000-0000-000000000000','a5821111-1111-1111-1111-111111111111','authenticated','authenticated','967700000582','own@example.com','not-used',now(),'{}','{}',now(),now()),
 ('00000000-0000-0000-0000-000000000000','a5831111-1111-1111-1111-111111111111','authenticated','authenticated','967700000583',null,'not-used',now(),'{}','{}',now(),now());

select public.service_set_platform_staff('967700000581','Owner One','owner');
select public.service_set_platform_staff('967700000582','Owner Two','owner');

select is((select email::text from auth.users where phone='967700000581'), '967700000581@staff.invalid', 'LBL-01: a phone-only staff account gets a label');
select ok((select email_confirmed_at is null from auth.users where phone='967700000581'), 'LBL-02: the label is not a confirmed address');
select is((select email::text from auth.users where phone='967700000582'), 'own@example.com', 'LBL-03: an existing address is kept');
select ok((select email is null from auth.users where phone='967700000583'), 'LBL-04: other accounts are untouched');
select ok(not has_function_privilege('authenticated','private.label_staff_account()','execute'), 'LBL-05: not callable from outside');

select * from finish();
rollback;
