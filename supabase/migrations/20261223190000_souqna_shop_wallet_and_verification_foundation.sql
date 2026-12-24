-- Souqna Barq: verification request records only.
-- Payments use the existing single per-user wallet; no shop wallet is created.

create table if not exists public.souqna_shop_verification_requests (
  id uuid primary key default gen_random_uuid(),
  shop_id bigint not null references public.shops(id) on delete restrict,
  owner_id uuid not null references auth.users(id) on delete restrict,
  full_name text not null check (char_length(btrim(full_name)) between 2 and 120),
  phone text not null check (char_length(btrim(phone)) between 7 and 30),
  email text not null check (char_length(btrim(email)) between 5 and 254),
  address text not null check (char_length(btrim(address)) between 5 and 500),
  monthly_price_egp numeric(12,2) not null default 100 check (monthly_price_egp >= 100),
  status text not null default 'pending' check (status in ('pending','approved','rejected','expired','cancelled')),
  admin_note text,
  reviewed_by uuid references auth.users(id) on delete set null,
  reviewed_at timestamptz,
  created_at timestamptz not null default now()
);

create index if not exists souqna_shop_verification_requests_owner_created_idx
  on public.souqna_shop_verification_requests (owner_id, created_at desc);

alter table public.souqna_shop_verification_requests enable row level security;
revoke all on table public.souqna_shop_verification_requests from anon, authenticated;
grant select on public.souqna_shop_verification_requests to authenticated;

create policy "shop owners read their verification requests"
on public.souqna_shop_verification_requests for select to authenticated
using (owner_id = (select auth.uid()));

create policy "souqna admins manage shop verification requests"
on public.souqna_shop_verification_requests for all to authenticated
using (public.souqna_is_admin())
with check (public.souqna_is_admin());
