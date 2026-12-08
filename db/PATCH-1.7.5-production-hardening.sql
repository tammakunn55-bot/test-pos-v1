-- SMART-POS 1.7.5: ป้องกันข้อมูลเสียจากการบันทึกสินค้า/หน่วยขายและหมวดหมู่ (รันครั้งเดียวกับฐานข้อมูลเดิม)
begin;

alter table public.categories
  add column if not exists parent_id uuid references public.categories(id) on delete set null;
create index if not exists categories_parent_sort_idx
  on public.categories(parent_id, sort, name);

create or replace function public.validate_category_parent() returns trigger
language plpgsql set search_path = public, pg_temp as $$
begin
  if new.parent_id is not null then
    if new.parent_id = new.id then raise exception 'หมวดหมู่ไม่สามารถเป็นหมวดแม่ของตัวเองได้'; end if;
    -- Lock the parent row so concurrent edits cannot turn a root into a child
    -- while another transaction is attaching a child to it.
    perform 1 from public.categories p
      where p.id = new.parent_id and p.parent_id is null
      for update;
    if not found then
      raise exception 'เลือกหมวดหมู่หลักที่ถูกต้อง (รองรับเพียง 2 ระดับ)';
    end if;
  end if;
  if new.parent_id is not null and exists (select 1 from public.categories c where c.parent_id = new.id) then
    raise exception 'หมวดหมู่ที่มีหมวดย่อยอยู่แล้ว ไม่สามารถย้ายไปเป็นหมวดย่อยได้';
  end if;
  return new;
end; $$;

drop trigger if exists categories_validate_parent on public.categories;
create trigger categories_validate_parent before insert or update of parent_id on public.categories
for each row execute function public.validate_category_parent();

create or replace function public.catalog_snapshot()
returns jsonb language sql stable security invoker
set search_path = public, pg_temp as $$
  select jsonb_build_object(
    'p', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name, 'image_url', image_url) order by id) from public.products), '[]'::jsonb),
    's', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'product_id', product_id, 'seq', seq, 'code', code, 'variant', variant, 'barcode', barcode, 'base_unit', base_unit, 'cost', cost, 'stock', stock, 'min_stock', min_stock, 'active', active) order by id) from public.skus), '[]'::jsonb),
    'u', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'sku_id', sku_id, 'name', name, 'ratio', ratio, 'price', price, 'barcode', barcode) order by id) from public.units), '[]'::jsonb),
    'c', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name, 'sort', sort, 'parent_id', parent_id) order by sort, name) from public.categories), '[]'::jsonb),
    'pc', coalesce((select jsonb_agg(jsonb_build_object('product_id', product_id, 'category_id', category_id) order by product_id, category_id) from public.product_categories), '[]'::jsonb),
    'pt', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'code', code, 'name', name, 'kind', kind, 'active', active) order by id) from public.parties), '[]'::jsonb)
  );
$$;

revoke all on function public.catalog_snapshot() from public, anon;
grant execute on function public.catalog_snapshot() to authenticated;



-- Atomic product editor: product, SKU, units and category links commit together.
create or replace function public.save_product_editor(
  p_sku uuid,
  p_name text,
  p_variant text,
  p_barcode text,
  p_base_unit text,
  p_cost numeric,
  p_min_stock numeric,
  p_active boolean,
  p_units jsonb,
  p_categories uuid[]
) returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  u public.app_users;
  sk public.skus;
  v_item jsonb;
  v_unit_id uuid;
  v_unit_name text;
  v_ratio numeric;
  v_price numeric;
  v_keep uuid[] := '{}'::uuid[];
  v_remove uuid[] := '{}'::uuid[];
  v_count integer := 0;
