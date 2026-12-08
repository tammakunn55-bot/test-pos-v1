-- SMART-POS migration 1.3.0 — รันบนฐานข้อมูลที่เป็น schema 1.2.x (ทั้งไฟล์เป็นทรานแซกชันเดียว: ผิดพลาดแล้วย้อนทั้งหมด)
-- ทดลองบนโปรเจกต์ Supabase ทดสอบก่อนใช้กับร้านจริง
begin;

-- ############################################################################
-- ## แพตช์ 1.3.0 (รันซ้ำได้) — ผลตรวจโค้ด: ความถูกต้องของบิลออฟไลน์/VOID/ต้นทุน,
-- ## PIN bcrypt, เก็บประวัติก่อนลบ, audit ราคา/ต้นทุน, ซ่อนต้นทุนจากแคชแคชเชียร์,
-- ## restore ข้ามโปรเจกต์, ทดสอบ post_doc แบบ rollback
-- ############################################################################
create extension if not exists pgcrypto with schema extensions;

create table if not exists public.deleted_sku_history (
  id          bigint generated always as identity primary key,
  deleted_at  timestamptz not null default now(),
  deleted_by  uuid,
  sku         jsonb not null,
  units       jsonb,
  doc_lines   jsonb,
  stock_moves jsonb
);
alter table public.deleted_sku_history enable row level security;
revoke all on public.deleted_sku_history from public, anon, authenticated;

