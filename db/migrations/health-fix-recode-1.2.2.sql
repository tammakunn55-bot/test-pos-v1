-- SMART-POS DB patch 1.2.2
--  1) fill_missing_cost_price: เติมต้นทุน/ราคาขายที่เป็น 0 ตามแผนที่แอปคำนวณ (ทุน = 80% ของราคาขาย, ราคาขาย = ทุน + 30%)
--     ฐานข้อมูลเขียนเฉพาะช่องที่ "ยังเป็น 0 อยู่จริง" ณ ตอนบันทึก จึงไม่ทับค่าที่มีคนกรอกไปแล้ว
--  2) recode_alphabetical: เรียงกลุ่มสินค้าตามลำดับที่แอปส่งมา (ตัวอักษร ก-ฮ / A-Z) แล้วรันรหัสกลุ่มใหม่ G0001...
--     และรหัสสินค้าใหม่ = รหัสกลุ่ม + ลำดับขนาด 2 หลัก ไม่แตะ UUID บาร์โค้ด สต็อก บิล หรือประวัติ
-- รันซ้ำได้

begin;

create or replace function public.fill_missing_cost_price(p_plan jsonb)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  it jsonb; u jsonb; v_sku uuid; c numeric; pr numeric; n integer;
  v_cost integer := 0; v_price integer := 0; v_items integer := 0;
begin
  if not public.can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์แก้ต้นทุน/ราคา'; end if;
  if p_plan is null or jsonb_typeof(p_plan) <> 'array' then raise exception 'แผนไม่ถูกต้อง'; end if;
  if jsonb_array_length(p_plan) > 500 then raise exception 'เติมครั้งละไม่เกิน 500 รายการ'; end if;
  perform pg_advisory_xact_lock(hashtext('smart_pos_fill_cost_price'));

  for it in select value from jsonb_array_elements(p_plan) loop
    v_sku := (it->>'sku')::uuid;
    c := nullif(it->>'cost', '')::numeric;
    if c is not null and c > 0 then
      update public.skus set cost = round(c, 4) where id = v_sku and cost <= 0;
      get diagnostics n = row_count; v_cost := v_cost + n;
    end if;
    for u in select value from jsonb_array_elements(coalesce(it->'units', '[]'::jsonb)) loop
      pr := nullif(u->>'price', '')::numeric;
      if pr is not null and pr > 0 then
        update public.units set price = round(pr, 4)
         where id = (u->>'id')::uuid and sku_id = v_sku and price <= 0;
        get diagnostics n = row_count; v_price := v_price + n;
      end if;
    end loop;
    v_items := v_items + 1;
  end loop;

  insert into public.audit_logs(user_id, action, detail)
    select id, 'FILL_COST_PRICE', jsonb_build_object('items', v_items, 'cost_filled', v_cost, 'prices_filled', v_price,
      'rule', 'cost=80% of price; price=cost+30%') from public._me();
  return jsonb_build_object('items', v_items, 'cost_filled', v_cost, 'prices_filled', v_price);
end;
$$;
revoke all on function public.fill_missing_cost_price(jsonb) from public, anon;
grant execute on function public.fill_missing_cost_price(jsonb) to authenticated;

create or replace function public.recode_alphabetical(p_order uuid[], p_confirm text)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_groups integer; v_skus integer; v_w integer; v_uid uuid;
begin
  if not public.can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์จัดการรหัสสินค้า'; end if;
  if p_confirm is distinct from 'ยืนยันเรียงตามตัวอักษรและสร้างรหัสใหม่' then raise exception 'คำยืนยันไม่ถูกต้อง'; end if;
  if p_order is null or cardinality(p_order) = 0 then raise exception 'ไม่มีลำดับกลุ่มสินค้า'; end if;
  perform pg_advisory_xact_lock(hashtext('smart_pos_recode_skus'));
  perform 1 from public.products order by id for update;
  perform 1 from public.skus order by id for update;

  select count(*) into v_groups from public.products;
  -- ลำดับที่ส่งมาต้องเป็นกลุ่มสินค้าทั้งหมดที่มีอยู่จริง ไม่ซ้ำ ไม่ขาด (ถ้ามีคนเพิ่ม/ลบกลุ่มระหว่างนั้นให้โหลดใหม่)
  if cardinality(p_order) <> v_groups
     or (select count(distinct x) from unnest(p_order) x) <> v_groups
     or exists (select 1 from unnest(p_order) x where not exists (select 1 from public.products p where p.id = x))
  then raise exception 'รายการกลุ่มสินค้าเปลี่ยนไปหลังเปิดหน้านี้ กรุณาโหลดใหม่แล้วทำซ้ำ'; end if;

  v_w := greatest(4, length(v_groups::text));
  -- ย้ายรหัสเดิมออกก่อนเพื่อไม่ให้ชน unique ระหว่างสลับ
  update public.products set code = '~G~' || id::text;
  update public.products p set code = 'G' || lpad(o.ord::text, v_w, '0')
    from unnest(p_order) with ordinality as o(id, ord) where p.id = o.id;
  update public.skus set code = '~RECODE~' || id::text;
  update public.skus s set code = r.new_code, seq = r.group_no
    from public._sku_recode_rows('GROUP') r where r.id = s.id;
  get diagnostics v_skus = row_count;
  -- กลุ่มใหม่ที่เพิ่มทีหลังต้องต่อจาก G<จำนวนกลุ่ม>
  perform setval('public.group_seq', v_groups, true);

  select id into v_uid from public.app_users where auth_id = auth.uid() and active;
  insert into public.audit_logs(user_id, action, detail)
  values (v_uid, 'RECODE_ALPHABETICAL', jsonb_build_object('groups', v_groups, 'skus', v_skus,
    'preserved', 'SKU UUID, barcodes, stock, document history and stock movement history'));
  return jsonb_build_object('groups', v_groups, 'skus', v_skus);
end;
$$;
revoke all on function public.recode_alphabetical(uuid[], text) from public, anon;
grant execute on function public.recode_alphabetical(uuid[], text) to authenticated;

insert into public.settings(key, value)
values ('schema_version', '"1.2.2"'::jsonb)
on conflict (key) do update set value = excluded.value;

notify pgrst, 'reload schema';
commit;
