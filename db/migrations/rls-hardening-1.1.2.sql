-- SMART-POS database patch 1.1.2
-- Purpose: remove anonymous-to-app-user-wide reads caused by read_all USING (true).
-- Scope: single shared shop only. This is NOT multi-tenant isolation; schema 1.1.0 has no shop_id.
-- Prerequisite: schema.sql 1.1.0 and schema-patch-1.1.1.sql.
-- Apply in Supabase SQL Editor after taking a database backup.

begin;

-- Ensure RLS remains enabled on every application table.
alter table public.app_users enable row level security;
alter table public.products enable row level security;
alter table public.skus enable row level security;
alter table public.units enable row level security;
alter table public.categories enable row level security;
alter table public.product_categories enable row level security;
alter table public.parties enable row level security;
alter table public.purchase_orders enable row level security;
alter table public.po_lines enable row level security;
alter table public.docs enable row level security;
alter table public.doc_lines enable row level security;
alter table public.payments enable row level security;
alter table public.stock_moves enable row level security;
alter table public.settings enable row level security;
alter table public.audit_logs enable row level security;

-- Remove the permissive policies from the base schema. Keep the narrower
-- app_users_read_self policy created by schema-patch-1.1.1.sql.
drop policy if exists read_all on public.app_users;
drop policy if exists read_all on public.products;
drop policy if exists read_all on public.skus;
drop policy if exists read_all on public.units;
drop policy if exists read_all on public.categories;
drop policy if exists read_all on public.product_categories;
drop policy if exists read_all on public.parties;
drop policy if exists read_all on public.purchase_orders;
drop policy if exists read_all on public.po_lines;
drop policy if exists read_all on public.docs;
drop policy if exists read_all on public.doc_lines;
drop policy if exists read_all on public.payments;
drop policy if exists read_all on public.stock_moves;
drop policy if exists read_all on public.settings;
drop policy if exists read_all on public.audit_logs;

-- Drop/recreate the application read policy so this migration is repeatable.
drop policy if exists business_active_read on public.products;
drop policy if exists business_active_read on public.skus;
drop policy if exists business_active_read on public.units;
drop policy if exists business_active_read on public.categories;
drop policy if exists business_active_read on public.product_categories;
drop policy if exists business_active_read on public.parties;
drop policy if exists business_active_read on public.purchase_orders;
drop policy if exists business_active_read on public.po_lines;
drop policy if exists business_active_read on public.docs;
drop policy if exists business_active_read on public.doc_lines;
drop policy if exists business_active_read on public.payments;
drop policy if exists business_active_read on public.stock_moves;
drop policy if exists business_active_read on public.settings;

-- A business row is visible only to a currently active app_users account.
-- me() is SECURITY DEFINER and returns NULL when auth.uid() has no active mapping.
create policy business_active_read on public.products
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.skus
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.units
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.categories
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.product_categories
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.parties
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.purchase_orders
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.po_lines
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.docs
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.doc_lines
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.payments
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.stock_moves
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.settings
  for select to authenticated using (public.me() is not null);

-- User records: an active user can read only their own mapping row.
-- Keep this narrower than manager access; staff administration remains via set_staff().
drop policy if exists app_users_read_self on public.app_users;
create policy app_users_read_self on public.app_users
  for select to authenticated
  using (auth_id = auth.uid() and active = true);

-- Audit history is restricted to active OWNER/MANAGER accounts.
drop policy if exists read_mgr on public.audit_logs;
drop policy if exists audit_logs_manager_read on public.audit_logs;
create policy audit_logs_manager_read on public.audit_logs
  for select to authenticated using (public.is_manager());

-- Preserve existing write authorization for catalog/party maintenance.
-- can_do() itself returns false when there is no active app_users mapping.
drop policy if exists write_mgr on public.products;
drop policy if exists write_mgr on public.skus;
drop policy if exists write_mgr on public.units;
drop policy if exists write_mgr on public.categories;
drop policy if exists write_mgr on public.product_categories;
drop policy if exists write_mgr on public.parties;
create policy write_mgr on public.products for all to authenticated
  using (public.can_do('STOCK_ADJ')) with check (public.can_do('STOCK_ADJ'));
create policy write_mgr on public.skus for all to authenticated
  using (public.can_do('STOCK_ADJ')) with check (public.can_do('STOCK_ADJ'));
create policy write_mgr on public.units for all to authenticated
  using (public.can_do('STOCK_ADJ')) with check (public.can_do('STOCK_ADJ'));
create policy write_mgr on public.categories for all to authenticated
  using (public.can_do('STOCK_ADJ')) with check (public.can_do('STOCK_ADJ'));
create policy write_mgr on public.product_categories for all to authenticated
  using (public.can_do('STOCK_ADJ')) with check (public.can_do('STOCK_ADJ'));
create policy write_mgr on public.parties for all to authenticated
  using (public.can_do('STOCK_ADJ')) with check (public.can_do('STOCK_ADJ'));

-- Retain the explicit staff insert path for parties, matching the original schema.
drop policy if exists parties_staff_insert on public.parties;
create policy parties_staff_insert on public.parties
  for insert to authenticated with check (public.is_staff());

-- Transaction tables remain RPC-write-only under the grants in schema.sql.
-- Do not add direct INSERT/UPDATE/DELETE policies to purchase_orders,
-- po_lines, docs, doc_lines, payments, stock_moves, or settings.

insert into public.settings(key, value)
values ('rls_policy_version', '"1.1.2"'::jsonb)
on conflict (key) do update set value = excluded.value;

commit;
notify pgrst, 'reload schema';
