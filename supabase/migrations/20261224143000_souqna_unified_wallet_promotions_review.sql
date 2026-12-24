-- Paid promotions from the single per-user wallet. Additive migration for test branch only.
alter table public.ad_promotions
  add column if not exists review_status text not null default 'pending',
  add column if not exists review_note text,
  add column if not exists reviewed_by uuid references auth.users(id),
  add column if not exists reviewed_at timestamptz,
  add column if not exists request_key uuid;

alter table public.ad_promotions
  add constraint ad_promotions_review_status_check
  check (review_status in ('pending','approved','rejected'));

create unique index if not exists ad_promotions_request_key_uidx
  on public.ad_promotions(request_key) where request_key is not null;

-- Prevent client-side creation/approval; all paid promotion requests go through RPC.
revoke insert, delete on public.ad_promotions from anon, authenticated;
grant update (review_status, review_note, reviewed_by, reviewed_at) on public.ad_promotions to authenticated;

create or replace function public.souqna_submit_wallet_promotion(
 p_target_type text,
 p_target_id bigint,
 p_amount_egp numeric,
 p_duration_days integer,
 p_request_key uuid
) returns jsonb
language plpgsql security definer set search_path=''
as $$
declare
 v_owner uuid := auth.uid();
 v_wallet public.souqna_user_wallet_accounts%rowtype;
 v_existing public.ad_promotions%rowtype;
 v_promo public.ad_promotions%rowtype;
 v_amount numeric(12,2) := round(p_amount_egp,2);
 v_reference text := 'SQW-P-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,20));
 v_owned boolean := false;
begin
 if v_owner is null then raise exception 'سجّل الدخول أولاً' using errcode='28000'; end if;
 if p_request_key is null then raise exception 'مفتاح الطلب غير صالح' using errcode='22023'; end if;
 if p_target_type not in ('product','used','crafts','couriers','cars','materials','realestate')
    or p_target_id is null or p_target_id<=0
    or v_amount<50 or v_amount>5000
    or p_duration_days<1 or p_duration_days>30 then
   raise exception 'بيانات الترويج غير صحيحة' using errcode='22023';
 end if;

 select * into v_existing from public.ad_promotions where request_key=p_request_key;
 if found then return jsonb_build_object('promotion_id',v_existing.id,'status',v_existing.review_status,'duplicate',true); end if;

 if p_target_type='product' then
   select exists(
     select 1 from public.products p
     left join public.shops s on s.id=p.shop_id
     where p.id=p_target_id and (p.owner_id=v_owner or s.owner_id=v_owner)
   ) into v_owned;
 elsif p_target_type='used' then
   select exists(select 1 from public.used_listings where id=p_target_id and user_id=v_owner) into v_owned;
 elsif p_target_type='crafts' then
   select exists(select 1 from public.craftspeople where id=p_target_id and user_id=v_owner) into v_owned;
 elsif p_target_type='couriers' then
   select exists(select 1 from public.local_couriers where id=p_target_id and user_id=v_owner) into v_owned;
 elsif p_target_type='cars' then
   select exists(select 1 from public.car_listings where id=p_target_id and user_id=v_owner) into v_owned;
 elsif p_target_type='materials' then
   select exists(select 1 from public.material_listings where id=p_target_id and user_id=v_owner) into v_owned;
 elsif p_target_type='realestate' then
   select exists(select 1 from public.real_estate_listings where id=p_target_id and user_id=v_owner) into v_owned;
 end if;
 if not v_owned then raise exception 'لا يمكنك ترويج إعلان لا تملكه' using errcode='42501'; end if;

 select * into v_wallet from public.souqna_user_wallet_accounts where owner_id=v_owner for update;
 if not found then raise exception 'لا توجد محفظة لهذا الحساب. اشحن المحفظة أولاً.' using errcode='P0001'; end if;
 if v_wallet.balance_egp<v_amount then
   raise exception 'رصيد المحفظة غير كافٍ. الرصيد الحالي: % جنيه، والمطلوب: % جنيه',v_wallet.balance_egp,v_amount using errcode='P0001';
 end if;

 update public.souqna_user_wallet_accounts set balance_egp=balance_egp-v_amount,updated_at=now() where id=v_wallet.id;
 insert into public.ad_promotions(owner_id,target_type,target_id,amount_egp,duration_days,payment_method,payment_status,payment_reference,review_status,request_key)
 values(v_owner,p_target_type,p_target_id,v_amount,p_duration_days,'wallet','pending',v_reference,'pending',p_request_key)
 returning * into v_promo;

 insert into public.souqna_user_wallet_transactions(wallet_id,owner_id,transaction_type,amount_egp,balance_after_egp,reference_code,note,created_by)
 values(v_wallet.id,v_owner,'promotion_charge',-v_amount,v_wallet.balance_egp-v_amount,v_reference,
        'طلب ترويج إعلان #'||v_promo.id||' — قيد مراجعة الإدارة',v_owner);

 return jsonb_build_object('promotion_id',v_promo.id,'status','pending','review_status','pending',
   'amount_egp',v_amount,'balance_after_egp',v_wallet.balance_egp-v_amount,'reference',v_reference,'duplicate',false);
