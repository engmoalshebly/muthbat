-- Fixes for two regressions in 20261219170000_merchant_settings_medium_fixes.
--
-- 1. That migration revoked EXECUTE on the 7-argument
--    private.command_post_manual_journal from `authenticated`. The public
--    post_manual_journal wrapper runs as the caller, so every manual journal
--    failed with "permission denied". The private function checks store
--    membership itself (owner, admin, accountant), as its predecessors did,
--    so the grant comes back.
-- 2. Its new private.command_shop_message (which tells the owner and every
--    active admin) was based on a copy older than
--    20261219100000_shop_message_notification_text, and brought back the one
--    customer-worded title for both sides. The recipients stay as they are;
--    each side gets its own wording again.

begin;

-- 1 -------------------------------------------------------------------------
grant execute on function private.command_post_manual_journal(uuid,date,text,jsonb,text,uuid,text) to authenticated;

-- 2 -------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.command_shop_message(p_request_id uuid, p_message_id uuid, p_workspace text, p_body text, p_business_customer_id uuid DEFAULT NULL::uuid, p_status text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_request public.shop_requests%rowtype; v_existing public.shop_request_messages%rowtype;
 v_bc public.business_customers%rowtype; v_target uuid;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='42501'; end if;
 if p_request_id is null or p_message_id is null or p_workspace is null or p_workspace not in ('customer','merchant')
   or p_body is null or char_length(btrim(p_body)) not between 1 and 2000 then
   raise exception 'Invalid message' using errcode='22023'; end if;
 -- Serializes creation and retries for a thread without guessing recipients.
 perform pg_advisory_xact_lock(hashtextextended(p_request_id::text,0));
 select * into v_request from public.shop_requests where id=p_request_id for update;
 if not found then
   if p_workspace<>'customer' or p_business_customer_id is null or p_status is not null
     or not private.can_customer_access_business_customer(p_business_customer_id) then
     raise exception 'Not authorized' using errcode='42501'; end if;
   select * into strict v_bc from public.business_customers where id=p_business_customer_id;
   insert into public.shop_requests(id,business_customer_id,business_id,customer_user_id,subject)
   values(p_request_id,v_bc.id,v_bc.business_id,auth.uid(),left(btrim(p_body),120)) returning * into v_request;
 end if;
 if p_business_customer_id is not null and p_business_customer_id<>v_request.business_customer_id then
   raise exception 'Request scope mismatch' using errcode='22023'; end if;
 if p_workspace='customer' then
   if v_request.customer_user_id<>auth.uid() or not private.can_customer_access_business_customer(v_request.business_customer_id) then
     raise exception 'Not authorized' using errcode='42501'; end if;
 else
   if not private.is_business_member(v_request.business_id,array['owner','admin']::public.business_role[]) then
     raise exception 'Not authorized' using errcode='42501'; end if;
 end if;
 select * into v_existing from public.shop_request_messages where id=p_message_id;
 if found then
   if v_existing.request_id<>p_request_id or v_existing.sender_user_id<>auth.uid()
     or v_existing.sender_workspace<>p_workspace or v_existing.body<>btrim(p_body)
     or v_existing.status_event is distinct from p_status then
     raise exception 'Message identifier conflict' using errcode='22023'; end if;
   return p_request_id;
 end if;
 if p_status is not null then
   if not ((p_workspace='customer' and p_status='cancelled' and v_request.status='pending')
     or (p_workspace='merchant' and v_request.status='pending' and p_status in ('accepted','declined'))
     or (p_workspace='merchant' and v_request.status='accepted' and p_status='completed')) then
     raise exception 'Invalid request transition' using errcode='22023'; end if;
 end if;
 if (select count(*) from public.shop_request_messages where request_id=p_request_id and sender_user_id=auth.uid()
   and created_at>now()-interval '1 minute')>=20 then
   raise exception 'Too many messages; retry later' using errcode='54000'; end if;
 insert into public.shop_request_messages(id,request_id,sender_user_id,sender_workspace,body,status_event)
 values(p_message_id,p_request_id,auth.uid(),p_workspace,btrim(p_body),p_status);
 update public.shop_requests set status=coalesce(p_status,status),updated_at=now() where id=p_request_id;
 if p_workspace='customer' then
   -- Everyone who can answer the request hears about it: the owner and the
   -- store's active admins, not the owner alone.
   for v_target in
     select b.owner_user_id from public.businesses b where b.id=v_request.business_id
     union
     select m.user_id from public.business_members m
      where m.business_id=v_request.business_id and m.status='active' and m.role in ('owner','admin')
   loop
     perform private.enqueue_notification(v_target,'system','رسالة جديدة من عميل',
       'أرسل عميل رسالة في أحد الطلبات. افتح الطلب للرد عليه.',
       'shop_request',p_request_id,jsonb_build_object('workspace','merchant',
       'business_id',v_request.business_id,'business_customer_id',v_request.business_customer_id));
   end loop;
 else
   v_target:=v_request.customer_user_id;
   perform private.enqueue_notification(v_target,'system','رد جديد من المحل',
     'لديك تحديث في طلبك أو مراسلات المحل.',
     'shop_request',p_request_id,jsonb_build_object('workspace','customer',
     'business_id',v_request.business_id,'business_customer_id',v_request.business_customer_id));
 end if;
 return p_request_id;
end $function$;

commit;
