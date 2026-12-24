-- An archived customer could only come back by being added again with the same
-- phone number. The owner can now restore one directly, through the same
-- receipt that already protects edits and archiving from being applied twice.
begin;

create or replace function public.mutate_customer_profile(p_request_id uuid,p_business_customer_id uuid,p_action text,p_profile jsonb default '{}')
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_payload jsonb; v_receipt private.customer_profile_command_receipts%rowtype; v_result jsonb; v_business uuid;
begin
  select business_id into v_business from public.business_customers where id=p_business_customer_id;
  if auth.uid() is null or p_request_id is null or v_business is null or not private.is_business_member(v_business,array['owner']::public.business_role[]) then
    raise exception 'Owner permission required' using errcode='42501';
  end if;
  v_payload:=jsonb_build_object('customer',p_business_customer_id,'action',p_action,'profile',p_profile);
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text||p_request_id::text,0));
  select * into v_receipt from private.customer_profile_command_receipts where user_id=auth.uid() and request_id=p_request_id;
  if found then
    if v_receipt.payload is distinct from v_payload then raise exception 'Request payload cannot change' using errcode='22023'; end if;
    return v_receipt.result;
  end if;
  if p_action='update' then
    v_result:=public.update_business_customer_profile(p_business_customer_id,p_profile->>'display_name',p_profile->>'note',
      (p_profile->>'credit_limit')::numeric,(p_profile->>'default_due_days')::smallint);
  elsif p_action='archive' then v_result:=public.archive_business_customer(p_business_customer_id);
  elsif p_action='restore' then
    -- trg_business_customers_plan_capacity applies the plan's customer limit.
    update public.business_customers set is_archived=false,updated_at=now() where id=p_business_customer_id;
    v_result:=jsonb_build_object('restored',true,'business_customer_id',p_business_customer_id);
  else raise exception 'Invalid action' using errcode='22023'; end if;
  insert into private.customer_profile_command_receipts values(auth.uid(),p_request_id,v_payload,v_result);
  return v_result;
end $$;
revoke all on function public.mutate_customer_profile(uuid,uuid,text,jsonb) from public,anon;
grant execute on function public.mutate_customer_profile(uuid,uuid,text,jsonb) to authenticated;

commit;
