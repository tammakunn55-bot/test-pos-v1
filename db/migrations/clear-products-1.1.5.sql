-- ============================================================================
-- SMART-POS database migration 1.1.5 · ล้างสินค้าทั้งหมด (clear_all_products)
-- ใช้หลัง schema 1.1.0 และ patch 1.1.1 · รันซ้ำได้ (create or replace)
--
-- กติกา (บังคับที่ฐานข้อมูล ไม่ใช่แค่หน้าจอ):
--   * เฉพาะ OWNER เท่านั้น และต้องส่งข้อความยืนยัน 'ล้างสินค้าทั้งหมด' ให้ตรงเป๊ะ
--   * ลบเฉพาะสินค้าที่ "ไม่มีประวัติ" (ไม่อยู่ในบิล/ใบรับ/ใบสั่งซื้อ และไม่มี
--     การเคลื่อนไหวสต็อกอื่นนอกจากการนำเข้า) เพื่อรักษาประวัติบิลและบัญชีสต็อก
--   * ทำทีละชุด (p_batch) เพื่อไม่ให้ติด timeout; แอปเรียกซ้ำจนกว่า remaining = 0
--   * ไม่แตะหมวดหมู่ ลูกค้า/ผู้ขาย บิล หรือการตั้งค่า; บันทึก audit_logs ทุกชุด
-- ============================================================================
begin;

create or replace function public.clear_all_products(p_confirm text, p_batch integer default 1000)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  u           public.app_users;
  v_batch     integer := least(greatest(coalesce(p_batch, 1000), 1), 5000);
  v_ids       uuid[];
  v_deleted   integer := 0;
  v_remaining integer;
  v_kept      integer;
begin
  select * into u from public._me();
  if u.id is null or u.role <> 'OWNER' then
    raise exception 'เฉพาะเจ้าของเท่านั้น';
  end if;
  if p_confirm is distinct from 'ล้างสินค้าทั้งหมด' then
    raise exception 'ข้อความยืนยันไม่ถูกต้อง';
  end if;

  select coalesce(array_agg(x.id), '{}'::uuid[]) into v_ids
    from (
      select s.id
        from public.skus s
       where not exists (select 1 from public.doc_lines d where d.sku_id = s.id)
         and not exists (select 1 from public.po_lines  l where l.sku_id = s.id)
         and not exists (select 1 from public.stock_moves m where m.sku_id = s.id and m.reason <> 'IMPORT')
       order by s.id
       limit v_batch
         for update of s
    ) x;

  if coalesce(cardinality(v_ids), 0) > 0 then
    delete from public.stock_moves where sku_id = any(v_ids);   -- เหลือเฉพาะ IMPORT ตามเงื่อนไขข้างบน
    delete from public.units       where sku_id = any(v_ids);
    delete from public.skus        where id     = any(v_ids);
    get diagnostics v_deleted = row_count;
    delete from public.products p
     where not exists (select 1 from public.skus s where s.product_id = p.id);
  end if;

  select count(*) into v_remaining
    from public.skus s
   where not exists (select 1 from public.doc_lines d where d.sku_id = s.id)
     and not exists (select 1 from public.po_lines  l where l.sku_id = s.id)
     and not exists (select 1 from public.stock_moves m where m.sku_id = s.id and m.reason <> 'IMPORT');
  select count(*) into v_kept from public.skus;
  v_kept := v_kept - v_remaining;

  insert into public.audit_logs(user_id, action, detail)
  values (u.id, 'CLEAR_PRODUCTS',
          jsonb_build_object('deleted', v_deleted, 'remaining', v_remaining, 'kept_with_history', v_kept));

  return jsonb_build_object('deleted', v_deleted, 'remaining', v_remaining, 'kept', v_kept);
end;
$$;

revoke all on function public.clear_all_products(text, integer) from public, anon, authenticated;
grant execute on function public.clear_all_products(text, integer) to authenticated;

commit;
notify pgrst, 'reload schema';