end;
$$;

revoke all on function public.souqna_submit_wallet_promotion(text,bigint,numeric,integer,uuid) from public,anon;
grant execute on function public.souqna_submit_wallet_promotion(text,bigint,numeric,integer,uuid) to authenticated;

create or replace function public.souqna_process_promotion_review()
returns trigger language plpgsql security definer set search_path=''
as $$
declare
 v_wallet public.souqna_user_wallet_accounts%rowtype;
 v_ref text;
begin
 if new.review_status is not distinct from old.review_status then return new; end if;
 if new.review_status='approved' then
   new.payment_status:='paid';
   new.starts_at:=now();
   new.ends_at:=now()+(new.duration_days||' days')::interval;
   new.reviewed_at:=coalesce(new.reviewed_at,now());
 elsif new.review_status='rejected' then
   new.payment_status:='failed';
   new.starts_at:=null; new.ends_at:=null;
   new.reviewed_at:=coalesce(new.reviewed_at,now());
   v_ref:='SQW-R-'||upper(substr(replace(new.id::text,'-',''),1,20));
   if not exists(select 1 from public.souqna_user_wallet_transactions where reference_code=v_ref) then
     select * into v_wallet from public.souqna_user_wallet_accounts where owner_id=new.owner_id for update;
     if not found then raise exception 'تعذر رد قيمة الترويج: محفظة العميل غير موجودة'; end if;
     update public.souqna_user_wallet_accounts set balance_egp=balance_egp+new.amount_egp,updated_at=now() where id=v_wallet.id;
     insert into public.souqna_user_wallet_transactions(wallet_id,owner_id,transaction_type,amount_egp,balance_after_egp,reference_code,note,created_by)
     values(v_wallet.id,new.owner_id,'refund',new.amount_egp,v_wallet.balance_egp+new.amount_egp,v_ref,
       'استرداد قيمة ترويج مرفوض #'||new.id,new.reviewed_by);
   end if;
 end if;
 return new;
end;
$$;
drop trigger if exists souqna_promotion_review_process on public.ad_promotions;
create trigger souqna_promotion_review_process
before update of review_status on public.ad_promotions
for each row execute function public.souqna_process_promotion_review();

-- Only approved, paid and currently running campaigns are publicly selectable.
drop policy if exists "Public view active paid promotions" on public.ad_promotions;
create policy "Public view active approved paid promotions"
on public.ad_promotions for select to anon,authenticated
using (review_status='approved' and payment_status='paid' and starts_at<=now() and ends_at>now());

drop policy if exists "souqna admins review promotions" on public.ad_promotions;
create policy "souqna admins review promotions"
on public.ad_promotions for update to authenticated
using (public.souqna_is_admin())
with check (public.souqna_is_admin());



create or replace function public.souqna_admin_review_wallet_promotion(p_promotion_id bigint,p_approve boolean,p_note text default null)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_row public.ad_promotions%rowtype;
begin
 if auth.uid() is null or not public.souqna_is_admin() then raise exception 'admin_only'; end if;
 select * into v_row from public.ad_promotions where id=p_promotion_id for update;
 if not found then raise exception 'promotion_not_found'; end if;
 if v_row.review_status<>'pending' then raise exception 'promotion_not_pending'; end if;
 update public.ad_promotions set review_status=case when p_approve then 'approved' else 'rejected' end,
   review_note=left(nullif(btrim(coalesce(p_note,'')),''),500),reviewed_by=auth.uid(),reviewed_at=now()
 where id=p_promotion_id;
 return jsonb_build_object('success',true,'id',p_promotion_id,'review_status',case when p_approve then 'approved' else 'rejected' end);
end; $$;
revoke all on function public.souqna_admin_review_wallet_promotion(bigint,boolean,text) from public,anon;
grant execute on function public.souqna_admin_review_wallet_promotion(bigint,boolean,text) to authenticated;

drop policy if exists "souqna admins view wallet promotions" on public.ad_promotions;
create policy "souqna admins view wallet promotions" on public.ad_promotions for select to authenticated using (public.souqna_is_admin());