drop function if exists post_doc(text, text, uuid, numeric, text, numeric, jsonb, uuid, uuid, text);
create or replace function post_doc(
  p_client_id text, p_type text, p_party uuid default null, p_discount numeric default 0,
  p_pay_method text default 'CASH', p_paid numeric default null, p_lines jsonb default '[]',
  p_ref_doc uuid default null, p_po uuid default null, p_note text default null,
  p_sold_at timestamptz default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  u app_users; d docs; ref docs; l jsonb; un units; sk skus; pk parties; po purchase_orders; r record;
  v_shift uuid; v_pl uuid; v_qty numeric; v_bq numeric; v_pr numeric; v_sgn int;
  v_sub numeric := 0; v_disc numeric := greatest(coalesce(p_discount, 0), 0); v_tax numeric; v_tot numeric;
  v_paid numeric; v_cash numeric := 0; v_credit numeric; v_ar numeric; v_rem numeric; v_x numeric;
  v_vat numeric := coalesce((select (value #>> '{}')::numeric from settings where key = 'vat_rate'), 0);
  v_req boolean := coalesce((select (value #>> '{}')::boolean from settings where key = 'require_shift'), false);
  v_at timestamptz; v_cost numeric;
begin
  -- กันสองคำขอที่ client_id เดียวกันวิ่งชนกัน (เช่นเปิดสองแท็บ) ให้ตัวที่สองเห็นผลของตัวแรกเสมอ
  perform pg_advisory_xact_lock(hashtextextended(p_client_id, 0));
  select * into d from docs where client_id = p_client_id;
  if found then
    return jsonb_build_object('id', d.id, 'doc_no', d.doc_no, 'total', d.total, 'dup', true);
  end if;

  select * into u from _me();
  if u.id is null or u.role = 'VIEWER' then raise exception 'ไม่มีสิทธิ์ทำรายการ'; end if;
  if p_type not in ('SALE','RECEIVE','RETURN','VOID') then raise exception 'ชนิดเอกสารไม่ถูกต้อง: %', p_type; end if;
  if p_pay_method not in ('CASH','TRANSFER','CREDIT') then raise exception 'วิธีชำระไม่ถูกต้อง'; end if;
  if p_type = 'SALE' and v_disc > 0 and not can_do('DISCOUNT') then raise exception 'ไม่มีสิทธิ์ให้ส่วนลด'; end if;
  if p_type = 'RECEIVE' and not can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์รับสินค้า'; end if;
  if p_type in ('RETURN','VOID') and not can_do('DELETE') then raise exception 'ไม่มีสิทธิ์คืนสินค้า/กลับรายการ'; end if;

  -- บิลที่ค้างในคิวออฟไลน์: ใช้เวลาขายจริงจากเครื่อง (จำกัดย้อนหลัง 7 วัน) และกะที่เปิดอยู่ ณ เวลานั้น
  v_at := case when p_type = 'SALE' and p_sold_at is not null
                and p_sold_at between now() - interval '7 days' and now() + interval '5 minutes' then p_sold_at end;
  select id into v_shift from shifts
   where user_id = u.id and opened_at <= coalesce(v_at, now()) and (closed_at is null or closed_at >= coalesce(v_at, now()))
   order by opened_at desc limit 1;
  if v_req and v_shift is null then raise exception 'ต้องเปิดกะก่อนทำรายการ'; end if;

  if p_type = 'VOID' then
    select * into ref from docs where id = p_ref_doc for update;
    if ref.id is null or ref.doc_type not in ('SALE','RECEIVE','RETURN') then raise exception 'ไม่พบเอกสารที่จะกลับรายการ'; end if;
    if ref.voided then raise exception 'เอกสารนี้ถูกกลับรายการแล้ว'; end if;
    if exists (select 1 from payments where doc_id = ref.id and method <> 'CREDIT_NOTE')
       or exists (select 1 from payments where batch_id = 'RET:' || ref.id) then
      raise exception 'เอกสารนี้มีการชำระหนี้/หักหนี้แล้ว กลับรายการไม่ได้'; end if;
    p_party := ref.party_id;
    p_lines := (select coalesce(jsonb_agg(jsonb_build_object('sku_id', sku_id, 'unit_id', unit_id, 'qty', qty, 'base_qty', base_qty,
                  'price', unit_price, 'po_line_id', po_line_id)), '[]'::jsonb) from doc_lines where doc_id = ref.id);
  elsif p_type = 'RETURN' and p_ref_doc is not null then
    select * into ref from docs where id = p_ref_doc;
    if ref.id is null or ref.doc_type <> 'SALE' or ref.voided then raise exception 'ใบขายที่อ้างถึงไม่ถูกต้อง'; end if;
    if p_party is null then p_party := ref.party_id; end if;
    -- ใช้อัตรา VAT ของบิลเดิม ไม่ใช่อัตราปัจจุบัน
    v_vat := case when ref.subtotal - ref.discount > 0 then ref.tax / (ref.subtotal - ref.discount) else 0 end;
  end if;

  if p_party is not null then
    select * into pk from parties where id = p_party for update;
    if pk.id is null then raise exception 'ไม่พบคู่ค้า'; end if;
    if (p_type in ('SALE','RETURN') and pk.kind <> 'CUSTOMER') or (p_type = 'RECEIVE' and pk.kind <> 'SUPPLIER') then
      raise exception 'ชนิดคู่ค้าไม่ตรงกับเอกสาร'; end if;
  end if;

  if p_type = 'RECEIVE' and p_po is not null then
    select * into po from purchase_orders where id = p_po;
    if po.id is null or po.status = 'CANCELLED' then raise exception 'ใบสั่งซื้อไม่ถูกต้องหรือถูกยกเลิก'; end if;
    if p_party is null then p_party := po.supplier_id; end if;
  end if;

  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then raise exception 'ไม่มีรายการสินค้า'; end if;

  insert into docs(client_id, doc_type, party_id, user_id, shift_id, po_id, ref_doc, pay_method, note, created_at)
  values (p_client_id, p_type, p_party, u.id, v_shift, case when p_type = 'RECEIVE' then p_po end, p_ref_doc, p_pay_method, p_note, coalesce(v_at, now()))
  returning * into d;

  -- ล็อกแถวสินค้าตามลำดับ sku_id เสมอ เพื่อไม่ให้สองบิลล็อกสลับกันจน deadlock
  for l in select t.value from jsonb_array_elements(p_lines) with ordinality t(value, n) order by t.value->>'sku_id', t.n loop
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

    -- กลับรายการ: ใช้จำนวนฐานที่บันทึกไว้ตอนทำรายการ ไม่คำนวณจาก ratio ปัจจุบัน
    v_bq  := case when p_type = 'VOID' and (l->>'base_qty') is not null then (l->>'base_qty')::numeric else v_qty * un.ratio end;
    v_pr  := case when p_type = 'SALE' and not can_do('PRICE') then un.price
                  else coalesce((l->>'price')::numeric, un.price) end;
    v_sgn := case p_type when 'SALE' then -1 when 'RECEIVE' then 1 when 'RETURN' then 1
                         else case ref.doc_type when 'SALE' then 1 else -1 end end;

    if p_type = 'RETURN' and ref.id is not null and
       v_bq + coalesce((select sum(dl.base_qty) from doc_lines dl join docs dd on dd.id = dl.doc_id
                         where dd.ref_doc = ref.id and dd.doc_type = 'RETURN' and not dd.voided and dl.sku_id = sk.id), 0)
       > coalesce((select sum(base_qty) from doc_lines where doc_id = ref.id and sku_id = sk.id), 0) then
      raise exception 'คืนเกินจำนวนที่ขาย: %', sk.code; end if;

    if v_sgn < 0 and sk.stock - v_bq < 0 and not can_do('NEG_STOCK') then
      raise exception 'สต็อกไม่พอ: % (เหลือ %)', sk.code, sk.stock; end if;

    v_cost := case when p_type in ('RETURN','VOID') and ref.id is not null
                   then coalesce((select sum(dl.cost) / nullif(sum(dl.base_qty), 0) from doc_lines dl where dl.doc_id = ref.id and dl.sku_id = sk.id), sk.cost) * v_bq
                   else sk.cost * v_bq end;
    insert into doc_lines(doc_id, sku_id, unit_id, po_line_id, qty, unit_price, line_total, base_qty, cost)
      values (d.id, sk.id, un.id, v_pl, v_qty, v_pr, round(v_qty * v_pr, 2), v_bq, v_cost);
    insert into stock_moves(sku_id, qty, doc_id, reason, created_by)
      values (sk.id, v_sgn * v_bq, d.id, p_type, u.id);
    -- ต้นทุนถัวเฉลี่ยถ่วงน้ำหนัก (สต็อกติดลบ/ศูนย์ → ใช้ราคาที่รับล่าสุด)
    if p_type = 'RECEIVE' then
      update skus set cost = case when sk.stock > 0 then round((sk.stock * sk.cost + v_bq * (v_pr / un.ratio)) / (sk.stock + v_bq), 4)
                                  else v_pr / un.ratio end
       where id = sk.id;
    end if;
    v_sub := v_sub + round(v_qty * v_pr, 2);
  end loop;

  if p_type = 'VOID' then
    update docs set subtotal = ref.subtotal, discount = ref.discount, tax = ref.tax, total = ref.total,
                    paid = ref.paid, cash = -ref.cash, pay_method = ref.pay_method
     where id = d.id returning * into d;
    update docs set voided = true where id = ref.id;
    if ref.po_id is not null then perform po_refresh(ref.po_id); end if;
  else
    v_disc := least(v_disc, v_sub);
    v_tax  := round((v_sub - v_disc) * v_vat, 2);
    v_tot  := v_sub - v_disc + v_tax;
    v_paid := least(coalesce(p_paid, v_tot), v_tot);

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
          insert into payments(batch_id, doc_id, party_id, direction, method, amount, shift_id, user_id, note)
            values ('RET:' || d.id, r.id, p_party, 'IN', 'CREDIT_NOTE', v_x, v_shift, u.id, d.doc_no);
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

create or replace function settle_party(p_batch text, p_party uuid, p_amount numeric, p_method text default 'CASH', p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare u app_users; pk parties; r record; v_shift uuid; v_due numeric; v_rem numeric; v_x numeric; v_dir text; v_n int := 0;
begin
  perform pg_advisory_xact_lock(hashtextextended(p_batch, 0));
  if exists (select 1 from payments where batch_id = p_batch) then return jsonb_build_object('dup', true); end if;
  select * into u from _me();
  if u.id is null or u.role = 'VIEWER' then raise exception 'ไม่มีสิทธิ์ทำรายการ'; end if;
  if p_method not in ('CASH','TRANSFER') then raise exception 'วิธีชำระไม่ถูกต้อง'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'จำนวนเงินต้องมากกว่า 0'; end if;
  select * into pk from parties where id = p_party;
  if pk.id is null then raise exception 'ไม่พบคู่ค้า'; end if;
  v_dir := case pk.kind when 'CUSTOMER' then 'IN' else 'OUT' end;
  if v_dir = 'OUT' and not can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์จ่ายเจ้าหนี้'; end if;
  select id into v_shift from shifts where user_id = u.id and closed_at is null;
  if v_shift is null and coalesce((select (value #>> '{}')::boolean from settings where key = 'require_shift'), false) then
    raise exception 'ต้องเปิดกะก่อนทำรายการ'; end if;
  select coalesce(sum(total - paid), 0) into v_due from docs
   where party_id = p_party and doc_type in ('SALE','RECEIVE','OPENING') and not voided and total > paid;
  if p_amount > v_due then raise exception 'ยอดชำระ (%) เกินยอดค้าง (%)', p_amount, v_due; end if;
  v_rem := p_amount;
  for r in select id, total - paid as due from docs
            where party_id = p_party and doc_type in ('SALE','RECEIVE','OPENING') and not voided and total > paid
            order by created_at, id for update loop
    v_x := least(r.due, v_rem);
    update docs set paid = paid + v_x where id = r.id;
    insert into payments(batch_id, doc_id, party_id, direction, method, amount, shift_id, user_id, note)
      values (p_batch, r.id, p_party, v_dir, p_method, v_x, v_shift, u.id, p_note);
    v_rem := v_rem - v_x; v_n := v_n + 1;
    exit when v_rem <= 0;
  end loop;
  insert into audit_logs(user_id, action, detail)
    values (u.id, 'SETTLE_' || v_dir, jsonb_build_object('party', pk.name, 'amount', p_amount));
  return jsonb_build_object('dup', false, 'docs', v_n, 'amount', p_amount, 'remaining', v_due - p_amount);
end $$;

create or replace function adjust_stock(p_client_id text, p_sku uuid, p_counted numeric, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u app_users; sk skus; v_delta numeric;
begin
  perform pg_advisory_xact_lock(hashtextextended(p_client_id, 0));
  if exists (select 1 from stock_moves where client_id = p_client_id) then return jsonb_build_object('dup', true); end if;
  select * into u from _me();
  if u.id is null or not can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์ปรับสต็อก'; end if;
  if p_counted is null or p_counted < 0 then raise exception 'จำนวนที่นับได้ต้องไม่ติดลบ'; end if;
  select * into sk from skus where id = p_sku for update;
  if sk.id is null then raise exception 'ไม่พบสินค้า'; end if;
  v_delta := p_counted - sk.stock;
  if v_delta <> 0 then
    insert into stock_moves(sku_id, qty, reason, client_id, note, created_by)
      values (sk.id, v_delta, 'ADJUST', p_client_id, p_note, u.id);
    insert into audit_logs(user_id, action, detail)
      values (u.id, 'ADJUST_STOCK', jsonb_build_object('sku', sk.code, 'from', sk.stock, 'to', p_counted));
  end if;
  return jsonb_build_object('dup', false, 'delta', v_delta);
end $$;

create or replace function adjust_stock_delta(p_client_id text, p_sku uuid, p_delta numeric, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u app_users; sk skus;
begin
  perform pg_advisory_xact_lock(hashtextextended(p_client_id, 0));
  if exists (select 1 from stock_moves where client_id = p_client_id) then return jsonb_build_object('dup', true); end if;
  select * into u from _me();
  if u.id is null or not can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์ปรับสต็อก'; end if;
  if p_delta is null then raise exception 'ต้องระบุจำนวนที่ปรับ'; end if;
  select * into sk from skus where id = p_sku for update;
  if sk.id is null then raise exception 'ไม่พบสินค้า'; end if;
  if p_delta = 0 then return jsonb_build_object('dup', false, 'delta', 0, 'stock', sk.stock); end if;
  if sk.stock + p_delta < 0 then raise exception 'สต็อกหลังปรับต้องไม่ติดลบ: % (มี %)', sk.code, sk.stock; end if;
  insert into stock_moves(sku_id, qty, reason, client_id, note, created_by) values (sk.id, p_delta, 'ADJUST', p_client_id, p_note, u.id);
  insert into audit_logs(user_id, action, detail)
    values (u.id, 'ADJUST_STOCK', jsonb_build_object('sku', sk.code, 'from', sk.stock, 'delta', p_delta));
  return jsonb_build_object('dup', false, 'delta', p_delta, 'stock', sk.stock + p_delta);
end $$;

create or replace function public._remap_users(p_rows jsonb, p_col text, p_fallback uuid) returns jsonb
language sql stable set search_path = public, pg_temp as $$
  select coalesce(jsonb_agg(
           case when e->>p_col is not null and not exists (select 1 from public.app_users a where a.id::text = e->>p_col)
                then jsonb_set(e, array[p_col], to_jsonb(p_fallback))
                else e end), '[]'::jsonb)
    from jsonb_array_elements(p_rows) e $$;

-- shifts.user_id เป็น NOT NULL: แถวที่ user_id ว่างไม่เกิดขึ้นตามปกติ จึงแปลงเฉพาะผู้ใช้ที่ไม่มีในระบบนี้

create or replace function public._audit_price_cost() returns trigger
language plpgsql security definer set search_path = public, pg_temp as $$
declare u public.app_users;
begin
  select * into u from public._me();
  if tg_table_name = 'units' then
    if new.price is distinct from old.price or new.ratio is distinct from old.ratio or new.name is distinct from old.name then
      insert into public.audit_logs(user_id, action, detail)
      values (u.id, 'UNIT_CHANGE', jsonb_build_object('sku_id', new.sku_id, 'unit', old.name,
              'price', jsonb_build_array(old.price, new.price), 'ratio', jsonb_build_array(old.ratio, new.ratio)));
    end if;
  elsif tg_table_name = 'skus' then
    if new.cost is distinct from old.cost then
      insert into public.audit_logs(user_id, action, detail)
      values (u.id, 'COST_CHANGE', jsonb_build_object('sku', old.code, 'cost', jsonb_build_array(old.cost, new.cost)));
    end if;
  end if;
  return new;
end $$;
drop trigger if exists trg_audit_units on public.units;
create trigger trg_audit_units after update on public.units for each row execute function public._audit_price_cost();
drop trigger if exists trg_audit_skus_cost on public.skus;
create trigger trg_audit_skus_cost after update of cost on public.skus for each row execute function public._audit_price_cost();

create or replace function public._lock_unit_ratio() returns trigger
language plpgsql set search_path = public, pg_temp as $$
begin
  if new.ratio is distinct from old.ratio and exists (select 1 from public.doc_lines where unit_id = old.id) then
    raise exception 'หน่วย "%" มีประวัติขาย/รับแล้ว แก้อัตราส่วนไม่ได้ (สร้างหน่วยใหม่แทน)', old.name;
  end if;
  return new;
end $$;
drop trigger if exists trg_lock_unit_ratio on public.units;
create trigger trg_lock_unit_ratio before update of ratio on public.units for each row execute function public._lock_unit_ratio();

-- ทดสอบ post_doc แบบ rollback: ทำขาย → ส่งซ้ำ → กลับรายการ แล้วย้อนทุกอย่าง ไม่ทิ้งเอกสารในฐานข้อมูล
create or replace function public.selftest_post_doc() returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  u app_users; sk skus; un units; v_cid text := 'selftest-' || gen_random_uuid()::text;
  v_before numeric; v_after numeric; v_final numeric; s jsonb; dup jsonb; v jsonb; v_result jsonb; v_lines jsonb;
begin
  select * into u from _me();
  if u.id is null or u.role <> 'OWNER' then raise exception 'เฉพาะเจ้าของเท่านั้น'; end if;
  select * into sk from skus where active and stock >= 1 and exists (select 1 from units where sku_id = skus.id and ratio = 1) order by id limit 1;
  if sk.id is null then raise exception 'ไม่พบสินค้าที่มีสต็อก ≥ 1 สำหรับทดสอบ'; end if;
  select * into un from units where sku_id = sk.id and ratio = 1 limit 1;
  v_lines := jsonb_build_array(jsonb_build_object('sku_id', sk.id, 'unit_id', un.id, 'qty', 1));
  begin
    v_before := sk.stock;
    s := post_doc(v_cid, 'SALE', null, 0, 'CASH', null, v_lines);
    select stock into v_after from skus where id = sk.id;
    dup := post_doc(v_cid, 'SALE', null, 0, 'CASH', null, v_lines);
    v := post_doc(v_cid || '-void', 'VOID', null, 0, 'CASH', null, '[]'::jsonb, (s->>'id')::uuid);
    select stock into v_final from skus where id = sk.id;
    v_result := jsonb_build_object('sku', sk.code, 'before', v_before, 'afterSale', v_after, 'afterVoid', v_final,
      'dup', coalesce((dup->>'dup')::boolean, false),
      'ok', v_after = v_before - 1 and v_final = v_before and coalesce((dup->>'dup')::boolean, false));
    raise exception 'SELFTEST:%', v_result::text;
  exception when others then
    if sqlerrm like 'SELFTEST:%' then return substr(sqlerrm, 10)::jsonb; end if;
    raise;
  end;
end $$;


drop function if exists upsert_product_item(uuid, text, text, text, text, text, numeric, numeric, numeric, numeric, text, text);
create or replace function upsert_product_item(
  p_sku_id uuid default null, p_group_code text default null, p_name text default '', p_variant text default '',
  p_barcode text default null, p_base_unit text default 'ชิ้น', p_cost numeric default 0, p_price numeric default 0,
  p_stock numeric default null, p_min_stock numeric default 0, p_category text default null, p_image_url text default null,
  p_sku_code text default null, p_strict boolean default false
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  u app_users; v_prod_id uuid; v_sku_id uuid; v_cat_id uuid; v_delta numeric;
  v_clean_bc text := nullif(trim(p_barcode), '');
  v_clean_gcode text := nullif(trim(p_group_code), '');
  v_clean_name text := trim(p_name);
  v_clean_cat text := nullif(trim(p_category), '');
  v_clean_code text := nullif(trim(p_sku_code), '');
  v_variant text := coalesce(trim(p_variant), '');
  v_unit text := coalesce(nullif(trim(p_base_unit), ''), 'ชิ้น');
begin
  select * into u from _me();
  if u.id is null or not can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์จัดการสินค้า'; end if;
  if v_clean_name = '' then raise exception 'ต้องระบุชื่อสินค้า'; end if;

  if v_clean_cat is not null then
    select id into v_cat_id from categories where lower(name) = lower(v_clean_cat) or lower(code) = lower(v_clean_cat) limit 1;
    if v_cat_id is null then
      insert into categories(name, sort) values (v_clean_cat, (select coalesce(max(sort), 0) + 1 from categories)) returning id into v_cat_id;
    end if;
  end if;

  if p_sku_id is not null then
    -- แก้ไขรายการเดิม: ไม่เปลี่ยนชื่อกลุ่ม (ชื่อกลุ่มแก้ผ่านหน้าแก้ไขกลุ่ม) เพื่อไม่กระทบรายการอื่นในกลุ่ม
    select product_id into v_prod_id from skus where id = p_sku_id;
    if v_prod_id is null then raise exception 'ไม่พบรายการสินค้า'; end if;
    v_sku_id := p_sku_id;
  else
    if v_clean_bc is not null then
      select id, product_id into v_sku_id, v_prod_id from skus where barcode = v_clean_bc limit 1;
      if v_sku_id is not null and p_strict then
        raise exception 'บาร์โค้ด % มีอยู่แล้ว (รหัส %)', v_clean_bc, (select code from skus where id = v_sku_id);
      end if;
    end if;
    if v_sku_id is null then
      if v_clean_gcode is not null then
        select id into v_prod_id from products where lower(code) = lower(v_clean_gcode) order by id limit 1;
      end if;
      if v_prod_id is null then
        select id into v_prod_id from products where lower(name) = lower(v_clean_name) order by id limit 1;
      end if;
      if v_prod_id is not null then
        -- ชื่อ+รุ่น/ขนาดซ้ำในกลุ่มเดียวกัน: นำเข้าซ้ำจะอัปเดตแทนสร้างใหม่ (idempotent)
        select id into v_sku_id from skus where product_id = v_prod_id and lower(variant) = lower(v_variant) limit 1;
        if v_sku_id is not null and p_strict then
          raise exception 'มีสินค้า "%" รุ่น/ขนาด "%" อยู่ในกลุ่มนี้แล้ว', v_clean_name, v_variant;
        end if;
      end if;
    end if;
  end if;

  if v_sku_id is not null then
    if nullif(trim(p_image_url), '') is not null then
      update products set image_url = trim(p_image_url) where id = v_prod_id;
    end if;
    update skus set variant = v_variant, barcode = coalesce(v_clean_bc, barcode), base_unit = v_unit,
                    cost = greatest(coalesce(p_cost, 0), 0), min_stock = greatest(coalesce(p_min_stock, 0), 0)
     where id = v_sku_id;
    update units set name = v_unit, price = greatest(coalesce(p_price, 0), 0) where sku_id = v_sku_id and ratio = 1;
  else
    if v_prod_id is null then
      insert into products(code, name, image_url) values (v_clean_gcode, v_clean_name, nullif(trim(p_image_url), '')) returning id into v_prod_id;
    elsif nullif(trim(p_image_url), '') is not null then
      update products set image_url = trim(p_image_url) where id = v_prod_id;
    end if;
    insert into skus(product_id, variant, barcode, base_unit, cost, min_stock)
      values (v_prod_id, v_variant, v_clean_bc, v_unit, greatest(coalesce(p_cost, 0), 0), greatest(coalesce(p_min_stock, 0), 0))
      returning id into v_sku_id;
    insert into units(sku_id, name, ratio, price) values (v_sku_id, v_unit, 1, greatest(coalesce(p_price, 0), 0));
    if v_clean_code is not null then perform public.set_sku_code(v_sku_id, v_clean_code); end if;
  end if;

  if v_cat_id is not null then
    insert into product_categories(product_id, category_id) values (v_prod_id, v_cat_id) on conflict do nothing;
  end if;

  if p_stock is not null then
    select p_stock - stock into v_delta from skus where id = v_sku_id;
    if v_delta <> 0 then
      insert into stock_moves(sku_id, qty, reason, note, created_by) values (v_sku_id, v_delta, 'IMPORT', 'ตั้งค่า/นำเข้าสินค้า', u.id);
    end if;
  end if;

  return (select jsonb_build_object('id', s.id, 'code', s.code, 'barcode', s.barcode, 'group_code', p.code)
            from skus s join products p on p.id = s.product_id where s.id = v_sku_id);
end $$;

create or replace function public.catalog_snapshot()
returns jsonb
language sql
stable
security invoker
set search_path = public, pg_temp
as $$
  select jsonb_build_object(
    'p', coalesce((select jsonb_agg(jsonb_build_object(
      'id', id, 'code', code, 'name', name, 'image_url', image_url
    ) order by id) from public.products), '[]'::jsonb),
    's', coalesce((select jsonb_agg(jsonb_build_object(
      'id', id, 'product_id', product_id, 'seq', seq, 'code', code,
      'variant', variant, 'barcode', barcode, 'base_unit', base_unit,
      'cost', case when public.can_do('STOCK_ADJ') then cost else 0 end, 'stock', stock, 'min_stock', min_stock, 'active', active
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
$$;

create or replace function public._check_delete_pin(p_pin text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions, pg_temp
as $$
declare v_pin jsonb; v_state jsonb; v_fails integer; v_until timestamptz; v_ok boolean := false;
begin
  -- ทำให้การลองรหัสเรียงทีละครั้ง ยิงขนานเพื่อเลี่ยงตัวนับไม่ได้
  perform pg_advisory_xact_lock(hashtextextended('delete_pin', 0));
  select value into v_pin from public.app_secrets where key = 'delete_pin';
  if v_pin is null then return jsonb_build_object('ok', false, 'reason', 'no_pin'); end if;
  select value into v_state from public.app_secrets where key = 'delete_pin_state';
  v_fails := coalesce((v_state->>'fails')::integer, 0);
  v_until := nullif(v_state->>'locked_until', '')::timestamptz;
  if v_until is not null and v_until > now() then
    return jsonb_build_object('ok', false, 'reason', 'locked', 'locked_until', v_until);
  end if;
  if p_pin is not null then
    if v_pin->>'bcrypt' is not null then
      v_ok := crypt(p_pin, v_pin->>'bcrypt') = v_pin->>'bcrypt';
    else   -- รูปแบบเดิม (sha256): ตรวจแล้วอัปเกรดเป็น bcrypt อัตโนมัติ
      v_ok := public._pin_hash(v_pin->>'salt', p_pin) = v_pin->>'hash';
      if v_ok then
        update public.app_secrets set value = jsonb_build_object('bcrypt', crypt(p_pin, gen_salt('bf', 10))) where key = 'delete_pin';
      end if;
    end if;
  end if;
  if v_ok then
    insert into public.app_secrets(key, value) values ('delete_pin_state', '{"fails":0}'::jsonb)
      on conflict (key) do update set value = excluded.value;
    return jsonb_build_object('ok', true);
  end if;
  v_fails := v_fails + 1;
  if v_fails >= 5 then
    insert into public.app_secrets(key, value)
      values ('delete_pin_state', jsonb_build_object('fails', 0, 'locked_until', now() + interval '15 minutes'))
      on conflict (key) do update set value = excluded.value;
    return jsonb_build_object('ok', false, 'reason', 'locked', 'locked_until', now() + interval '15 minutes');
  end if;
  insert into public.app_secrets(key, value) values ('delete_pin_state', jsonb_build_object('fails', v_fails))
    on conflict (key) do update set value = excluded.value;
  return jsonb_build_object('ok', false, 'reason', 'bad_pin', 'remaining', 5 - v_fails);
end;
$$;

create or replace function public.set_delete_pin(p_new text, p_old text default null)
returns jsonb
language plpgsql security definer
set search_path = public, extensions, pg_temp
as $$
declare u public.app_users; v_check jsonb;
begin
  select * into u from public._me();
  if u.id is null or u.role <> 'OWNER' then raise exception 'เฉพาะเจ้าของเท่านั้น'; end if;
  if p_new is null or p_new !~ '^[0-9]{6,12}$' then raise exception 'PIN ต้องเป็นตัวเลข 6-12 หลัก'; end if;
  if exists (select 1 from public.app_secrets where key = 'delete_pin') then
    v_check := public._check_delete_pin(p_old);
    if not coalesce((v_check->>'ok')::boolean, false) then return v_check; end if;
  end if;
  insert into public.app_secrets(key, value)
    values ('delete_pin', jsonb_build_object('bcrypt', crypt(p_new, gen_salt('bf', 10))))
    on conflict (key) do update set value = excluded.value;
  insert into public.app_secrets(key, value) values ('delete_pin_state', '{"fails":0}'::jsonb)
    on conflict (key) do update set value = excluded.value;
  insert into public.audit_logs(user_id, action, detail) values (u.id, 'SET_DELETE_PIN', '{}'::jsonb);
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.force_delete_skus(p_ids uuid[], p_pin text)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  u public.app_users; v_check jsonb; v_ids uuid[]; v_pids uuid[];
  n_doc integer; n_po integer; n_moves integer; n_docs integer; v_deleted integer; v_codes jsonb;
begin
  select * into u from public._me();
  if u.id is null or u.role <> 'OWNER' then raise exception 'เฉพาะเจ้าของเท่านั้น'; end if;
  if coalesce(cardinality(p_ids), 0) = 0 then
    return jsonb_build_object('ok', true, 'deleted', 0);
  end if;
  if cardinality(p_ids) > 1000 then raise exception 'ลบครั้งละไม่เกิน 1,000 รายการ'; end if;

  v_check := public._check_delete_pin(p_pin);
  if not coalesce((v_check->>'ok')::boolean, false) then return v_check; end if;

  select coalesce(array_agg(id order by id), '{}') into v_ids
    from (select id from public.skus where id = any(p_ids) order by id for update) x;
  if cardinality(v_ids) = 0 then return jsonb_build_object('ok', true, 'deleted', 0); end if;

  select coalesce(jsonb_agg(code), '[]') into v_codes
    from (select code from public.skus where id = any(v_ids) order by code limit 50) c;
  select count(distinct doc_id) into n_docs from public.doc_lines where sku_id = any(v_ids);

  select coalesce(array_agg(distinct product_id), '{}') into v_pids from public.skus where id = any(v_ids);
  -- เก็บสำเนาก่อนลบ เพื่อกู้ข้อมูลย้อนหลังได้ (เฉพาะฐานข้อมูล ไม่แสดงในแอป)
  insert into public.deleted_sku_history(deleted_by, sku, units, doc_lines, stock_moves)
  select u.id, to_jsonb(s),
         (select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) from public.units x where x.sku_id = s.id),
         (select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) from public.doc_lines x where x.sku_id = s.id),
         (select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) from public.stock_moves x where x.sku_id = s.id)
    from public.skus s where s.id = any(v_ids);

  -- บรรทัดเอกสารอื่นที่อ้างบรรทัดใบสั่งซื้อของสินค้านี้ → ตัดการอ้างอิง
  update public.doc_lines set po_line_id = null
   where po_line_id in (select id from public.po_lines where sku_id = any(v_ids))
     and not (sku_id = any(v_ids));
  delete from public.doc_lines where sku_id = any(v_ids);   get diagnostics n_doc = row_count;
  delete from public.po_lines  where sku_id = any(v_ids);   get diagnostics n_po = row_count;
  delete from public.stock_moves where sku_id = any(v_ids); get diagnostics n_moves = row_count;
  delete from public.units where sku_id = any(v_ids);
  delete from public.skus  where id = any(v_ids);           get diagnostics v_deleted = row_count;
  delete from public.products p where p.id = any(v_pids) and not exists (select 1 from public.skus s where s.product_id = p.id);

  insert into public.audit_logs(user_id, action, detail)
  values (u.id, 'FORCE_DELETE_SKUS', jsonb_build_object(
    'requested', cardinality(p_ids), 'deleted', v_deleted,
    'doc_lines_removed', n_doc, 'po_lines_removed', n_po, 'stock_moves_removed', n_moves,
    'documents_affected', n_docs, 'sample_codes', v_codes));
  return jsonb_build_object('ok', true, 'deleted', v_deleted, 'doc_lines', n_doc, 'po_lines', n_po,
    'stock_moves', n_moves, 'documents', n_docs);
end;
$$;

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
  -- 1.3.0: อนุญาต restore ข้ามโปรเจกต์ (กู้ภัย) ผู้ใช้เดิมที่ไม่มีในระบบนี้จะถูกผูกเข้ากับเจ้าของที่กำลัง restore

  select value #>> '{}' into v_schema_version
    from public.settings where key = 'schema_version';
  if coalesce(v_schema_version, '') = ''
     or split_part(coalesce(p_payload->>'schemaVersion', ''), '.', 1) <> split_part(v_schema_version, '.', 1) then
    raise exception 'Schema Version ของ Backup ไม่ตรงกับฐานข้อมูลปัจจุบัน';
  end if;

  if p_payload->'tables' is distinct from '["products","categories","parties","skus","units","product_categories","shifts","purchase_orders","po_lines","docs","doc_lines","payments","stock_moves"]'::jsonb then
    raise exception 'รายการตารางใน Backup ไม่ครบหรือไม่ตรงตามที่ระบบอนุญาต';
  end if;
  if jsonb_typeof(p_payload->'data') <> 'object' then
    raise exception 'ไม่พบข้อมูลตารางใน Backup';
  end if;

  foreach v_table in array array[
    'products','categories','parties','skus','units','product_categories',
    'shifts','purchase_orders','po_lines','docs','doc_lines','payments','stock_moves'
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
  delete from public.shifts;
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
  insert into public.shifts
    select * from jsonb_populate_recordset(null::public.shifts, public._remap_users(p_payload->'data'->'shifts', 'user_id', v_user.id));
  insert into public.purchase_orders
    select * from jsonb_populate_recordset(null::public.purchase_orders, public._remap_users(p_payload->'data'->'purchase_orders', 'created_by', v_user.id));
  insert into public.po_lines
    select * from jsonb_populate_recordset(null::public.po_lines, p_payload->'data'->'po_lines');

  -- docs.ref_doc is self-referencing; insert documents first, then restore the links.
  select coalesce(jsonb_agg(value - 'ref_doc'), '[]'::jsonb)
    into v_docs_without_ref
    from jsonb_array_elements(public._remap_users(p_payload->'data'->'docs', 'user_id', v_user.id));
  insert into public.docs
    select * from jsonb_populate_recordset(null::public.docs, v_docs_without_ref);
  update public.docs d
     set ref_doc = x.ref_doc
    from jsonb_to_recordset(p_payload->'data'->'docs') as x(id uuid, ref_doc uuid)
   where d.id = x.id and x.ref_doc is not null;

  insert into public.doc_lines
    select * from jsonb_populate_recordset(null::public.doc_lines, p_payload->'data'->'doc_lines');
  insert into public.payments
    select * from jsonb_populate_recordset(null::public.payments, public._remap_users(p_payload->'data'->'payments', 'user_id', v_user.id));

  -- stock_moves uses GENERATED ALWAYS identity and has an AFTER INSERT trigger that changes skus.stock.
  insert into public.stock_moves overriding system value
    select * from jsonb_populate_recordset(null::public.stock_moves, public._remap_users(p_payload->'data'->'stock_moves', 'created_by', v_user.id));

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
    'shifts', jsonb_array_length(p_payload->'data'->'shifts'),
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

revoke all on function post_doc(text, text, uuid, numeric, text, numeric, jsonb, uuid, uuid, text, timestamptz) from public, anon;
grant execute on function post_doc(text, text, uuid, numeric, text, numeric, jsonb, uuid, uuid, text, timestamptz) to authenticated;
revoke all on function upsert_product_item(uuid, text, text, text, text, text, numeric, numeric, numeric, numeric, text, text, text, boolean) from public, anon;
grant execute on function upsert_product_item(uuid, text, text, text, text, text, numeric, numeric, numeric, numeric, text, text, text, boolean) to authenticated;
revoke all on function adjust_stock_delta(text, uuid, numeric, text) from public, anon;
grant execute on function adjust_stock_delta(text, uuid, numeric, text) to authenticated;
revoke all on function public.selftest_post_doc() from public, anon;
grant execute on function public.selftest_post_doc() to authenticated;
revoke all on function public._remap_users(jsonb, text, uuid) from public, anon, authenticated;
revoke all on function public.set_delete_pin(text, text) from public, anon;
grant execute on function public.set_delete_pin(text, text) to authenticated;
revoke all on function public._check_delete_pin(text) from public, anon, authenticated;
revoke all on function public.force_delete_skus(uuid[], text) from public, anon;
grant execute on function public.force_delete_skus(uuid[], text) to authenticated;
revoke all on function public.restore_business_backup(jsonb) from public, anon, authenticated;
grant execute on function public.restore_business_backup(jsonb) to authenticated;
revoke all on function public.catalog_snapshot() from public, anon;
grant execute on function public.catalog_snapshot() to authenticated;


insert into public.settings(key, value) values ('schema_version', '"1.3.0"'::jsonb)
  on conflict (key) do update set value = excluded.value;
notify pgrst, 'reload schema';
commit;
