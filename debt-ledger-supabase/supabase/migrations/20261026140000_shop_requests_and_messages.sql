-- Recovered on 2026-12-17 from the staging project's migration history
-- (supabase_migrations.schema_migrations). It was applied to staging on
-- 2026-10-26 but never committed to this repository.

begin;

create table public.shop_requests (

 id uuid primary key,

 business_customer_id uuid not null references public.business_customers(id) on delete restrict,

 business_id uuid not null references public.businesses(id) on delete restrict,

 customer_user_id uuid not null references auth.users(id) on delete restrict,

 subject text not null check(char_length(subject) between 1 and 120),

 status text not null default 'pending' check(status in ('pending','accepted','declined','completed','cancelled')),

 created_at timestamptz not null default now(), updated_at timestamptz not null default now()

);

create index shop_requests_customer on public.shop_requests(customer_user_id,updated_at desc,id);

create index shop_requests_business on public.shop_requests(business_id,updated_at desc,id);

create table public.shop_request_messages (

 id uuid primary key,

 request_id uuid not null references public.shop_requests(id) on delete restrict,

 sender_user_id uuid not null references auth.users(id) on delete restrict,

 sender_workspace text not null check(sender_workspace in ('customer','merchant')),

 body text not null check(char_length(body) between 1 and 2000),

 status_event text check(status_event in ('pending','accepted','declined','completed','cancelled')),

 created_at timestamptz not null default now()

);

create index shop_messages_thread on public.shop_request_messages(request_id,created_at desc,id);

alter table public.shop_requests enable row level security;

alter table public.shop_request_messages enable row level security;

revoke all on public.shop_requests,public.shop_request_messages from public,anon,authenticated;

grant select on public.shop_requests,public.shop_request_messages to authenticated;

create policy shop_requests_read on public.shop_requests for select to authenticated using (

 (customer_user_id=(select auth.uid()) and private.can_customer_access_business_customer(business_customer_id))

 or private.is_business_member(business_id,array['owner','admin']::public.business_role[]));

create policy shop_messages_read on public.shop_request_messages for select to authenticated using (

 exists(select 1 from public.shop_requests r where r.id=request_id));



create function private.command_shop_message(p_request_id uuid,p_message_id uuid,p_workspace text,p_body text,

 p_business_customer_id uuid default null,p_status text default null)

returns uuid language plpgsql security definer set search_path='' as $$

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

   select owner_user_id into v_target from public.businesses where id=v_request.business_id;

 else v_target:=v_request.customer_user_id; end if;

 perform private.enqueue_notification(v_target,'system','رسالة جديدة في طلب المحل','لديك تحديث في طلبك أو مراسلات المحل.',

   'shop_request',p_request_id,jsonb_build_object('workspace',case when p_workspace='customer' then 'merchant' else 'customer' end,

   'business_id',v_request.business_id,'business_customer_id',v_request.business_customer_id));

 return p_request_id;

end $$;

create function public.send_shop_message(p_request_id uuid,p_message_id uuid,p_workspace text,p_body text,

 p_business_customer_id uuid default null,p_status text default null)

returns uuid language sql set search_path='' as $$

 select private.command_shop_message(p_request_id,p_message_id,p_workspace,p_body,p_business_customer_id,p_status)

$$;

revoke all on function private.command_shop_message(uuid,uuid,text,text,uuid,text),

 public.send_shop_message(uuid,uuid,text,text,uuid,text) from public,anon;

grant execute on function private.command_shop_message(uuid,uuid,text,text,uuid,text),

 public.send_shop_message(uuid,uuid,text,text,uuid,text) to authenticated;

notify pgrst,'reload schema';

commit;
