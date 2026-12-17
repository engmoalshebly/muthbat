-- Recovered on 2026-12-17 from the staging project's migration history
-- (supabase_migrations.schema_migrations). It was applied to staging on
-- 2026-10-27 but never committed to this repository.
-- The staging history row for this version has no statements, so this file
-- was reconstructed from the live staging schema (columns, constraints,
-- indexes, function definitions and grants as they exist there).

begin;

alter table public.shop_request_messages
  add column reply_to_message_id uuid references public.shop_request_messages(id) on delete restrict,
  add column linked_entry_id uuid references public.ledger_entries(id) on delete restrict;

create index shop_messages_reply on public.shop_request_messages(reply_to_message_id) where reply_to_message_id is not null;
create index shop_messages_entry on public.shop_request_messages(linked_entry_id) where linked_entry_id is not null;

CREATE OR REPLACE FUNCTION private.send_shop_chat_message(p_request_id uuid, p_message_id uuid, p_workspace text, p_body text, p_business_customer_id uuid DEFAULT NULL::uuid, p_reply_to uuid DEFAULT NULL::uuid, p_entry_id uuid DEFAULT NULL::uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_request public.shop_requests%rowtype; v_existing public.shop_request_messages%rowtype; v_id uuid; v_had boolean;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='42501'; end if;
 perform pg_advisory_xact_lock(hashtextextended(p_request_id::text,0));
 select * into v_existing from public.shop_request_messages where id=p_message_id;
 v_had:=found;
 -- Existing command enforces relationship ownership, business membership,
 -- message idempotency and rate limiting before any reference is attached.
 v_id:=private.command_shop_message(p_request_id,p_message_id,p_workspace,p_body,p_business_customer_id,null);
 select * into strict v_request from public.shop_requests where id=v_id;
 if v_had then
   if v_existing.reply_to_message_id is distinct from p_reply_to or v_existing.linked_entry_id is distinct from p_entry_id then
     raise exception 'Message reference conflict' using errcode='22023';
   end if;
   return v_id;
 end if;
 if p_reply_to is not null and not exists(select 1 from public.shop_request_messages m where m.id=p_reply_to and m.request_id=v_id and m.id<>p_message_id) then
   raise exception 'Reply outside conversation' using errcode='22023';
 end if;
 if p_entry_id is not null and not exists(select 1 from public.ledger_entries e where e.id=p_entry_id and e.business_customer_id=v_request.business_customer_id and e.business_id=v_request.business_id) then
   raise exception 'Entry outside conversation' using errcode='22023';
 end if;
 update public.shop_request_messages set reply_to_message_id=p_reply_to,linked_entry_id=p_entry_id where id=p_message_id;
 return v_id;
end $function$;

CREATE OR REPLACE FUNCTION public.send_shop_chat_message(p_request_id uuid, p_message_id uuid, p_workspace text, p_body text, p_business_customer_id uuid DEFAULT NULL::uuid, p_reply_to uuid DEFAULT NULL::uuid, p_entry_id uuid DEFAULT NULL::uuid)
 RETURNS uuid
 LANGUAGE sql
 SET search_path TO ''
AS $function$
 select private.send_shop_chat_message(p_request_id,p_message_id,p_workspace,p_body,p_business_customer_id,p_reply_to,p_entry_id)
$function$;

revoke all on function private.send_shop_chat_message(uuid,uuid,text,text,uuid,uuid,uuid) from public,anon;
grant execute on function private.send_shop_chat_message(uuid,uuid,text,text,uuid,uuid,uuid) to authenticated;
revoke all on function public.send_shop_chat_message(uuid,uuid,text,text,uuid,uuid,uuid) from public,anon;
grant execute on function public.send_shop_chat_message(uuid,uuid,text,text,uuid,uuid,uuid) to authenticated,service_role;

notify pgrst, 'reload schema';

commit;
