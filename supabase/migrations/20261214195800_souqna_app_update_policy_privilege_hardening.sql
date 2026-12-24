-- Remove inherited default CRUD grants from the update policy table.
-- The client only needs anonymous SELECT; only authenticated admins may UPDATE via RLS.
revoke all on table public.souqna_app_update_policy from anon, authenticated, service_role;
grant select on table public.souqna_app_update_policy to anon, authenticated;
grant update on table public.souqna_app_update_policy to authenticated;
