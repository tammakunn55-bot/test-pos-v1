-- SMART-POS DB patch 1.2.1
-- จัดกลุ่มสินค้าตามชื่อ: รวมสินค้าที่ชื่อเดียวกัน (ต่างกันที่ขนาด/ยี่ห้อต่อท้ายชื่อ) เป็นกลุ่มเดียว
-- แผนคำนวณในแอป (src/features/products/product-regroup.js) ส่งเป็น jsonb:
--   [{ "target": uuid กลุ่มปลายทาง, "name": ชื่อกลุ่มใหม่, "ids": [uuid SKU ที่ย้ายเข้า] }, ...]
-- ทำในธุรกรรมเดียว: เปลี่ยนชื่อกลุ่ม, ย้าย SKU (รหัสต่อท้ายรหัสกลุ่มปลายทาง), ย้ายรูป/หมวดหมู่จากกลุ่มต้นทางถ้าปลายทางยังไม่มี,
-- ลบกลุ่มต้นทางที่ว่างแล้ว ไม่แตะบิล สต็อก ประวัติ หรือ UUID ของ SKU รันซ้ำได้

begin;

create or replace function public.regroup_skus(p_plan jsonb)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  it jsonb; v_target uuid; v_name text; v_ids uuid[]; v_from uuid[]; v_src uuid[] := '{}';
  v_moved integer := 0; v_renamed integer := 0; v_removed integer := 0; n integer; v_items integer := 0;
begin
  if not public.can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์จัดกลุ่มสินค้า'; end if;
  if p_plan is null or jsonb_typeof(p_plan) <> 'array' then raise exception 'แผนจัดกลุ่มไม่ถูกต้อง'; end if;
  if jsonb_array_length(p_plan) > 200 then raise exception 'จัดกลุ่มครั้งละไม่เกิน 200 รายการ'; end if;
  perform pg_advisory_xact_lock(hashtext('smart_pos_regroup_skus'));

  for it in select value from jsonb_array_elements(p_plan) loop
    v_target := (it->>'target')::uuid;
    v_name := btrim(coalesce(it->>'name', ''));
    if v_name = '' then raise exception 'ชื่อกลุ่มว่าง'; end if;
    perform 1 from public.products where id = v_target for update;
    if not found then raise exception 'ไม่พบกลุ่มปลายทาง'; end if;

    select coalesce(array_agg(x::uuid), '{}') into v_ids
      from jsonb_array_elements_text(coalesce(it->'ids', '[]'::jsonb)) x;
    select coalesce(array_agg(distinct product_id), '{}') into v_from
      from public.skus where id = any(v_ids) and product_id <> v_target;

    -- ปลายทางยังไม่มีรูป → ใช้รูปของกลุ่มต้นทางกลุ่มแรก; หมวดหมู่ของต้นทางเพิ่มให้ปลายทาง
    update public.products
       set image_url = coalesce((select p.image_url from public.products p
                                  where p.id = any(v_from) and coalesce(p.image_url, '') <> ''
                                  order by p.code limit 1), image_url)
     where id = v_target and coalesce(image_url, '') = '';
    insert into public.product_categories(product_id, category_id)
      select distinct v_target, pc.category_id from public.product_categories pc
       where pc.product_id = any(v_from)
         and not exists (select 1 from public.product_categories x
                          where x.product_id = v_target and x.category_id = pc.category_id);

    update public.products set name = v_name where id = v_target and name is distinct from v_name;
    get diagnostics n = row_count; v_renamed := v_renamed + n;
    if cardinality(v_ids) > 0 then v_moved := v_moved + public.move_skus(v_ids, v_target); end if;
    v_src := v_src || v_from;
    v_items := v_items + 1;
  end loop;

  delete from public.products p
   where p.id = any(v_src) and not exists (select 1 from public.skus s where s.product_id = p.id);
  get diagnostics v_removed = row_count;

  insert into public.audit_logs(user_id, action, detail)
    select id, 'REGROUP_SKUS', jsonb_build_object('items', v_items, 'moved', v_moved, 'renamed', v_renamed, 'groups_removed', v_removed)
      from public._me();
  return jsonb_build_object('items', v_items, 'moved', v_moved, 'renamed', v_renamed, 'groups_removed', v_removed);
end;
$$;
revoke all on function public.regroup_skus(jsonb) from public, anon;
grant execute on function public.regroup_skus(jsonb) to authenticated;

insert into public.settings(key, value)
values ('schema_version', '"1.2.1"'::jsonb)
on conflict (key) do update set value = excluded.value;

notify pgrst, 'reload schema';
commit;
