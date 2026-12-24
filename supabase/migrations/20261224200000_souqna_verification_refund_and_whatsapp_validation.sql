-- Fix exact refund amount, preserve subscription period on upgrade approval,
-- and validate Egyptian WhatsApp mobile numbers inside the database.

create or replace function public.souqna_admin_review_shop_verification(
  p_request_id uuid, p_approve boolean, p_admin_note text default null
) returns jsonb
language plpgsql security definer
set search_path = 'pg_catalog', 'public'
as $function$
declare
  v_req public.souqna_shop_verification_requests%rowtype;
  v_wallet public.souqna_user_wallet_accounts%rowtype;
  v_balance numeric;
  v_refund_tx uuid;
  v_refund_amount numeric(12,2);
  v_start timestamptz;
  v_end timestamptz;
  v_ref text;
begin
  if auth.uid() is null or not public.souqna_is_admin() then
    raise exception 'غير مصرح بمراجعة طلب التوثيق';
  end if;
  select * into v_req from public.souqna_shop_verification_requests
   where id=p_request_id for update;
  if not found then raise exception 'طلب التوثيق غير موجود'; end if;
  if v_req.status <> 'pending' then raise exception 'تمت مراجعة هذا الطلب مسبقاً'; end if;

  if p_approve then
    v_start := coalesce(v_req.subscription_started_at,now());
    v_end := coalesce(v_req.subscription_expires_at,v_start+interval '1 month');
    update public.souqna_shop_verification_requests
       set status='approved',admin_note=nullif(btrim(coalesce(p_admin_note,'')),''),
           reviewed_by=auth.uid(),reviewed_at=now(),
           subscription_started_at=v_start,subscription_expires_at=v_end
     where id=p_request_id;
    return jsonb_build_object('status','approved','subscription_started_at',v_start,'subscription_expires_at',v_end);
  end if;

  if v_req.refunded_at is not null then raise exception 'تم رد رسوم هذا الطلب مسبقاً'; end if;
  v_refund_amount := coalesce(v_req.charged_amount_egp,v_req.monthly_price_egp);
  if v_refund_amount is null or v_refund_amount <= 0 then
    raise exception 'قيمة الخصم المسجلة للطلب غير صالحة؛ لم يتم رد أي مبلغ';
  end if;
  v_ref := 'SQV-R-'||upper(substr(replace(v_req.id::text,'-',''),1,20));
  if exists(select 1 from public.souqna_user_wallet_transactions where reference_code=v_ref) then
    raise exception 'تم تسجيل استرداد هذا الطلب مسبقاً';
  end if;
  select * into v_wallet from public.souqna_user_wallet_accounts
   where owner_id=v_req.owner_id for update;
  if not found then raise exception 'محفظة صاحب المحل غير موجودة لإتمام رد الرسوم'; end if;
  v_balance := v_wallet.balance_egp+v_refund_amount;
  update public.souqna_user_wallet_accounts set balance_egp=v_balance,updated_at=now()
   where id=v_wallet.id;
  insert into public.souqna_user_wallet_transactions
    (wallet_id,owner_id,transaction_type,amount_egp,balance_after_egp,reference_code,note,created_by)
  values (v_wallet.id,v_req.owner_id,'shop_verification_refund',v_refund_amount,v_balance,
    v_ref,'رد المبلغ المخصوم فعلياً لطلب التوثيق المرفوض',auth.uid())
  returning id into v_refund_tx;
  update public.souqna_shop_verification_requests
     set status='rejected',admin_note=nullif(btrim(coalesce(p_admin_note,'')),''),
         reviewed_by=auth.uid(),reviewed_at=now(),refunded_at=now()
   where id=p_request_id;
  return jsonb_build_object('status','rejected','refunded_amount_egp',v_refund_amount,
    'balance_after_egp',v_balance,'refund_transaction_id',v_refund_tx);
end;
$function$;

create or replace function public.souqna_submit_shop_verification(
  p_shop_id bigint,p_plan_code text,p_whatsapp_phone text,p_request_key uuid
) returns jsonb
language plpgsql security definer set search_path=''
as $function$
declare
  v_owner uuid:=auth.uid();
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
  v_active boolean:=false;
  v_whatsapp_digits text;
