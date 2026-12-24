-- Souqna Barq: paid shop verification subscriptions with optional WhatsApp.
-- Additive only. Commit to the isolated test branch; do not apply to production yet.

alter table public.souqna_shop_verification_requests
  add column if not exists plan_code text not null default 'verified',
  add column if not exists whatsapp_phone text,
  add column if not exists charged_amount_egp numeric(12,2),
  add column if not exists request_key uuid;

alter table public.souqna_shop_verification_requests
  add constraint souqna_shop_verification_plan_code_check
  check (plan_code in ('verified','verified_whatsapp'));

alter table public.souqna_shop_verification_requests
  add constraint souqna_shop_verification_charge_check
  check (charged_amount_egp is null or charged_amount_egp > 0);

create unique index if not exists souqna_shop_verification_request_key_uidx
  on public.souqna_shop_verification_requests(request_key)
  where request_key is not null;

create table if not exists public.souqna_shop_verification_subscriptions (
  id uuid primary key default gen_random_uuid(),
  shop_id bigint not null unique references public.shops(id) on delete restrict,
  owner_id uuid not null references auth.users(id) on delete restrict,
  plan_code text not null check (plan_code in ('verified','verified_whatsapp')),
  whatsapp_phone text,
  status text not null default 'pending' check (status in ('pending','active','expired','rejected')),
  starts_at timestamptz,
  ends_at timestamptz,
  last_request_id uuid references public.souqna_shop_verification_requests(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint souqna_shop_verification_whatsapp_check
    check ((plan_code = 'verified' and whatsapp_phone is null) or
           (plan_code = 'verified_whatsapp' and whatsapp_phone is not null and char_length(btrim(whatsapp_phone)) >= 7))
);

alter table public.souqna_shop_verification_subscriptions enable row level security;
revoke all on public.souqna_shop_verification_subscriptions from anon, authenticated;
grant select on public.souqna_shop_verification_subscriptions to anon, authenticated;

-- New requests must go through the atomic wallet-charge RPC, never direct REST inserts.
revoke insert on public.souqna_shop_verification_requests from authenticated;
grant update (status, admin_note, reviewed_by, reviewed_at) on public.souqna_shop_verification_requests to authenticated;
drop policy if exists "souqna admins review shop verification" on public.souqna_shop_verification_requests;
create policy "souqna admins review shop verification" on public.souqna_shop_verification_requests for update to authenticated using (public.souqna_is_admin()) with check (public.souqna_is_admin());

create policy "public can view active shop verification badges"
on public.souqna_shop_verification_subscriptions
for select to anon, authenticated
using (status = 'active' and ends_at > now());

create policy "shop owners read own verification subscriptions"
on public.souqna_shop_verification_subscriptions
for select to authenticated
using (owner_id = (select auth.uid()));

create or replace function public.souqna_apply_shop_verification_review()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  if new.status = 'approved' and old.status is distinct from new.status then
    insert into public.souqna_shop_verification_subscriptions
      (shop_id, owner_id, plan_code, whatsapp_phone, status, starts_at, ends_at, last_request_id, updated_at)
    values (new.shop_id,new.owner_id,new.plan_code,new.whatsapp_phone,'active',
      coalesce(new.subscription_started_at,now()),coalesce(new.subscription_expires_at,now()+interval '1 month'),new.id,now())
    on conflict (shop_id) do update set owner_id=excluded.owner_id,plan_code=excluded.plan_code,
      whatsapp_phone=excluded.whatsapp_phone,status='active',starts_at=excluded.starts_at,ends_at=excluded.ends_at,
      last_request_id=excluded.last_request_id,updated_at=now();
  elsif new.status = 'rejected' and old.status is distinct from new.status then
    update public.souqna_shop_verification_subscriptions
       set status=case when ends_at>now() then 'active' else 'rejected' end,updated_at=now()
     where shop_id=new.shop_id and last_request_id=new.id;
    -- Return the original charge once when the administrator rejects the request.
    if new.refunded_at is null and coalesce(new.charged_amount_egp,new.monthly_price_egp,0)>0 then
      declare
        v_wallet public.souqna_user_wallet_accounts%rowtype;
        v_ref text := 'SQV-R-' || upper(substr(replace(new.id::text, '-', ''), 1, 20));
        v_amount numeric(12,2) := coalesce(new.charged_amount_egp,new.monthly_price_egp);
      begin
        if not exists(select 1 from public.souqna_user_wallet_transactions where reference_code=v_ref) then
          select * into v_wallet from public.souqna_user_wallet_accounts where owner_id=new.owner_id for update;
          if not found then raise exception 'تعذر رد مبلغ التوثيق: محفظة العميل غير موجودة'; end if;
          update public.souqna_user_wallet_accounts set balance_egp=balance_egp+v_amount,updated_at=now() where id=v_wallet.id;
          insert into public.souqna_user_wallet_transactions(wallet_id,owner_id,transaction_type,amount_egp,balance_after_egp,reference_code,note,created_by)
          values(v_wallet.id,new.owner_id,'refund',v_amount,v_wallet.balance_egp+v_amount,v_ref,'استرداد قيمة طلب توثيق مرفوض #'||new.id,new.reviewed_by);
        end if;
        update public.souqna_shop_verification_requests set refunded_at=now() where id=new.id and refunded_at is null;
      end;
    end if;
  end if;
  return new;
end;
$;

drop trigger if exists souqna_shop_verification_review_sync
  on public.souqna_shop_verification_requests;
create trigger souqna_shop_verification_review_sync
after update of status on public.souqna_shop_verification_requests
for each row execute function public.souqna_apply_shop_verification_review();

create or replace function public.souqna_submit_shop_verification(
  p_shop_id bigint,
  p_plan_code text,
  p_whatsapp_phone text,
  p_request_key uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner uuid := auth.uid();
  v_shop public.shops%rowtype;
  v_wallet public.souqna_user_wallet_accounts%rowtype;
  v_subscription public.souqna_shop_verification_subscriptions%rowtype;
  v_amount numeric(12,2);
  v_request public.souqna_shop_verification_requests%rowtype;
  v_full_name text;
  v_phone text;
  v_email text;
  v_address text;
begin
  if v_owner is null then
    raise exception 'يجب تسجيل الدخول أولاً' using errcode = '28000';
  end if;
  if p_request_key is null then
    raise exception 'مفتاح الطلب غير صالح' using errcode = '22023';
  end if;

  select * into v_shop
    from public.shops
   where id = p_shop_id and owner_id = v_owner
   for update;
  if not found then
    raise exception 'المحل غير موجود أو لا تملك صلاحية إدارته' using errcode = '42501';
  end if;

  select * into v_request
    from public.souqna_shop_verification_requests
   where request_key = p_request_key;
  if found then
    return jsonb_build_object('request_id', v_request.id, 'status', v_request.status,
                              'amount_egp', v_request.charged_amount_egp, 'duplicate', true);
  end if;

  select * into v_subscription
    from public.souqna_shop_verification_subscriptions
   where shop_id = p_shop_id
   for update;

  if found and v_subscription.status = 'active' and v_subscription.ends_at > now() then
    raise exception 'الاشتراك ما زال فعالاً' using errcode = 'P0001';
  end if;

  if exists (
    select 1 from public.souqna_shop_verification_requests
     where shop_id = p_shop_id and status = 'pending'
  ) then
    raise exception 'لديك طلب توثيق قيد المراجعة بالفعل' using errcode = 'P0001';
  end if;

  if v_subscription.id is null then
    if p_plan_code not in ('verified','verified_whatsapp') then
      raise exception 'نوع الاشتراك غير صحيح' using errcode = '22023';
    end if;
    v_amount := case when p_plan_code = 'verified_whatsapp' then 250 else 100 end;
  else
    p_plan_code := v_subscription.plan_code;
    p_whatsapp_phone := v_subscription.whatsapp_phone;
    v_amount := case when v_subscription.plan_code = 'verified_whatsapp' then 250 else 100 end;
  end if;

  if p_plan_code = 'verified_whatsapp' and
     (p_whatsapp_phone is null or char_length(btrim(p_whatsapp_phone)) < 7) then
    raise exception 'أدخل رقم واتساب صحيحاً' using errcode = '22023';
  end if;
  if p_plan_code = 'verified' then p_whatsapp_phone := null; end if;

  select * into v_wallet
    from public.souqna_user_wallet_accounts
   where owner_id = v_owner
   for update;
  if not found then
    raise exception 'لا توجد محفظة مرتبطة بالمحل. اشحن المحفظة أو تواصل مع الإدارة.' using errcode = 'P0001';
  end if;
  if v_wallet.balance_egp < v_amount then
    raise exception 'رصيد المحفظة غير كافٍ. اشحن المحفظة ثم أعد المحاولة.' using errcode = 'P0001';
  end if;

  v_full_name := left(coalesce(nullif(btrim(v_shop.name), ''), 'صاحب المحل'), 120);
  if char_length(v_full_name) < 2 then v_full_name := 'صاحب المحل'; end if;
  v_phone := left(coalesce(nullif(btrim(v_shop.phone), ''), 'غير مسجل'), 30);
  if char_length(v_phone) < 7 then v_phone := 'غير مسجل'; end if;
  v_email := left(coalesce(nullif(btrim((select email from auth.users where id = v_owner)), ''), 'غير مسجل'), 254);
  if char_length(v_email) < 5 then v_email := 'غير مسجل'; end if;
  v_address := left(case when char_length(btrim(coalesce(v_shop.address, ''))) >= 5 then btrim(v_shop.address)
                         when char_length(btrim(coalesce(v_shop.name, ''))) >= 5 then btrim(v_shop.name)
                         else 'عنوان المحل' end, 500);

  update public.souqna_user_wallet_accounts
     set balance_egp = balance_egp - v_amount, updated_at = now()
   where id = v_wallet.id;

  insert into public.souqna_shop_verification_requests
    (shop_id, owner_id, full_name, phone, email, address, monthly_price_egp,
     plan_code, whatsapp_phone, charged_amount_egp, request_key, status)
  values
    (p_shop_id, v_owner, v_full_name, v_phone, v_email, v_address, v_amount,
     p_plan_code, p_whatsapp_phone, v_amount, p_request_key, 'pending')
  returning * into v_request;

  insert into public.souqna_user_wallet_transactions
    (wallet_id, owner_id, transaction_type, amount_egp,
     balance_after_egp, reference_code, note, created_by)
  values
    (v_wallet.id, v_owner, 'subscription_charge', -v_amount,
     v_wallet.balance_egp - v_amount,
     'SQV-' || upper(substr(replace(v_request.id::text, '-', ''), 1, 12)),
     case when v_subscription.id is null then 'اشتراك توثيق المحل' else 'تجديد اشتراك توثيق المحل' end, v_owner);

  return jsonb_build_object('request_id', v_request.id, 'status', 'pending',
                            'amount_egp', v_amount, 'balance_after_egp', v_wallet.balance_egp - v_amount,
                            'plan_code', p_plan_code, 'duplicate', false);
end;
$$;

revoke all on function public.souqna_submit_shop_verification(bigint,text,text,uuid) from public, anon;
grant execute on function public.souqna_submit_shop_verification(bigint,text,text,uuid) to authenticated;
revoke all on function public.souqna_apply_shop_verification_review() from public, anon, authenticated;
