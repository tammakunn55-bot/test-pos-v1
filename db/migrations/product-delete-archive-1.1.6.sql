-- SMART-POS migration 1.1.6
-- Safe per-SKU deletion and reversible product deactivation.
-- Apply after migrations through 1.1.5. Existing sales, voids, receipts,
-- returns, purchase lines and stock movements are never deleted.

begin;

-- The return type changes from integer to jsonb, so PostgreSQL requires DROP.
drop function if exists public.delete_skus(uuid[]);

create or replace function public.delete_skus(p_ids uuid[])
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  r record;
  v_user_id uuid;
  v_deleted integer := 0;
  v_skipped jsonb := '[]'::jsonb;
  v_reason text;
begin
  if not public.can_do('STOCK_ADJ') then
    raise exception 'ไม่มีสิทธิ์ลบสินค้า';
  end if;

  select id into v_user_id from public._me();
  if coalesce(cardinality(p_ids), 0) = 0 then
    return jsonb_build_object('deleted', 0, 'skipped', v_skipped);
  end if;

  for r in
    select s.id, s.product_id, s.code
      from public.skus s
     where s.id = any(p_ids)
     order by s.id
     for update
  loop
    v_reason := null;

    if exists (select 1 from public.doc_lines d where d.sku_id = r.id) then
      v_reason := 'มีประวัติเอกสารขาย/ยกเลิก/รับ/คืน';
    elsif exists (select 1 from public.po_lines l where l.sku_id = r.id) then
      v_reason := 'มีประวัติใบสั่งซื้อ';
    elsif exists (
      select 1 from public.stock_moves m
       where m.sku_id = r.id and m.reason <> 'IMPORT'
    ) then
      v_reason := 'มีประวัติปรับสต็อกหรือเคลื่อนไหวที่ไม่ใช่การนำเข้า';
    end if;

    if v_reason is not null then
      v_skipped := v_skipped || jsonb_build_array(
        jsonb_build_object('id', r.id, 'code', r.code, 'reason', v_reason)
      );
      continue;
    end if;

    -- Only IMPORT ledger rows may be removed, and only when no other
    -- document, purchase or stock history references this SKU.
    delete from public.stock_moves where sku_id = r.id and reason = 'IMPORT';
    delete from public.units where sku_id = r.id;
    delete from public.skus where id = r.id;
    v_deleted := v_deleted + 1;

    delete from public.products p
     where p.id = r.product_id
       and not exists (select 1 from public.skus s where s.product_id = p.id);
  end loop;

  insert into public.audit_logs(user_id, action, detail)
  values (
    v_user_id,
    'DELETE_SKUS',
    jsonb_build_object('requested', cardinality(coalesce(p_ids, '{}'::uuid[])), 'deleted', v_deleted, 'skipped', v_skipped)
  );

  return jsonb_build_object('deleted', v_deleted, 'skipped', v_skipped);
end;
$$;

revoke all on function public.delete_skus(uuid[]) from public, anon, authenticated;
grant execute on function public.delete_skus(uuid[]) to authenticated;

create or replace function public.set_skus_active(p_ids uuid[], p_active boolean)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user_id uuid;
  v_updated integer := 0;
begin
  if not public.can_do('STOCK_ADJ') then
    raise exception 'ไม่มีสิทธิ์เปลี่ยนสถานะสินค้า';
  end if;
  if p_active is null then
    raise exception 'ต้องระบุสถานะสินค้า';
  end if;

  select id into v_user_id from public._me();
  update public.skus
     set active = p_active
   where id = any(coalesce(p_ids, '{}'::uuid[]))
     and active is distinct from p_active;
  get diagnostics v_updated = row_count;

  insert into public.audit_logs(user_id, action, detail)
  values (
    v_user_id,
    case when p_active then 'ACTIVATE_SKUS' else 'DEACTIVATE_SKUS' end,
    jsonb_build_object('requested', cardinality(coalesce(p_ids, '{}'::uuid[])), 'updated', v_updated)
  );

  return jsonb_build_object('updated', v_updated, 'active', p_active);
end;
$$;

revoke all on function public.set_skus_active(uuid[], boolean) from public, anon, authenticated;
grant execute on function public.set_skus_active(uuid[], boolean) to authenticated;

-- Include SKU active state in the single catalog request.
create or replace function public.catalog_snapshot()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_user public.app_users;
  v_cost boolean;
begin
  select * into v_user from public._me();
  if v_user.id is null then raise exception 'กรุณาเข้าสู่ระบบก่อนโหลดข้อมูลสินค้า'; end if;
  v_cost := public.can_do('STOCK_ADJ');
  return jsonb_build_object(
    'p', coalesce((select jsonb_agg(jsonb_build_object(
      'id', id, 'code', code, 'name', name, 'image_url', image_url
    ) order by id) from public.products), '[]'::jsonb),
    's', coalesce((select jsonb_agg(jsonb_build_object(
      'id', id, 'product_id', product_id, 'seq', seq, 'code', code,
      'variant', variant, 'barcode', barcode, 'base_unit', base_unit,
      'cost', case when v_cost then cost else null end, 'stock', stock, 'min_stock', min_stock, 'active', active
    ) order by id) from public.skus), '[]'::jsonb),
    'u', coalesce((select jsonb_agg(jsonb_build_object(
      'id', id, 'sku_id', sku_id, 'name', name, 'ratio', ratio,
      'price', price, 'barcode', barcode
    ) order by id) from public.units), '[]'::jsonb),
    'c', coalesce((select jsonb_agg(jsonb_build_object(
      'id', id, 'code', code, 'name', name, 'sort', sort
    ) order by sort, name) from public.categories), '[]'::jsonb),
    'pc', coalesce((select jsonb_agg(jsonb_build_object(
      'product_id', product_id, 'category_id', category_id
    ) order by product_id, category_id) from public.product_categories), '[]'::jsonb),
    'pt', coalesce((select jsonb_agg(jsonb_build_object(
      'id', id, 'code', code, 'name', name, 'kind', kind, 'active', active
    ) order by id) from public.parties), '[]'::jsonb)
  );
end;
$$;

revoke all on function public.catalog_snapshot() from public, anon;
grant execute on function public.catalog_snapshot() to authenticated;


revoke all on function public.catalog_snapshot() from public, anon;
grant execute on function public.catalog_snapshot() to authenticated;

insert into public.settings(key, value)
values ('schema_version', '"1.1.6"'::jsonb)
on conflict (key) do update set value = excluded.value;

notify pgrst, 'reload schema';
commit;
