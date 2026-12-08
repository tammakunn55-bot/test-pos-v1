-- SMART-POS 1.7.0 / schema 1.2.5 — เอาระบบกะ (shift) ออกจากฐานข้อมูล
-- ============================================================================
-- รันใน Supabase SQL Editor ครั้งเดียวทั้งไฟล์ (รันซ้ำได้) — ทำเป็น transaction เดียว: ผิดพลาดตรงไหนจะย้อนกลับทั้งหมด
-- ก่อนรัน: (1) กดสำรองข้อมูลจากหน้า ตั้งค่า → สำรองข้อมูล  (2) ปิดแอปที่เปิดค้างทุกเครื่องชั่วคราว
--
-- ลำดับสำคัญ (ถ้าสลับ จะเจอ error "ฟังก์ชันเหล่านี้ยังอ้างอิงกะ: post_doc"):
--   1) เขียนฟังก์ชันที่เคยใช้กะใหม่ให้ไม่อ้างอิงกะ  post_doc, settle_party, set_setting, restore_business_backup
--   2) ลบ open_shift / shift_summary / close_shift
--   3) ตรวจว่าไม่มีฟังก์ชันไหนใน public ที่ยังอ้างอิงกะ
--   4) ลบคอลัมน์ docs.shift_id, payments.shift_id แล้วจึงลบตาราง shifts
-- สิ่งที่หายไปอย่างถาวร: ประวัติการเปิด/ปิดกะ และการผูกบิลกับกะ (ยอดขาย ยอดเงิน สต็อก ไม่เปลี่ยน)
-- หมายเหตุ: Backup ที่สร้างก่อน schema 1.2.5 จะกู้คืนไม่ได้ (รายการตารางต่างกัน) ให้สร้าง Backup ใหม่หลังรันเสร็จ
-- ============================================================================
begin;

