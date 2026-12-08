-- Run after rls-hardening-1.1.2.sql. Raises an exception if expected protections are absent.
do $$
declare
  t text;
  v_missing text[] := array[]::text[];
  v_business text[] := array[
    'products','skus','units','categories','product_categories','parties',
    'purchase_orders','po_lines','docs','doc_lines','payments','stock_moves','settings'
  ];
begin
  foreach t in array array[
    'app_users','products','skus','units','categories','product_categories','parties',
    'purchase_orders','po_lines','docs','doc_lines','payments','stock_moves','settings','audit_logs'
  ] loop
    if not coalesce((select c.relrowsecurity from pg_class c
                      join pg_namespace n on n.oid = c.relnamespace
                     where n.nspname = 'public' and c.relname = t), false) then
      v_missing := array_append(v_missing, 'RLS disabled: ' || t);
    end if;
    if exists (select 1 from pg_policies p
                where p.schemaname = 'public' and p.tablename = t and p.policyname = 'read_all') then
      v_missing := array_append(v_missing, 'permissive read_all remains: ' || t);
    end if;
  end loop;

  foreach t in array v_business loop
    if not exists (select 1 from pg_policies p where p.schemaname = 'public'
                    and p.tablename = t and p.policyname = 'business_active_read'
                    and p.cmd = 'SELECT') then
      v_missing := array_append(v_missing, 'missing active-user SELECT policy: ' || t);
    end if;
  end loop;

  if not exists (select 1 from pg_policies where schemaname='public' and tablename='app_users'
                  and policyname='app_users_read_self' and cmd='SELECT') then
    v_missing := array_append(v_missing, 'missing app_users self-read policy');
  end if;
  if not exists (select 1 from pg_policies where schemaname='public' and tablename='audit_logs'
                  and policyname='audit_logs_manager_read' and cmd='SELECT') then
    v_missing := array_append(v_missing, 'missing audit manager-read policy');
  end if;
  if not exists (select 1 from pg_policies where schemaname='public' and tablename='parties'
                  and policyname='parties_staff_insert' and cmd='INSERT') then
    v_missing := array_append(v_missing, 'missing parties staff-insert policy');
  end if;

  if cardinality(v_missing) > 0 then
    raise exception 'RLS hardening checks failed: %', array_to_string(v_missing, '; ');
  end if;
  raise notice 'RLS hardening checks passed for 16 application tables.';
end $$;
