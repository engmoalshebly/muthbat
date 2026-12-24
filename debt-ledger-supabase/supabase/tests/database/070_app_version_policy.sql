-- 070_app_version_policy.sql
-- The app version policy asks nothing until the operator sets it, is read by
-- signed-in apps only, and is changed by the service role alone.
begin;
select plan(23);

-- 1. As shipped
select is((select array_agg(platform order by platform) from private.app_version_policy), array['android'],
  'VER-01: one platform is seeded');
select is(public.app_version_policy('android'),
  '{"minBuild":0,"latestBuild":0,"updateUrl":null,"message":null}'::jsonb,
  'VER-02: nothing is asked of any build until the operator says so');

-- 2. Who may do what
select ok(has_function_privilege('authenticated','public.app_version_policy(text)','execute'),
  'VER-03: a signed-in app may read the policy');
select ok(not has_function_privilege('anon','public.app_version_policy(text)','execute'),
  'VER-04: a visitor may not');
select ok(not has_function_privilege('anon','public.service_set_app_version_policy(text,integer,integer,text,text)','execute')
      and not has_function_privilege('authenticated','public.service_set_app_version_policy(text,integer,integer,text,text)','execute'),
  'VER-05: neither may set it');
select ok(has_function_privilege('service_role','public.service_set_app_version_policy(text,integer,integer,text,text)','execute'),
  'VER-06: the service role may');
select ok((select relrowsecurity from pg_class where oid = 'private.app_version_policy'::regclass)
      and not has_table_privilege('authenticated','private.app_version_policy','SELECT,INSERT,UPDATE,DELETE')
      and not has_table_privilege('anon','private.app_version_policy','SELECT,INSERT,UPDATE,DELETE'),
  'VER-07: the table is closed to users');

-- 3. The operator sets it
set local role service_role;
select is(public.service_set_app_version_policy(' Android ',6109,6110,' https://example.test/muthbat-6110.apk ','  حدّث التطبيق  '),
  '{"minBuild":6109,"latestBuild":6110,"updateUrl":"https://example.test/muthbat-6110.apk","message":"حدّث التطبيق"}'::jsonb,
  'VER-08: the operator sets the policy and gets it back, trimmed');
select throws_ok($$select public.service_set_app_version_policy('android',6111,6110,null,null)$$,
  '22023',null,'VER-09: the newest build cannot be below the required one');
select throws_ok($$select public.service_set_app_version_policy('android',-1,6110,null,null)$$,
  '22023',null,'VER-10: a build is never negative');
select throws_ok($$select public.service_set_app_version_policy('android',null,6110,null,null)$$,
  '22023',null,'VER-11: nor missing');
select throws_ok($$select public.service_set_app_version_policy('android',6109,6110,'http://example.test/muthbat.apk',null)$$,
  '22023',null,'VER-12: the link must be https');
select throws_ok($$select public.service_set_app_version_policy('android',6109,6110,'https://example.test/a b.apk',null)$$,
  '22023',null,'VER-13: and one unbroken address');
select throws_ok($$select public.service_set_app_version_policy('android',6109,6110,null,repeat('x',301))$$,
  '22023',null,'VER-14: the message is at most 300 characters');
select throws_ok($$select public.service_set_app_version_policy('windows',0,0,null,null)$$,
  '22023',null,'VER-15: the platform is a known one');
reset role;
select is((select to_jsonb(p) - 'updated_at' from private.app_version_policy p where p.platform = 'android'),
  '{"platform":"android","min_build":6109,"latest_build":6110,"update_url":"https://example.test/muthbat-6110.apk","message":"حدّث التطبيق"}'::jsonb,
  'VER-16: a refused change leaves the stored policy as it was');
select throws_ok($$update private.app_version_policy set min_build = 7000 where platform = 'android'$$,
  '23514',null,'VER-17: the table itself refuses a required build above the newest');

-- 4. What the app sees
set local role authenticated;
select is(public.app_version_policy('android'),
  '{"minBuild":6109,"latestBuild":6110,"updateUrl":"https://example.test/muthbat-6110.apk","message":"حدّث التطبيق"}'::jsonb,
  'VER-18: a signed-in app reads the policy');
select is(public.app_version_policy(), public.app_version_policy('android'),
  'VER-19: Android is the platform when none is named');
select is(public.app_version_policy('ios'),
  '{"minBuild":0,"latestBuild":0,"updateUrl":null,"message":null}'::jsonb,
  'VER-20: a platform without a policy asks nothing');
select throws_ok($$select public.service_set_app_version_policy('android',0,0,null,null)$$,
  '42501',null,'VER-21: a signed-in user cannot change the policy');
select throws_ok($$select * from private.app_version_policy$$,
  '42501',null,'VER-22: nor read the table');
reset role;
set local role anon;
select throws_ok($$select public.app_version_policy('android')$$,
  '42501',null,'VER-23: a visitor cannot read the policy');
reset role;

select * from finish();
rollback;
