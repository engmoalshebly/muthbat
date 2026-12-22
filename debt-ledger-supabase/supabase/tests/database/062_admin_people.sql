-- 062_admin_people.sql
-- The list of everyone: for the owner only, complete, in order, and without
-- whole phone numbers or the staff.
begin;
select plan(20);
update private.platform_staff set is_active = false;

insert into auth.users (instance_id,id,aud,role,phone,encrypted_password,phone_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
select '00000000-0000-0000-0000-000000000000', ('a62' || n || '1111-1111-1111-1111-111111111111')::uuid,
       'authenticated','authenticated','96770000062' || n,'not-used',now(),'{}','{}',now(),now()
  from generate_series(1, 7) n;
insert into auth.sessions(id, user_id, created_at, updated_at, aal)
select ('b62' || n || '1111-1111-1111-1111-111111111111')::uuid, ('a62' || n || '1111-1111-1111-1111-111111111111')::uuid, now(), now(), 'aal2'
  from generate_series(1, 7) n;
create function pg_temp.act_as(n int, p_aal text default 'aal2') returns void language sql as $$
  select set_config('request.jwt.claim.sub', 'a62' || n || '1111-1111-1111-1111-111111111111', true),
         set_config('request.jwt.claims', json_build_object(
           'sub', 'a62' || n || '1111-1111-1111-1111-111111111111', 'role', 'authenticated', 'aal', p_aal,
           'amr', json_build_array(json_build_object('method','totp','timestamp', floor(extract(epoch from now()))::bigint)),
           'session_id', 'b62' || n || '1111-1111-1111-1111-111111111111')::text, true);
$$;
-- 1 owner, 2 finance, 3 support, 4 auditor; 5 owns a store, 6 works in it, 7 is a customer.
select public.service_set_platform_staff('967700000621','Owner','owner');
select public.service_set_platform_staff('967700000622','Finance','finance');
select public.service_set_platform_staff('967700000623','Support','support');
select public.service_set_platform_staff('967700000624','Auditor','auditor');


select pg_temp.act_as(5);
do $$
declare b uuid;
begin
  insert into public.businesses(owner_user_id,name,business_type,currency_code)
    values('a6251111-1111-1111-1111-111111111111','People62','grocery','YER') returning id into b;
  insert into public.business_members(business_id,user_id,role) values
    (b,'a6251111-1111-1111-1111-111111111111','owner'), (b,'a6261111-1111-1111-1111-111111111111','accountant');
end $$;
-- Thirty more, one a minute, so there is a second page.
insert into auth.users (instance_id,id,aud,role,phone,encrypted_password,phone_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
select '00000000-0000-0000-0000-000000000000', gen_random_uuid(), 'authenticated','authenticated','9677000063' || lpad(n::text, 2, '0'),'not-used',now(),'{}','{}',
       now() - make_interval(mins => n),now() from generate_series(1, 30) n;

select ok(not has_function_privilege('anon','public.admin_people(text,integer)','execute'), 'PPL-1: not without signing in');
select throws_ok($$select public.admin_people()$$, '42501', 'Not authorized', 'PPL-2: not for a store owner');
select pg_temp.act_as(2);
select throws_ok($$select public.admin_people()$$, '42501', 'role_denied', 'PPL-3: not for finance');
select pg_temp.act_as(3);
select throws_ok($$select public.admin_people()$$, '42501', 'role_denied', 'PPL-4: not for support');
select pg_temp.act_as(4);
select throws_ok($$select public.admin_people()$$, '42501', 'role_denied', 'PPL-5: not for the auditor');
select pg_temp.act_as(1, 'aal1');
select throws_ok($$select public.admin_people()$$, '42501', 'mfa_required', 'PPL-6: not before the second step');
select pg_temp.act_as(1);
select throws_ok($$select public.admin_people('phone',1)$$, '22023', 'invalid_number', 'PPL-7: only the offered orders');
select throws_ok($$select public.admin_people('newest',0)$$, '22023', 'invalid_number', 'PPL-8: pages start at one');

create temp table _p on commit drop as
  select s.sort, g.page, r.n, r.x from unnest(array['newest','oldest','name','seen']) s(sort)
    cross join generate_series(1, 1 + ((public.admin_people()->>'total')::int - 1) / 25) g(page)
    cross join lateral jsonb_array_elements(public.admin_people(s.sort, g.page)->'rows') with ordinality r(x, n);
select is((public.admin_people()->>'total')::int, (public.admin_summary()->>'users')::int, 'PPL-9: as many as the home says');
select is(jsonb_array_length(public.admin_people()->'rows'), 25, 'PPL-10: twenty-five to a page');
select ok((select bool_and(c = (public.admin_people()->>'total')::int and d = c) from
           (select count(*) c, count(distinct x->>'id') d from _p group by sort) q), 'PPL-11: the pages hold everyone once, in every order');
select ok((select bool_and(ok) from (select (x->>'created_at')::timestamptz <= lag((x->>'created_at')::timestamptz) over (order by page, n) ok from _p where sort = 'newest') q), 'PPL-12: newest first');
select ok((select bool_and(ok) from (select (x->>'created_at')::timestamptz >= lag((x->>'created_at')::timestamptz) over (order by page, n) ok from _p where sort = 'oldest') q), 'PPL-13: oldest first');
select is((select count(*)::int from _p where x->>'id' in ('a6211111-1111-1111-1111-111111111111','a6221111-1111-1111-1111-111111111111')), 0, 'PPL-14: staff are not in it');
select is((select x->>'kind' from _p where sort='newest' and x->>'id'='a6251111-1111-1111-1111-111111111111'), 'merchant', 'PPL-15: owns a store');
select is((select x->>'kind' from _p where sort='newest' and x->>'id'='a6261111-1111-1111-1111-111111111111'), 'worker', 'PPL-16: works in one');
select is((select x->>'kind' from _p where sort='newest' and x->>'id'='a6271111-1111-1111-1111-111111111111'), 'customer', 'PPL-17: neither');
select is((select x->'stores'->>0 from _p where sort='newest' and x->>'id'='a6251111-1111-1111-1111-111111111111'), 'People62', 'PPL-18: with the store''s name');
select ok((select bool_and(x->>'phone' is null or x->>'phone' like '%*%') from _p), 'PPL-19: no whole number');
select is(jsonb_array_length(public.admin_people('newest',100000)->'rows'), 0, 'PPL-20: past the end is empty');

select * from finish();
rollback;