begin
  select * into u from public._me();
  if u.id is null or not public.can_do('STOCK_ADJ') then
    raise exception 'ไม่มีสิทธิ์แก้ไขสินค้า';
  end if;

  select * into sk from public.skus where id = p_sku for update;
  if sk.id is null then raise exception 'ไม่พบสินค้า'; end if;
  perform 1 from public.products where id = sk.product_id for update;

  if nullif(btrim(coalesce(p_name, '')), '') is null then raise exception 'ชื่อกลุ่มสินค้าต้องไม่ว่าง'; end if;
  if nullif(btrim(coalesce(p_base_unit, '')), '') is null then raise exception 'กรุณาระบุหน่วยฐาน'; end if;
  if p_cost is null or p_cost < 0 then raise exception 'ต้นทุนต้องไม่ติดลบ'; end if;
  if p_min_stock is null or p_min_stock < 0 then raise exception 'สต็อกขั้นต่ำต้องไม่ติดลบ'; end if;
  if p_units is null or jsonb_typeof(p_units) <> 'array' or jsonb_array_length(p_units) = 0 then
    raise exception 'ต้องมีหน่วยขายอย่างน้อย 1 หน่วย';
  end if;
  if p_units->0->>'name' is null or btrim(p_units->0->>'name') <> btrim(p_base_unit) then
    raise exception 'หน่วยขายแถวแรกต้องตรงกับหน่วยฐาน';
  end if;
  if abs(coalesce((p_units->0->>'ratio')::numeric, 0) - 1) > 0.000001 then
    raise exception 'หน่วยฐานต้องมีอัตราส่วนเท่ากับ 1';
  end if;
  if exists (
    select 1 from (
      select lower(btrim(value->>'name')) as nm
      from jsonb_array_elements(p_units) as e(value)
    ) x group by nm having nm = '' or count(*) > 1
  ) then raise exception 'ชื่อหน่วยขายว่างหรือซ้ำกัน'; end if;
  if exists (
    select 1 from jsonb_array_elements(p_units) as e(value)
    where nullif(btrim(value->>'name'), '') is null
       or coalesce((value->>'ratio')::numeric, 0) <= 0
       or coalesce((value->>'price')::numeric, -1) < 0
  ) then raise exception 'ข้อมูลหน่วยขายไม่ถูกต้อง (ชื่อ/อัตราส่วน/ราคา)'; end if;
  if exists (
    select nullif(value->>'id', '')::uuid as unit_id
      from jsonb_array_elements(p_units) as e(value)
     where nullif(value->>'id', '') is not null
     group by 1 having count(*) > 1
  ) then raise exception 'มีการอ้างอิงหน่วยขายรายการเดิมซ้ำ กรุณาโหลดข้อมูลใหม่'; end if;
  if p_barcode is not null and btrim(p_barcode) <> '' and (
    exists (select 1 from public.skus other where other.barcode = btrim(p_barcode) and other.id <> p_sku)
    or exists (select 1 from public.units other where other.barcode = btrim(p_barcode) and other.sku_id <> p_sku)
  ) then raise exception 'บาร์โค้ดนี้ถูกใช้กับสินค้าอื่นแล้ว'; end if;

  update public.products set name = btrim(p_name) where id = sk.product_id;
  update public.skus
     set variant = btrim(coalesce(p_variant, '')),
         barcode = nullif(btrim(coalesce(p_barcode, '')), ''),
         base_unit = btrim(p_base_unit),
         cost = p_cost,
         min_stock = p_min_stock,
         active = coalesce(p_active, true)
   where id = p_sku;

  for v_item in select value from jsonb_array_elements(p_units) loop
    v_unit_id := nullif(v_item->>'id', '')::uuid;
    v_unit_name := btrim(v_item->>'name');
    v_ratio := (v_item->>'ratio')::numeric;
    v_price := (v_item->>'price')::numeric;
    if v_unit_id is null then
      insert into public.units(sku_id, name, ratio, price)
      values (p_sku, v_unit_name, v_ratio, v_price)
      returning id into v_unit_id;
    else
      -- Historical doc_lines store unit_id and base_qty, but not a unit-name/ratio snapshot.
      -- Freeze those two fields once used so old receipts and return limits stay correct.
      if exists (select 1 from public.doc_lines where unit_id = v_unit_id)
         or exists (select 1 from public.po_lines where unit_id = v_unit_id) then
        if exists (select 1 from public.units old_unit
                    where old_unit.id = v_unit_id and old_unit.sku_id = p_sku
                      and (old_unit.name is distinct from v_unit_name or old_unit.ratio is distinct from v_ratio)) then
          raise exception 'หน่วยนี้มีประวัติในบิล/ใบสั่งซื้อ จึงเปลี่ยนชื่อหรืออัตราส่วนไม่ได้ กรุณาเพิ่มหน่วยใหม่แทน';
        end if;
      end if;
      update public.units set name = v_unit_name, ratio = v_ratio, price = v_price
       where id = v_unit_id and sku_id = p_sku;
      if not found then raise exception 'พบหน่วยขายที่ไม่ได้เป็นของสินค้านี้ กรุณาโหลดข้อมูลใหม่'; end if;
    end if;
    v_keep := array_append(v_keep, v_unit_id);
    v_count := v_count + 1;
  end loop;

  select coalesce(array_agg(id), '{}'::uuid[]) into v_remove
    from public.units where sku_id = p_sku and not (id = any(v_keep));
  if cardinality(v_remove) > 0 then
    if exists (select 1 from public.doc_lines where unit_id = any(v_remove))
       or exists (select 1 from public.po_lines where unit_id = any(v_remove)) then
      raise exception 'ลบหน่วยขายไม่ได้ เพราะมีประวัติในบิลหรือใบสั่งซื้อ';
    end if;
    delete from public.units where id = any(v_remove);
  end if;

  if exists (
    select 1 from unnest(coalesce(p_categories, '{}'::uuid[])) wanted(id)
    left join public.categories c on c.id = wanted.id
    where c.id is null
  ) then raise exception 'มีหมวดหมู่ที่ไม่มีอยู่แล้ว กรุณาโหลดข้อมูลใหม่'; end if;
  delete from public.product_categories where product_id = sk.product_id;
  insert into public.product_categories(product_id, category_id)
    select distinct sk.product_id, x.id
      from unnest(coalesce(p_categories, '{}'::uuid[])) x(id)
     where x.id is not null;

  insert into public.audit_logs(user_id, action, detail)
  values (u.id, 'UPDATE_PRODUCT', jsonb_build_object(
    'sku', sk.code, 'units', v_count, 'removed_units', cardinality(v_remove),
    'categories', cardinality(coalesce(p_categories, '{}'::uuid[]))
  ));

  return jsonb_build_object('ok', true, 'sku_id', p_sku, 'units', v_count,
                            'removed_units', cardinality(v_remove));
