-- 043_notification_amount_format.sql
-- Notification bodies show amounts like the app: no trailing scale zeros.
begin;
select plan(5);

select is(private.format_notification_amount(100.0000), '100', 'NAF-01: whole amount has no decimals');
select is(private.format_notification_amount(2501.0100), '2,501.01', 'NAF-02: fractional amount keeps two decimals');
select is(private.format_notification_amount(1234567.5), '1,234,567.50', 'NAF-03: thousands separators and two decimals');
select is(private.format_notification_amount(0.005), '0.01', 'NAF-04: rounds to two decimals');
select ok(
  position('format_notification_amount' in pg_get_functiondef('private.enrich_financial_notification()'::regprocedure)) > 0,
  'NAF-05: financial notifications use the formatter');

select * from finish();
rollback;