-- ---- 1) ฟังก์ชันที่ต้องเขียนใหม่ (signature เดิม สิทธิ์ GRANT เดิมยังอยู่) ----
create or replace function set_setting(p_key text, p_value jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare u app_users;
begin
  select * into u from _me();
  if u.id is null or u.role <> 'OWNER' then raise exception 'เฉพาะเจ้าของเท่านั้น'; end if;
  if p_key = 'vat_rate' then
    if jsonb_typeof(p_value) <> 'number' or (p_value #>> '{}')::numeric < 0 or (p_value #>> '{}')::numeric > 1 then
      raise exception 'vat_rate ต้องเป็นตัวเลข 0-1 (เช่น 0.07)'; end if;
  elsif p_key = 'shop' then
    if jsonb_typeof(p_value) <> 'object' then raise exception 'shop ต้องเป็นออบเจ็กต์ {name,address,phone,tax_id}'; end if;
  else
    raise exception 'ไม่รองรับการตั้งค่า: %', p_key;
  end if;
  insert into settings(key, value) values (p_key, p_value)
    on conflict (key) do update set value = excluded.value;
  insert into audit_logs(user_id, action, detail) values (u.id, 'SET_SETTING', jsonb_build_object('key', p_key));
end $$;

create or replace function post_doc(
  p_client_id text, p_type text, p_party uuid default null, p_discount numeric default 0,
  p_pay_method text default 'CASH', p_paid numeric default null, p_lines jsonb default '[]',
  p_ref_doc uuid default null, p_po uuid default null, p_note text default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  u app_users; d docs; ref docs; l jsonb; un units; sk skus; pk parties; po purchase_orders; r record;
  v_pl uuid; v_qty numeric; v_bq numeric; v_pr numeric; v_sgn int;
  v_sub numeric := 0; v_disc numeric := greatest(coalesce(p_discount, 0), 0); v_tax numeric; v_tot numeric;
  v_paid numeric; v_cash numeric := 0; v_credit numeric; v_ar numeric; v_rem numeric; v_x numeric;
  v_vat numeric := coalesce((select (value #>> '{}')::numeric from settings where key = 'vat_rate'), 0);
begin
  select * into u from _me();
  if u.id is null or u.role = 'VIEWER' then raise exception 'ไม่มีสิทธิ์ทำรายการ'; end if;
  if p_client_id is null or length(btrim(p_client_id)) = 0 then raise exception 'ไม่พบรหัสอ้างอิงบิล'; end if;

  if p_type is null or p_type not in ('SALE','RECEIVE','RETURN','VOID') then raise exception 'ชนิดเอกสารไม่ถูกต้อง: %', p_type; end if;
  if p_pay_method is null or p_pay_method not in ('CASH','TRANSFER','CREDIT') then raise exception 'วิธีชำระไม่ถูกต้อง'; end if;
  if p_type = 'SALE' and v_disc > 0 and not can_do('DISCOUNT') then raise exception 'ไม่มีสิทธิ์ให้ส่วนลด'; end if;
  if p_type = 'RECEIVE' and not can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์รับสินค้า'; end if;
  if p_type in ('RETURN','VOID') and not can_do('DELETE') then raise exception 'ไม่มีสิทธิ์คืนสินค้า/กลับรายการ'; end if;

  -- Authorize the requested operation before returning an idempotent result.
  select * into d from docs where client_id = p_client_id;
  if found then
    return jsonb_build_object('id', d.id, 'doc_no', d.doc_no, 'total', d.total, 'dup', true);
  end if;


  if p_type = 'VOID' then
    -- Read first to identify the counterparty; the row is locked after the party row below.
    select * into ref from docs where id = p_ref_doc;
    if ref.id is null or ref.doc_type not in ('SALE','RECEIVE','RETURN') then raise exception 'ไม่พบเอกสารที่จะกลับรายการ'; end if;
    p_party := ref.party_id;
  elsif p_type = 'RETURN' then
    if p_ref_doc is null then raise exception 'การคืนสินค้าต้องอ้างอิงใบขายต้นทาง'; end if;
    -- Serialize returns against the same sale so concurrent returns cannot exceed sold qty.
    select * into ref from docs where id = p_ref_doc;
    if ref.id is null or ref.doc_type <> 'SALE' or ref.voided then raise exception 'ใบขายที่อ้างถึงไม่ถูกต้อง'; end if;
    if p_party is null then p_party := ref.party_id; end if;
    if p_party is distinct from ref.party_id then raise exception 'ลูกค้าไม่ตรงกับใบขายต้นทาง'; end if;
  end if;

  if p_type = 'RECEIVE' and p_po is not null then
    select * into po from purchase_orders where id = p_po;
    if po.id is null or po.status = 'CANCELLED' then raise exception 'ใบสั่งซื้อไม่ถูกต้องหรือถูกยกเลิก'; end if;
    if p_party is null then p_party := po.supplier_id; end if;
  end if;

  if p_party is not null then
    -- Lock the counterparty before touching its documents; settlement uses the same order.
    select * into pk from parties where id = p_party for update;
    if pk.id is null then raise exception 'ไม่พบคู่ค้า'; end if;
    if (p_type in ('SALE','RETURN') and pk.kind <> 'CUSTOMER') or (p_type = 'RECEIVE' and pk.kind <> 'SUPPLIER') then
      raise exception 'ชนิดคู่ค้าไม่ตรงกับเอกสาร'; end if;
  end if;

  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then raise exception 'ไม่มีรายการสินค้า'; end if;

  insert into docs(client_id, doc_type, party_id, user_id, po_id, ref_doc, pay_method, note)
  values (p_client_id, p_type, p_party, u.id, case when p_type = 'RECEIVE' then p_po end, p_ref_doc, p_pay_method, p_note)
  returning * into d;

  for l in select * from jsonb_array_elements(p_lines) loop
    v_qty := (l->>'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'จำนวนต้องมากกว่า 0'; end if;

    select * into sk from skus where id = (l->>'sku_id')::uuid for update;
    if sk.id is null then raise exception 'ไม่พบสินค้า'; end if;
    if p_type = 'SALE' and not sk.active then raise exception 'สินค้าถูกปิดใช้งาน: %', sk.code; end if;

    select * into un from units where id = nullif(l->>'unit_id', '')::uuid and sku_id = sk.id;
    if un.id is null then raise exception 'หน่วยขายไม่ถูกต้อง: %', sk.code; end if;
    if p_type = 'RECEIVE' and (l->>'price') is null then raise exception 'ต้องระบุต้นทุนที่รับ: %', sk.code; end if;

    v_pl := nullif(l->>'po_line_id', '')::uuid;
    if p_type = 'RECEIVE' and v_pl is not null
       and not exists (select 1 from po_lines where id = v_pl and po_id = p_po and sku_id = sk.id) then
      raise exception 'รายการไม่ตรงกับใบสั่งซื้อ: %', sk.code; end if;

    v_bq  := v_qty * un.ratio;
    v_pr  := case when p_type = 'SALE' and not can_do('PRICE') then un.price
                  else coalesce((l->>'price')::numeric, un.price) end;
    v_sgn := case p_type when 'SALE' then -1 when 'RECEIVE' then 1 when 'RETURN' then 1
                         else case ref.doc_type when 'SALE' then 1 else -1 end end;

    if p_type = 'RETURN' then
      if v_bq + coalesce((select sum(dl.base_qty) from doc_lines dl join docs dd on dd.id = dl.doc_id
                           where dd.doc_type = 'RETURN' and not dd.voided and dl.sku_id = sk.id
                             and (dd.ref_doc = ref.id or dd.id = d.id)), 0)
         > coalesce((select sum(base_qty) from doc_lines where doc_id = ref.id and sku_id = sk.id), 0) then
        raise exception 'คืนเกินจำนวนที่ขาย: %', sk.code;
      end if;
    end if;

    if v_sgn < 0 and sk.stock - v_bq < 0 and not can_do('NEG_STOCK') then
      raise exception 'สต็อกไม่พอ: % (เหลือ %)', sk.code, sk.stock; end if;

    insert into doc_lines(doc_id, sku_id, unit_id, po_line_id, qty, unit_price, line_total, base_qty, cost)
      values (d.id, sk.id, un.id, v_pl, v_qty, v_pr, round(v_qty * v_pr, 2), v_bq, sk.cost * v_bq);
    insert into stock_moves(sku_id, qty, doc_id, reason, created_by)
      values (sk.id, v_sgn * v_bq, d.id, p_type, u.id);
    if p_type = 'RECEIVE' then update skus set cost = v_pr / un.ratio where id = sk.id; end if;
    v_sub := v_sub + round(v_qty * v_pr, 2);
  end loop;

  if p_type = 'VOID' then
    update docs set subtotal = ref.subtotal, discount = ref.discount, tax = ref.tax, total = ref.total,
                    paid = ref.paid, cash = -ref.cash, pay_method = ref.pay_method
     where id = d.id returning * into d;
    update docs set voided = true where id = ref.id;
    if ref.po_id is not null then perform po_refresh(ref.po_id); end if;
  else
    if coalesce(p_discount, 0) < 0 then raise exception 'ส่วนลดต้องไม่ติดลบ'; end if;
    v_disc := least(v_disc, v_sub);
    v_tax  := round((v_sub - v_disc) * v_vat, 2);
    v_tot  := v_sub - v_disc + v_tax;
    if p_paid is not null and (p_paid < 0 or p_paid > v_tot) then
      raise exception 'ยอดชำระต้องอยู่ระหว่าง 0 ถึงยอดสุทธิ (%)', v_tot;
    end if;
    v_paid := coalesce(p_paid, v_tot);

    if p_type = 'RETURN' then
      v_credit := v_tot - v_paid;
      if v_credit > 0 then
        if p_party is null then raise exception 'คืนไม่เต็มจำนวนต้องระบุลูกค้า (เพื่อหักหนี้)'; end if;
        v_ar := coalesce((select sum(total - paid) from docs where party_id = p_party and doc_type in ('SALE','OPENING')
                           and not voided and total > paid), 0);
        if v_credit > v_ar then
          raise exception 'ยอดที่หักหนี้ (%) เกินยอดค้างชำระ (%) ให้คืนเงินส่วนต่าง', v_credit, v_ar; end if;
        v_rem := v_credit;
        for r in select id, total - paid as due from docs
                  where party_id = p_party and doc_type in ('SALE','OPENING') and not voided and total > paid
                  order by created_at, id for update loop
          v_x := least(r.due, v_rem);
          update docs set paid = paid + v_x where id = r.id;
          insert into payments(batch_id, doc_id, party_id, direction, method, amount, user_id, note)
            values ('RET:' || d.id, r.id, p_party, 'IN', 'CREDIT_NOTE', v_x, u.id, d.doc_no);
          v_rem := v_rem - v_x;
          exit when v_rem <= 0;
        end loop;
      end if;
      v_cash := -(case when p_pay_method = 'CASH' then v_paid else 0 end);
      update docs set subtotal = v_sub, discount = v_disc, tax = v_tax, total = v_tot, paid = v_tot, cash = v_cash
       where id = d.id returning * into d;
    else
      if v_paid < v_tot then
        if p_party is null then raise exception 'ค้างชำระต้องระบุคู่ค้า'; end if;
        if p_type = 'SALE' then
          if not can_do('CREDIT') then raise exception 'ไม่มีสิทธิ์ขายเชื่อ'; end if;
          v_ar := coalesce((select sum(total - paid) from docs where party_id = p_party and doc_type in ('SALE','OPENING')
                             and not voided and total > paid and id <> d.id), 0);
          if pk.credit_limit > 0 and v_ar + (v_tot - v_paid) > pk.credit_limit then
            raise exception 'เกินวงเงินเชื่อ % บาท (ค้างอยู่ % บาท)', pk.credit_limit, v_ar; end if;
        end if;
      end if;
      v_cash := case when p_pay_method = 'CASH' then v_paid else 0 end * case when p_type = 'SALE' then 1 else -1 end;
      update docs set subtotal = v_sub, discount = v_disc, tax = v_tax, total = v_tot, paid = v_paid, cash = v_cash
       where id = d.id returning * into d;
      if p_type = 'RECEIVE' and p_po is not null then perform po_refresh(p_po); end if;
    end if;
  end if;

  insert into audit_logs(user_id, action, detail)
    values (u.id, 'POST_' || p_type, jsonb_build_object('doc', d.doc_no, 'total', d.total));
  return jsonb_build_object('id', d.id, 'doc_no', d.doc_no, 'total', d.total, 'tax', d.tax, 'dup', false);
end $$;

-- ===== 7. ชำระหนี้ =====

create or replace function settle_party(p_batch text, p_party uuid, p_amount numeric, p_method text default 'CASH', p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare u app_users; pk parties; r record; v_due numeric; v_rem numeric; v_x numeric; v_dir text; v_n int := 0;
begin
  if p_batch is null or length(btrim(p_batch)) = 0 then raise exception 'ไม่พบรหัสอ้างอิงการชำระ'; end if;
  -- Serialize duplicate batch IDs globally and all settlements for this party.
  perform pg_advisory_xact_lock(hashtextextended(p_batch, 0));
  select * into u from _me();
  if u.id is null or u.role = 'VIEWER' then raise exception 'ไม่มีสิทธิ์ทำรายการ'; end if;
  if p_method not in ('CASH','TRANSFER') then raise exception 'วิธีชำระไม่ถูกต้อง'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'จำนวนเงินต้องมากกว่า 0'; end if;
  if exists (select 1 from payments where batch_id = p_batch) then return jsonb_build_object('dup', true); end if;
  -- Party row lock prevents concurrent sessions from calculating the same outstanding balance.
  select * into pk from parties where id = p_party for update;
  if pk.id is null then raise exception 'ไม่พบคู่ค้า'; end if;
  v_dir := case pk.kind when 'CUSTOMER' then 'IN' else 'OUT' end;
  if v_dir = 'OUT' and not can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์จ่ายเจ้าหนี้'; end if;
  select coalesce(sum(total - paid), 0) into v_due from docs
   where party_id = p_party and doc_type in ('SALE','RECEIVE','OPENING') and not voided and total > paid;
  if p_amount > v_due then raise exception 'ยอดชำระ (%) เกินยอดค้าง (%)', p_amount, v_due; end if;
  v_rem := p_amount;
  for r in select id, total - paid as due from docs
            where party_id = p_party and doc_type in ('SALE','RECEIVE','OPENING') and not voided and total > paid
            order by created_at, id for update loop
    v_x := least(r.due, v_rem);
    if v_x > 0 then
      update docs set paid = paid + v_x where id = r.id;
      insert into payments(batch_id, doc_id, party_id, direction, method, amount, user_id, note)
        values (p_batch, r.id, p_party, v_dir, p_method, v_x, u.id, p_note);
      v_rem := v_rem - v_x; v_n := v_n + 1;
    end if;
    exit when v_rem <= 0;
  end loop;
  if v_rem > 0 then raise exception 'จัดสรรยอดชำระไม่ครบ กรุณาลองใหม่'; end if;
  insert into audit_logs(user_id, action, detail)
    values (u.id, 'SETTLE_' || v_dir, jsonb_build_object('party', pk.name, 'amount', p_amount));
  return jsonb_build_object('dup', false, 'docs', v_n, 'amount', p_amount, 'remaining', v_due - p_amount);
end $$;

create or replace function public.restore_business_backup(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user public.app_users;
  v_schema_version text;
  v_table text;
  v_total bigint := 0;
  v_counts jsonb;
  v_docs_without_ref jsonb;
  v_max_move_id bigint;
begin
  if auth.uid() is null then
    raise exception 'ต้องเข้าสู่ระบบก่อน Restore';
  end if;

  select * into v_user
    from public.app_users
   where auth_id = auth.uid() and active
   for update;

  if v_user.id is null or v_user.role <> 'OWNER' then
    raise exception 'อนุญาตเฉพาะ OWNER ที่เปิดใช้งานเท่านั้น';
  end if;

  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception 'รูปแบบ Backup ไม่ถูกต้อง';
  end if;
  if p_payload->>'format' is distinct from 'SMART_POS_BACKUP'
     or p_payload->>'formatVersion' is distinct from '2'
     or p_payload->>'schemaFingerprint' is distinct from 'smart-pos-schema-1.1.0-16-table' then
    raise exception 'รูปแบบ Backup หรือ Schema ไม่ตรงกับระบบนี้';
  end if;
  if p_payload->>'sourceAuthUserId' is null
     or p_payload->>'sourceAuthUserId' !~* '^[0-9a-f-]{36}$'
     or (p_payload->>'sourceAuthUserId')::uuid <> auth.uid() then
    raise exception 'Backup ต้องมาจากบัญชีเจ้าของเดิมใน Supabase project เดียวกัน';
  end if;

  select value #>> '{}' into v_schema_version
    from public.settings where key = 'schema_version';
  if coalesce(v_schema_version, '') = ''
     or coalesce(p_payload->>'schemaVersion', '') <> v_schema_version then
    raise exception 'Schema Version ของ Backup ไม่ตรงกับฐานข้อมูลปัจจุบัน';
  end if;

  if p_payload->'tables' is distinct from '["products","categories","parties","skus","units","product_categories","purchase_orders","po_lines","docs","doc_lines","payments","stock_moves"]'::jsonb then
    raise exception 'รายการตารางใน Backup ไม่ครบหรือไม่ตรงตามที่ระบบอนุญาต';
  end if;
  if jsonb_typeof(p_payload->'data') <> 'object' then
    raise exception 'ไม่พบข้อมูลตารางใน Backup';
  end if;

  foreach v_table in array array[
    'products','categories','parties','skus','units','product_categories',
    'purchase_orders','po_lines','docs','doc_lines','payments','stock_moves'
  ] loop
    if jsonb_typeof(p_payload->'data'->v_table) is distinct from 'array' then
      raise exception 'ข้อมูลตาราง % ไม่ถูกต้องหรือไม่ครบ', v_table;
    end if;
    v_total := v_total + jsonb_array_length(p_payload->'data'->v_table);
    if jsonb_array_length(p_payload->'data'->v_table) > 250000 then
      raise exception 'ตาราง % มีข้อมูลเกินขีดจำกัด', v_table;
    end if;
  end loop;

  if v_total > 500000 or (p_payload->>'rowCount')::bigint is distinct from v_total then
    raise exception 'จำนวนแถวรวมไม่ตรงหรือเกินขีดจำกัด';
  end if;

  -- Serialize restore operations and replace only business data.
  perform pg_advisory_xact_lock(hashtext('smart_pos_business_restore_v1'));

  -- Delete children before parents. User accounts, settings and audit history are preserved.
  delete from public.payments;
  delete from public.doc_lines;
  delete from public.stock_moves;
  delete from public.docs;
  delete from public.po_lines;
  delete from public.purchase_orders;
  delete from public.product_categories;
  delete from public.units;
  delete from public.skus;
  delete from public.products;
  delete from public.categories;
  delete from public.parties;

  -- Insert parent records before their dependents.
  insert into public.products
    select * from jsonb_populate_recordset(null::public.products, p_payload->'data'->'products');
  insert into public.categories
    select * from jsonb_populate_recordset(null::public.categories, p_payload->'data'->'categories');
  insert into public.parties
    select * from jsonb_populate_recordset(null::public.parties, p_payload->'data'->'parties');
  insert into public.skus
    select * from jsonb_populate_recordset(null::public.skus, p_payload->'data'->'skus');
  insert into public.units
    select * from jsonb_populate_recordset(null::public.units, p_payload->'data'->'units');
  insert into public.product_categories
    select * from jsonb_populate_recordset(null::public.product_categories, p_payload->'data'->'product_categories');
  insert into public.purchase_orders
    select * from jsonb_populate_recordset(null::public.purchase_orders, p_payload->'data'->'purchase_orders');
  insert into public.po_lines
    select * from jsonb_populate_recordset(null::public.po_lines, p_payload->'data'->'po_lines');

  -- docs.ref_doc is self-referencing; insert documents first, then restore the links.
  select coalesce(jsonb_agg(value - 'ref_doc'), '[]'::jsonb)
    into v_docs_without_ref
    from jsonb_array_elements(p_payload->'data'->'docs');
  insert into public.docs
    select * from jsonb_populate_recordset(null::public.docs, v_docs_without_ref);
  update public.docs d
     set ref_doc = x.ref_doc
    from jsonb_to_recordset(p_payload->'data'->'docs') as x(id uuid, ref_doc uuid)
   where d.id = x.id and x.ref_doc is not null;

  insert into public.doc_lines
    select * from jsonb_populate_recordset(null::public.doc_lines, p_payload->'data'->'doc_lines');
  insert into public.payments
    select * from jsonb_populate_recordset(null::public.payments, p_payload->'data'->'payments');

  -- stock_moves uses GENERATED ALWAYS identity and has an AFTER INSERT trigger that changes skus.stock.
  insert into public.stock_moves overriding system value
    select * from jsonb_populate_recordset(null::public.stock_moves, p_payload->'data'->'stock_moves');

  -- Reapply the exact stock snapshot after the stock-movement trigger has run.
  update public.skus s
     set stock = x.stock
    from jsonb_to_recordset(p_payload->'data'->'skus') as x(id uuid, stock numeric)
   where s.id = x.id;

  select max(id) into v_max_move_id from public.stock_moves;
  if v_max_move_id is null then
    perform setval(pg_get_serial_sequence('public.stock_moves', 'id'), 1, false);
  else
    perform setval(pg_get_serial_sequence('public.stock_moves', 'id'), v_max_move_id, true);
  end if;

  insert into public.audit_logs(user_id, action, detail)
  values (
    v_user.id,
    'RESTORE_BACKUP',
    jsonb_build_object('rows', v_total, 'created_at', p_payload->>'createdAt',
                       'app_version', p_payload->>'appVersion',
                       'schema_version', v_schema_version)
  );

  v_counts := jsonb_build_object(
    'products', jsonb_array_length(p_payload->'data'->'products'),
    'categories', jsonb_array_length(p_payload->'data'->'categories'),
    'parties', jsonb_array_length(p_payload->'data'->'parties'),
    'skus', jsonb_array_length(p_payload->'data'->'skus'),
    'units', jsonb_array_length(p_payload->'data'->'units'),
    'product_categories', jsonb_array_length(p_payload->'data'->'product_categories'),
    'purchase_orders', jsonb_array_length(p_payload->'data'->'purchase_orders'),
    'po_lines', jsonb_array_length(p_payload->'data'->'po_lines'),
    'docs', jsonb_array_length(p_payload->'data'->'docs'),
    'doc_lines', jsonb_array_length(p_payload->'data'->'doc_lines'),
    'payments', jsonb_array_length(p_payload->'data'->'payments'),
    'stock_moves', jsonb_array_length(p_payload->'data'->'stock_moves')
  );

  return jsonb_build_object('ok', true, 'restored_rows', v_total, 'tables', v_counts,
                            'message', 'Restore สำเร็จ; app_users, settings, audit_logs และ Storage binaries ไม่ถูกแทนที่');
end;
$$;

revoke all on function public.restore_business_backup(jsonb) from public, anon, authenticated;
grant execute on function public.restore_business_backup(jsonb) to authenticated;

-- สิทธิ์เรียกใช้ของฟังก์ชันอื่นที่เขียนใหม่ (ย้ำซ้ำเพื่อความปลอดภัย; รันซ้ำได้)
grant execute on function public.post_doc(text, text, uuid, numeric, text, numeric, jsonb, uuid, uuid, text) to authenticated;
grant execute on function public.settle_party(text, uuid, numeric, text, text) to authenticated;
grant execute on function public.set_setting(text, jsonb) to authenticated;

-- ---- 2) ลบฟังก์ชันกะ ----
drop function if exists public.open_shift(numeric);
drop function if exists public.shift_summary(uuid);
drop function if exists public.close_shift(uuid, numeric, text);

-- ---- 3) ตรวจก่อนลบตาราง: ต้องไม่มีฟังก์ชันใดใน public อ้างอิงกะอีก ----
do $$
declare v_bad text;
begin
  select string_agg(p.proname, ', ' order by p.proname) into v_bad
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.prokind = 'f'
     and pg_get_functiondef(p.oid) ~* '(shifts|shift_id|_shift\y|open_shift|close_shift|require_shift)';
  if v_bad is not null then
    raise exception 'ฟังก์ชันเหล่านี้ยังอ้างอิงกะ: % — ส่งชื่อนี้ให้ผู้พัฒนา (ยังไม่ได้ลบอะไร)', v_bad;
  end if;
end $$;

-- ---- 4) ลบคอลัมน์และตาราง (ดัชนี docs_shift_idx / payments_shift_idx / shifts_one_open_per_user หายตามไปเอง) ----
alter table public.docs     drop column if exists shift_id;
alter table public.payments drop column if exists shift_id;
drop table if exists public.shifts;

delete from public.settings where key = 'require_shift';

insert into public.settings(key, value) values ('schema_version', '"1.2.5"'::jsonb)
  on conflict (key) do update set value = excluded.value;

notify pgrst, 'reload schema';
commit;
