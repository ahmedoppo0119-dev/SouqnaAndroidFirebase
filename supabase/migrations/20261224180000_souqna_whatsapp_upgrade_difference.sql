create or replace function public.souqna_submit_shop_verification(
  p_shop_id bigint, p_plan_code text, p_whatsapp_phone text, p_request_key uuid
) returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_owner uuid := auth.uid();
  v_shop public.shops%rowtype;
  v_wallet public.souqna_user_wallet_accounts%rowtype;
  v_subscription public.souqna_shop_verification_subscriptions%rowtype;
  v_amount numeric(12,2);
  v_monthly_price numeric(12,2);
  v_start timestamptz;
  v_end timestamptz;
  v_request public.souqna_shop_verification_requests%rowtype;
  v_full_name text;
  v_phone text;
  v_email text;
  v_address text;
  v_active boolean := false;
begin
  if v_owner is null then raise exception 'يجب تسجيل الدخول أولاً' using errcode = '28000'; end if;
  if p_request_key is null then raise exception 'مفتاح الطلب غير صالح' using errcode = '22023'; end if;
  select * into v_shop from public.shops where id = p_shop_id and owner_id = v_owner for update;
  if not found then raise exception 'المحل غير موجود أو لا تملك صلاحية إدارته' using errcode = '42501'; end if;
  select * into v_request from public.souqna_shop_verification_requests where request_key = p_request_key;
  if found then return jsonb_build_object('request_id',v_request.id,'status',v_request.status,'amount_egp',v_request.charged_amount_egp,'duplicate',true); end if;
  if exists(select 1 from public.souqna_shop_verification_requests where shop_id=p_shop_id and status='pending') then
    raise exception 'لديك طلب توثيق قيد المراجعة بالفعل' using errcode = 'P0001';
  end if;
  select * into v_subscription from public.souqna_shop_verification_subscriptions where shop_id=p_shop_id for update;
  v_active := found and v_subscription.status='active' and v_subscription.ends_at>now();
  if v_active then
    if v_subscription.plan_code <> 'verified' then raise exception 'باقة التوثيق مع واتساب فعالة بالفعل حتى %',v_subscription.ends_at using errcode='P0001'; end if;
    if p_plan_code <> 'verified_whatsapp' then raise exception 'المحل موثق بالفعل. اختر إضافة واتساب للترقية.' using errcode='P0001'; end if;
    v_monthly_price:=250; v_amount:=150; v_start:=v_subscription.starts_at; v_end:=v_subscription.ends_at;
  else
    if p_plan_code not in ('verified','verified_whatsapp') then raise exception 'نوع الاشتراك غير صحيح' using errcode='22023'; end if;
    v_monthly_price:=case when p_plan_code='verified_whatsapp' then 250 else 100 end;
    v_amount:=v_monthly_price; v_start:=now(); v_end:=now()+interval '1 month';
  end if;
  if p_plan_code='verified_whatsapp' and (p_whatsapp_phone is null or char_length(btrim(p_whatsapp_phone))<7) then raise exception 'أدخل رقم واتساب صحيحاً' using errcode='22023'; end if;
  if p_plan_code='verified' then p_whatsapp_phone:=null; end if;
  select * into v_wallet from public.souqna_user_wallet_accounts where owner_id=v_owner for update;
  if not found then raise exception 'لا توجد محفظة مرتبطة بالمحل. اشحن المحفظة أو تواصل مع الإدارة.' using errcode='P0001'; end if;
  if v_wallet.balance_egp<v_amount then raise exception 'رصيد المحفظة غير كافٍ. المطلوب % جنيه والمتاح % جنيه.',v_amount,v_wallet.balance_egp using errcode='P0001'; end if;
  v_full_name:=left(coalesce(nullif(btrim(v_shop.name),''),'صاحب المحل'),120);
  if char_length(v_full_name)<2 then v_full_name:='صاحب المحل'; end if;
  v_phone:=left(coalesce(nullif(btrim(v_shop.phone),''),'غير مسجل'),30);
  if char_length(v_phone)<7 then v_phone:='غير مسجل'; end if;
  v_email:=left(coalesce(nullif(btrim((select email from auth.users where id=v_owner)),''),'غير مسجل'),254);
  if char_length(v_email)<5 then v_email:='غير مسجل'; end if;
  v_address:=left(case when char_length(btrim(coalesce(v_shop.address,'')))>=5 then btrim(v_shop.address) when char_length(btrim(coalesce(v_shop.name,'')))>=5 then btrim(v_shop.name) else 'عنوان المحل' end,500);
  update public.souqna_user_wallet_accounts set balance_egp=balance_egp-v_amount,updated_at=now() where id=v_wallet.id;
  insert into public.souqna_shop_verification_requests
    (shop_id,owner_id,full_name,phone,email,address,monthly_price_egp,plan_code,whatsapp_phone,charged_amount_egp,request_key,status,subscription_started_at,subscription_expires_at)
  values (p_shop_id,v_owner,v_full_name,v_phone,v_email,v_address,v_monthly_price,p_plan_code,p_whatsapp_phone,v_amount,p_request_key,'pending',v_start,v_end)
  returning * into v_request;
  insert into public.souqna_user_wallet_transactions(wallet_id,owner_id,transaction_type,amount_egp,balance_after_egp,reference_code,note,created_by)
  values (v_wallet.id,v_owner,'subscription_charge',-v_amount,v_wallet.balance_egp-v_amount,'SQV-'||upper(substr(replace(v_request.id::text,'-',''),1,12)),
    case when v_active then 'ترقية التوثيق بإضافة واتساب - فرق الباقة' when p_plan_code='verified_whatsapp' then 'اشتراك توثيق المحل مع واتساب' else 'اشتراك توثيق المحل' end,v_owner);
  return jsonb_build_object('request_id',v_request.id,'status','pending','amount_egp',v_amount,'monthly_price_egp',v_monthly_price,'balance_after_egp',v_wallet.balance_egp-v_amount,'plan_code',p_plan_code,'duplicate',false,'upgrade',v_active);
end;
$function$;
revoke all on function public.souqna_submit_shop_verification(bigint,text,text,uuid) from public, anon;
grant execute on function public.souqna_submit_shop_verification(bigint,text,text,uuid) to authenticated;