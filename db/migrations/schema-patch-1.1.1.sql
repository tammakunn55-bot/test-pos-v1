-- ============================================================================
-- SMART-POS database patch 1.1.1
-- Apply AFTER schema(1).sql (schema 1.1.0). Do not run the base schema again.
-- ============================================================================

begin;

-- Restrict app_users reads to the currently authenticated user's own row.
drop policy if exists read_all on public.app_users;
drop policy if exists app_users_read_self on public.app_users;
create policy app_users_read_self
  on public.app_users for select to authenticated
  using (auth_id = auth.uid());

-- Assign a human-supplied SKU code after upsert_product_item creates/finds it.
create or replace function public.set_sku_code(p_sku_id uuid, p_sku_code text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_code text := nullif(trim(p_sku_code), '');
  v_sku public.skus;
begin
  if not public.can_do('STOCK_ADJ') then
    raise exception 'ไม่มีสิทธิ์แก้ไขรหัสสินค้า';
  end if;
  if p_sku_id is null or v_code is null then
    raise exception 'ต้องระบุสินค้าและรหัสสินค้า';
  end if;
  if length(v_code) > 64 then
    raise exception 'รหัสสินค้าต้องไม่เกิน 64 ตัวอักษร';
  end if;
  if exists (select 1 from public.skus
              where lower(code) = lower(v_code) and id <> p_sku_id) then
    raise exception 'รหัสสินค้านี้ถูกใช้แล้ว: %', v_code;
  end if;

  update public.skus set code = v_code
   where id = p_sku_id
   returning * into v_sku;
  if v_sku.id is null then raise exception 'ไม่พบสินค้า'; end if;

  return jsonb_build_object('id', v_sku.id, 'code', v_sku.code);
end;
$$;

-- Delete SKUs only when no document/PO references exist and all stock
-- movements are IMPORT entries. A single RPC keeps the deletion atomic.
create or replace function public.delete_skus(p_ids uuid[])
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  r record;
  v_deleted integer := 0;
begin
  if not public.can_do('STOCK_ADJ') then
    raise exception 'ไม่มีสิทธิ์ลบสินค้า';
  end if;
  if coalesce(cardinality(p_ids), 0) = 0 then return 0; end if;

  for r in
    select s.id, s.product_id
      from public.skus s
     where s.id = any(p_ids)
     order by s.id
     for update
  loop
    if exists (select 1 from public.doc_lines where sku_id = r.id) then
      raise exception 'ลบสินค้าไม่ได้: มีประวัติเอกสารขาย/รับ/คืน';
    end if;
    if exists (select 1 from public.po_lines where sku_id = r.id) then
      raise exception 'ลบสินค้าไม่ได้: มีประวัติใบสั่งซื้อ';
    end if;
    if exists (select 1 from public.stock_moves
                where sku_id = r.id and reason <> 'IMPORT') then
      raise exception 'ลบสินค้าไม่ได้: มีประวัติปรับสต็อกหรือเคลื่อนไหวที่ไม่ใช่การนำเข้า';
    end if;

    delete from public.stock_moves where sku_id = r.id and reason = 'IMPORT';
    delete from public.units where sku_id = r.id;
    delete from public.skus where id = r.id;
    v_deleted := v_deleted + 1;

    delete from public.products p
     where p.id = r.product_id
       and not exists (select 1 from public.skus s where s.product_id = p.id);
  end loop;
  return v_deleted;
end;
$$;

revoke all on function public.set_sku_code(uuid, text) from public, anon, authenticated;
revoke all on function public.delete_skus(uuid[]) from public, anon, authenticated;
grant execute on function public.set_sku_code(uuid, text) to authenticated;
grant execute on function public.delete_skus(uuid[]) to authenticated;

insert into public.settings(key, value)
values ('schema_version', '"1.1.1"'::jsonb)
on conflict (key) do update set value = excluded.value;

commit;
notify pgrst, 'reload schema';