begin
  if v_owner is null then raise exception 'يجب تسجيل الدخول أولاً' using errcode='28000'; end if;
  if p_request_key is null then raise exception 'مفتاح الطلب غير صالح' using errcode='22023'; end if;
  select * into v_shop from public.shops where id=p_shop_id and owner_id=v_owner for update;
  if not found then raise exception 'المحل غير موجود أو لا تملك صلاحية إدارته' using errcode='42501'; end if;
  select * into v_request from public.souqna_shop_verification_requests where request_key=p_request_key;
  if found then return jsonb_build_object('request_id',v_request.id,'status',v_request.status,'amount_egp',v_request.charged_amount_egp,'duplicate',true); end if;
  if exists(select 1 from public.souqna_shop_verification_requests where shop_id=p_shop_id and status='pending') then
    raise exception 'لديك طلب توثيق قيد المراجعة بالفعل' using errcode='P0001';
  end if;
  select * into v_subscription from public.souqna_shop_verification_subscriptions where shop_id=p_shop_id for update;
  v_active:=found and v_subscription.status='active' and v_subscription.ends_at>now();
  if v_active then
    if v_subscription.plan_code<>'verified' then raise exception 'باقة التوثيق مع واتساب فعالة بالفعل حتى %',v_subscription.ends_at using errcode='P0001'; end if;
    if p_plan_code<>'verified_whatsapp' then raise exception 'المحل موثق بالفعل. اختر إضافة واتساب للترقية.' using errcode='P0001'; end if;
    v_monthly_price:=250; v_amount:=150; v_start:=v_subscription.starts_at; v_end:=v_subscription.ends_at;
  else
    if p_plan_code not in ('verified','verified_whatsapp') then raise exception 'نوع الاشتراك غير صحيح' using errcode='22023'; end if;
    v_monthly_price:=case when p_plan_code='verified_whatsapp' then 250 else 100 end;
    v_amount:=v_monthly_price; v_start:=now(); v_end:=now()+interval '1 month';
  end if;
  if p_plan_code='verified_whatsapp' then
    v_whatsapp_digits:=regexp_replace(coalesce(p_whatsapp_phone,''),'[^0-9]','','g');
    if left(v_whatsapp_digits,2)='00' then v_whatsapp_digits:=substr(v_whatsapp_digits,3); end if;
    if left(v_whatsapp_digits,1)='0' then v_whatsapp_digits:='20'||substr(v_whatsapp_digits,2); end if;
    if v_whatsapp_digits !~ '^20(10|11|12|15)[0-9]{8}$' then
      raise exception 'رقم واتساب غير صالح. أدخل رقم موبايل مصري صحيحاً مثل +2010XXXXXXXX.' using errcode='22023';
    end if;
    p_whatsapp_phone:='+'||v_whatsapp_digits;
  else
    p_whatsapp_phone:=null;
  end if;
  select * into v_wallet from public.souqna_user_wallet_accounts where owner_id=v_owner for update;
  if not found then raise exception 'لا توجد محفظة مرتبطة بالمحل. اشحن المحفظة أو تواصل مع الإدارة.' using errcode='P0001'; end if;
  if v_wallet.balance_egp<v_amount then raise exception 'رصيد المحفظة غير كافٍ. المطلوب % جنيه والمتاح % جنيه.',v_amount,v_wallet.balance_egp using errcode='P0001'; end if;
  v_full_name:=left(coalesce(nullif(btrim(v_shop.name),''),'صاحب المحل'),120);
  if char_length(v_full_name)<2 then v_full_name:='صاحب المحل'; end if;
  v_phone:=left(coalesce(nullif(btrim(v_shop.phone),''),'غير مسجل'),30);
  if char_length(v_phone)<7 then v_phone:='غير مسجل'; end if;
  v_email:=left(coalesce(nullif(btrim((select email from auth.users where id=v_owner)),''),'غير مسجل'),254);
  if char_length(v_email)<5 then v_email:='غير مسجل'; end if;
  v_address:=left(case when char_length(btrim(coalesce(v_shop.address,'')))>=5 then btrim(v_shop.address)
    when char_length(btrim(coalesce(v_shop.name,'')))>=5 then btrim(v_shop.name) else 'عنوان المحل' end,500);
  update public.souqna_user_wallet_accounts set balance_egp=balance_egp-v_amount,updated_at=now() where id=v_wallet.id;
  insert into public.souqna_shop_verification_requests
    (shop_id,owner_id,full_name,phone,email,address,monthly_price_egp,plan_code,whatsapp_phone,charged_amount_egp,request_key,status,subscription_started_at,subscription_expires_at)
  values (p_shop_id,v_owner,v_full_name,v_phone,v_email,v_address,v_monthly_price,p_plan_code,p_whatsapp_phone,v_amount,p_request_key,'pending',v_start,v_end)
  returning * into v_request;
  insert into public.souqna_user_wallet_transactions
    (wallet_id,owner_id,transaction_type,amount_egp,balance_after_egp,reference_code,note,created_by)
  values (v_wallet.id,v_owner,'subscription_charge',-v_amount,v_wallet.balance_egp-v_amount,
    'SQV-'||upper(substr(replace(v_request.id::text,'-',''),1,12)),
    case when v_active then 'ترقية التوثيق بإضافة واتساب - فرق الباقة'
      when p_plan_code='verified_whatsapp' then 'اشتراك توثيق المحل مع واتساب' else 'اشتراك توثيق المحل' end,v_owner);
  return jsonb_build_object('request_id',v_request.id,'status','pending','amount_egp',v_amount,
    'monthly_price_egp',v_monthly_price,'balance_after_egp',v_wallet.balance_egp-v_amount,
    'plan_code',p_plan_code,'duplicate',false,'upgrade',v_active);
end;
$function$;

revoke all on function public.souqna_submit_shop_verification(bigint,text,text,uuid) from public,anon;
grant execute on function public.souqna_submit_shop_verification(bigint,text,text,uuid) to authenticated;
revoke all on function public.souqna_admin_review_shop_verification(uuid,boolean,text) from public,anon;
grant execute on function public.souqna_admin_review_shop_verification(uuid,boolean,text) to authenticated;
