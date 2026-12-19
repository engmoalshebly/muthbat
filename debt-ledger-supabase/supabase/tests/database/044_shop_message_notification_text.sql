-- 044_shop_message_notification_text.sql
-- Shop request notifications are worded for the recipient's side.
begin;
select plan(3);

select ok(
  position('رسالة جديدة من عميل' in pg_get_functiondef(
    'private.command_shop_message(uuid,uuid,text,text,uuid,text)'::regprocedure)) > 0,
  'SMN-01: merchants are told a customer wrote');
select ok(
  position('رد جديد من المحل' in pg_get_functiondef(
    'private.command_shop_message(uuid,uuid,text,text,uuid,text)'::regprocedure)) > 0,
  'SMN-02: customers are told the shop replied');
select ok(
  position('رسالة جديدة في طلب المحل' in pg_get_functiondef(
    'private.command_shop_message(uuid,uuid,text,text,uuid,text)'::regprocedure)) = 0,
  'SMN-03: the shared customer-worded title is gone');

select * from finish();
rollback;
