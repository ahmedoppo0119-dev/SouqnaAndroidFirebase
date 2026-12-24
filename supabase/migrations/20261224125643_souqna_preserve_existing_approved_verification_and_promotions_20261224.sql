-- Preserve existing approved records while introducing review states.
update public.ad_promotions
set review_status='approved', reviewed_at=coalesce(reviewed_at,created_at)
where payment_status='paid' and review_status='pending' and request_key is null;

insert into public.souqna_shop_verification_subscriptions
  (shop_id,owner_id,plan_code,whatsapp_phone,status,starts_at,ends_at,last_request_id,created_at,updated_at)
select distinct on (r.shop_id)
  r.shop_id,r.owner_id,coalesce(r.plan_code,'verified'),r.whatsapp_phone,'active',
  coalesce(r.subscription_started_at,r.created_at),r.subscription_expires_at,r.id,now(),now()
from public.souqna_shop_verification_requests r
where r.status='approved'
  and r.subscription_expires_at>now()
order by r.shop_id,r.subscription_expires_at desc
on conflict (shop_id) do update set
  owner_id=excluded.owner_id,plan_code=excluded.plan_code,whatsapp_phone=excluded.whatsapp_phone,
  status='active',starts_at=excluded.starts_at,ends_at=excluded.ends_at,
  last_request_id=excluded.last_request_id,updated_at=now();
