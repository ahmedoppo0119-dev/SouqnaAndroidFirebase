-- Central forced-update policy for Souqna Barq customer app.
-- Public clients may read this single row; only authenticated Souqna admins may update it.
create table public.souqna_app_update_policy (
  id smallint primary key default 1 check (id = 1),
  minimum_version_code integer not null default 0 check (minimum_version_code >= 0),
  latest_version_code integer not null default 120 check (latest_version_code >= minimum_version_code),
  force_update boolean not null default false,
  store_url text not null default 'https://play.google.com/store/apps/details?id=com.souqna.barq',
  message_ar text not null default 'يتوفر تحديث جديد لتطبيق سوقنا برق. يرجى تحديث التطبيق للمتابعة.',
  updated_at timestamptz not null default now(),
  updated_by uuid null references auth.users(id) on delete set null
);

insert into public.souqna_app_update_policy
  (id, minimum_version_code, latest_version_code, force_update, store_url, message_ar)
values
  (1, 0, 120, false, 'https://play.google.com/store/apps/details?id=com.souqna.barq',
   'يتوفر تحديث جديد لتطبيق سوقنا برق. يرجى تحديث التطبيق للمتابعة.')
on conflict (id) do nothing;

alter table public.souqna_app_update_policy enable row level security;
grant select on public.souqna_app_update_policy to anon, authenticated;
grant update on public.souqna_app_update_policy to authenticated;

create policy "souqna update policy is publicly readable"
on public.souqna_app_update_policy for select to anon, authenticated
using (true);

create policy "only souqna admins can update app update policy"
on public.souqna_app_update_policy for update to authenticated
using (public.souqna_is_admin())
with check (public.souqna_is_admin());

[executed on device: DESKTOP-BO08V50 (5ccbffaf-85b9-45de-9491-46d21014ba85)]