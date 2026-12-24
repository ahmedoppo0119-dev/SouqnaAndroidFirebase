-- Souqna Barq: additive foundation for shop wallets, manual top-ups and verification requests.
-- This migration intentionally does not alter existing tables, rows, functions or policies.
-- It does not activate subscriptions, deduct wallet funds, or approve top-ups/verifications.

create table if not exists public.souqna_shop_wallet_accounts (
  id uuid primary key default gen_random_uuid(),
  shop_id bigint not null unique references public.shops(id) on delete restrict,
  owner_id uuid not null references auth.users(id) on delete restrict,
  balance_egp numeric(12,2) not null default 0 check (balance_egp >= 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.souqna_shop_wallet_transactions (
  id uuid primary key default gen_random_uuid(),
  wallet_id uuid not null references public.souqna_shop_wallet_accounts(id) on delete restrict,
  shop_id bigint not null references public.shops(id) on delete restrict,
  owner_id uuid not null references auth.users(id) on delete restrict,
  transaction_type text not null check (transaction_type in ('manual_topup','subscription_charge','refund','adjustment')),
  amount_egp numeric(12,2) not null check (amount_egp <> 0),
  balance_after_egp numeric(12,2) not null check (balance_after_egp >= 0),
  reference_code text unique,
  note text,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);

create table if not exists public.souqna_shop_wallet_topup_requests (
  id uuid primary key default gen_random_uuid(),
  shop_id bigint not null references public.shops(id) on delete restrict,
  owner_id uuid not null references auth.users(id) on delete restrict,
  amount_egp numeric(12,2) not null check (amount_egp between 100 and 10000),
  payment_method text not null check (payment_method in ('mobile_wallet','card')),
  reference_code text not null unique,
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  customer_note text,
  admin_note text,
  reviewed_by uuid references auth.users(id) on delete set null,
  reviewed_at timestamptz,
  created_at timestamptz not null default now()
);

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

create index if not exists souqna_shop_wallet_transactions_shop_created_idx
  on public.souqna_shop_wallet_transactions (shop_id, created_at desc);
create index if not exists souqna_shop_wallet_topup_requests_owner_created_idx
  on public.souqna_shop_wallet_topup_requests (owner_id, created_at desc);
create index if not exists souqna_shop_verification_requests_owner_created_idx
  on public.souqna_shop_verification_requests (owner_id, created_at desc);

alter table public.souqna_shop_wallet_accounts enable row level security;
alter table public.souqna_shop_wallet_transactions enable row level security;
alter table public.souqna_shop_wallet_topup_requests enable row level security;
alter table public.souqna_shop_verification_requests enable row level security;

revoke all on table public.souqna_shop_wallet_accounts from anon, authenticated;
revoke all on table public.souqna_shop_wallet_transactions from anon, authenticated;
revoke all on table public.souqna_shop_wallet_topup_requests from anon, authenticated;
revoke all on table public.souqna_shop_verification_requests from anon, authenticated;

grant select on public.souqna_shop_wallet_accounts to authenticated;
grant select on public.souqna_shop_wallet_transactions to authenticated;
grant select, insert on public.souqna_shop_wallet_topup_requests to authenticated;
grant select, insert on public.souqna_shop_verification_requests to authenticated;

create policy "shop owners read their wallet accounts"
on public.souqna_shop_wallet_accounts for select to authenticated
using (owner_id = (select auth.uid()));

create policy "shop owners read their wallet transactions"
on public.souqna_shop_wallet_transactions for select to authenticated
using (owner_id = (select auth.uid()));

create policy "shop owners read their topup requests"
on public.souqna_shop_wallet_topup_requests for select to authenticated
using (owner_id = (select auth.uid()));

create policy "shop owners submit their topup requests"
on public.souqna_shop_wallet_topup_requests for insert to authenticated
with check (
  owner_id = (select auth.uid())
  and exists (
    select 1 from public.shops s
    where s.id = shop_id and s.owner_id = (select auth.uid())
  )
);

create policy "shop owners read their verification requests"
on public.souqna_shop_verification_requests for select to authenticated
using (owner_id = (select auth.uid()));

create policy "shop owners submit their verification requests"
on public.souqna_shop_verification_requests for insert to authenticated
with check (
  owner_id = (select auth.uid())
  and exists (
    select 1 from public.shops s
    where s.id = shop_id and s.owner_id = (select auth.uid())
  )
);

create policy "souqna admins manage shop wallet accounts"
on public.souqna_shop_wallet_accounts for all to authenticated
using (public.souqna_is_admin())
with check (public.souqna_is_admin());

create policy "souqna admins manage shop wallet transactions"
on public.souqna_shop_wallet_transactions for all to authenticated
using (public.souqna_is_admin())
with check (public.souqna_is_admin());

create policy "souqna admins manage shop topup requests"
on public.souqna_shop_wallet_topup_requests for all to authenticated
using (public.souqna_is_admin())
with check (public.souqna_is_admin());

create policy "souqna admins manage shop verification requests"
on public.souqna_shop_verification_requests for all to authenticated
using (public.souqna_is_admin())
with check (public.souqna_is_admin());
