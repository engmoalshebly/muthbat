-- Financial integrity monitoring contract (production readiness).
begin;
select plan(8);

select has_function('private','run_financial_integrity_checks',array[]::text[],'Integrity check runner exists');
select has_function('private','financial_integrity_status',array[]::text[],'Integrity status exists');
select ok(exists(select 1 from cron.job where jobname='muthbat-financial-integrity-hourly' and active),
  'Financial integrity cron is active');

select ok(not has_function_privilege('authenticated','private.run_financial_integrity_checks()','execute'),
  'authenticated cannot run integrity checks');
select ok(not has_function_privilege('anon','private.financial_integrity_status()','execute'),
  'anon cannot read integrity status');
select ok(has_function_privilege('service_role','private.financial_integrity_status()','execute'),
  'service_role can read integrity status');

select lives_ok($$ select private.run_financial_integrity_checks() $$,'Integrity checks run cleanly');
select is((select count(*)::int from private.financial_integrity_status()),4,'Status reports all four checks');

select * from finish();
rollback;
