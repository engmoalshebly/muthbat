-- 051_anon_grants.sql
-- Anonymous callers hold no privilege on tables, views or sequences in
-- schema public, and new objects do not receive any by default.
begin;
select plan(4);

select is(
  (select count(*)::int from pg_class c
     join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relkind in ('r', 'p', 'v', 'm', 'f')
      and has_table_privilege('anon', c.oid,
        'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')),
  0,
  'ANON-01: anon holds no privilege on any public table or view');

select is(
  (select count(*)::int from pg_class c
     join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      -- CASE keeps the planner from probing non-sequences first.
      and case when c.relkind = 'S'
        then has_sequence_privilege('anon', c.oid, 'USAGE,SELECT,UPDATE')
        else false end),
  0,
  'ANON-02: anon holds no privilege on any public sequence');

select is(
  (select count(*)::int from pg_default_acl d
     join pg_namespace n on n.oid = d.defaclnamespace
    where n.nspname = 'public'
      and d.defaclrole = 'postgres'::regrole
      and d.defaclacl::text like '%anon=%'),
  0,
  'ANON-03: postgres default privileges in public grant anon nothing');

create view public._anon_grant_probe as select 1 as one;
select ok(
  not has_table_privilege('anon', 'public._anon_grant_probe', 'SELECT'),
  'ANON-04: a newly created view is not readable by anon');

select * from finish();
rollback;