end;
$$;
revoke all on function public.save_product_editor(uuid,text,text,text,text,numeric,numeric,boolean,jsonb,uuid[]) from public, anon, authenticated;
grant execute on function public.save_product_editor(uuid,text,text,text,text,numeric,numeric,boolean,jsonb,uuid[]) to authenticated;




-- Serialize duplicate PO requests and lock SKU/unit rows in the same order as product edits.
create or replace function public.create_po(
  p_client_id text, p_supplier uuid, p_lines jsonb,
  p_note text default null, p_expected date default null
) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.app_users; po public.purchase_orders; pk public.parties; l jsonb; sk public.skus; un public.units; v_qty numeric;
begin
  if p_client_id is null or btrim(p_client_id) = '' then raise exception 'ไม่พบรหัสอ้างอิงใบสั่งซื้อ'; end if;
  select * into u from public._me();
  if u.id is null or not public.can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์สั่งซื้อ'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_client_id, 0));
  select * into po from public.purchase_orders where client_id = p_client_id;
  if found then return jsonb_build_object('id', po.id, 'po_no', po.po_no, 'dup', true); end if;
  select * into pk from public.parties where id = p_supplier;
  if pk.id is null or pk.kind <> 'SUPPLIER' then raise exception 'ต้องเลือกผู้จำหน่าย'; end if;
  if p_lines is null or jsonb_typeof(p_lines) is distinct from 'array' then raise exception 'รูปแบบรายการสินค้าไม่ถูกต้อง'; end if;
  if jsonb_array_length(p_lines) = 0 then raise exception 'ไม่มีรายการสินค้า'; end if;
  insert into public.purchase_orders(client_id, supplier_id, note, expected_date, created_by)
    values (p_client_id, p_supplier, p_note, p_expected, u.id) returning * into po;
  for l in select value from jsonb_array_elements(p_lines) order by (value->>'sku_id')::uuid loop
    v_qty := (l->>'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'จำนวนต้องมากกว่า 0'; end if;
    select * into sk from public.skus where id = (l->>'sku_id')::uuid for update;
    if sk.id is null then raise exception 'ไม่พบสินค้า'; end if;
    select * into un from public.units where id = nullif(l->>'unit_id', '')::uuid and sku_id = sk.id for update;
    if un.id is null then raise exception 'หน่วยไม่ถูกต้อง: %', sk.code; end if;
    insert into public.po_lines(po_id, sku_id, unit_id, qty, cost)
      values (po.id, sk.id, un.id, v_qty, coalesce((l->>'cost')::numeric, sk.cost * un.ratio));
  end loop;
  insert into public.audit_logs(user_id, action, detail)
    values (u.id, 'CREATE_PO', jsonb_build_object('po', po.po_no));
  return jsonb_build_object('id', po.id, 'po_no', po.po_no, 'dup', false);
end $$;
revoke all on function public.create_po(text,uuid,jsonb,text,date) from public, anon, authenticated;
grant execute on function public.create_po(text,uuid,jsonb,text,date) to authenticated;

insert into public.settings(key, value) values ('schema_version', '"1.2.6"'::jsonb)
  on conflict (key) do update set value = excluded.value;

notify pgrst, 'reload schema';

commit;
