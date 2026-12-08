-- SMART-POS 1.6.3 database patch
-- Run in Supabase SQL Editor after taking a database backup.
-- Safe to rerun; updates only the affected RPCs and schema version.
begin;

create or replace function post_doc(
  p_client_id text, p_type text, p_party uuid default null, p_discount numeric default 0,
  p_pay_method text default 'CASH', p_paid numeric default null, p_lines jsonb default '[]',
  p_ref_doc uuid default null, p_po uuid default null, p_note text default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  u app_users; d docs; ref docs; l jsonb; un units; sk skus; pk parties; po purchase_orders; r record;
  v_shift uuid; v_pl uuid; v_qty numeric; v_bq numeric; v_pr numeric; v_sgn int;
  v_sub numeric := 0; v_disc numeric := greatest(coalesce(p_discount, 0), 0); v_tax numeric; v_tot numeric;
  v_paid numeric; v_cash numeric := 0; v_credit numeric; v_ar numeric; v_rem numeric; v_x numeric;
  v_vat numeric := coalesce((select (value #>> '{}')::numeric from settings where key = 'vat_rate'), 0);
  v_req boolean := coalesce((select (value #>> '{}')::boolean from settings where key = 'require_shift'), false);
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

  select id into v_shift from shifts where user_id = u.id and closed_at is null;
  if v_req and v_shift is null then raise exception 'ต้องเปิดกะก่อนทำรายการ'; end if;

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

  insert into docs(client_id, doc_type, party_id, user_id, shift_id, po_id, ref_doc, pay_method, note)
  values (p_client_id, p_type, p_party, u.id, v_shift, case when p_type = 'RECEIVE' then p_po end, p_ref_doc, p_pay_method, p_note)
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
    if v_x > 0 then
      update docs set paid = paid + v_x where id = r.id;
      insert into payments(batch_id, doc_id, party_id, direction, method, amount, shift_id, user_id, note)
        values (p_batch, r.id, p_party, v_dir, p_method, v_x, v_shift, u.id, p_note);
      v_rem := v_rem - v_x; v_n := v_n + 1;
    end if;
    exit when v_rem <= 0;
  end loop;
  if v_rem > 0 then raise exception 'จัดสรรยอดชำระไม่ครบ กรุณาลองใหม่'; end if;
  insert into audit_logs(user_id, action, detail)
    values (u.id, 'SETTLE_' || v_dir, jsonb_build_object('party', pk.name, 'amount', p_amount));
  return jsonb_build_object('dup', false, 'docs', v_n, 'amount', p_amount, 'remaining', v_due - p_amount);
end $$;

create or replace function public._check_delete_pin(p_pin text)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_pin jsonb; v_state jsonb; v_fails integer; v_until timestamptz;
begin
  select value into v_pin from public.app_secrets where key = 'delete_pin' for share;
  if v_pin is null then return jsonb_build_object('ok', false, 'reason', 'no_pin'); end if;
  insert into public.app_secrets(key, value) values ('delete_pin_state', '{"fails":0}'::jsonb)
    on conflict (key) do nothing;
  select value into v_state from public.app_secrets where key = 'delete_pin_state' for update;
  v_fails := coalesce((v_state->>'fails')::integer, 0);
  v_until := nullif(v_state->>'locked_until', '')::timestamptz;
  if v_until is not null and v_until > now() then
    return jsonb_build_object('ok', false, 'reason', 'locked', 'locked_until', v_until);
  end if;
  if p_pin is not null and public._pin_hash(v_pin->>'salt', p_pin) = v_pin->>'hash' then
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
revoke all on function public._check_delete_pin(text) from public, anon, authenticated;

revoke all on function public.post_doc(text, text, uuid, numeric, text, numeric, jsonb, uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.post_doc(text, text, uuid, numeric, text, numeric, jsonb, uuid, uuid, text) to authenticated;
revoke all on function public.settle_party(text, uuid, numeric, text, text) from public, anon, authenticated;
grant execute on function public.settle_party(text, uuid, numeric, text, text) to authenticated;
revoke all on function public._check_delete_pin(text) from public, anon, authenticated;

-- Ensure the version row exists. UPDATE alone silently affects zero rows on
-- databases where schema_version is missing, leaving the app incompatible.
insert into public.settings(key, value)
values ('schema_version', '"1.2.4"'::jsonb)
on conflict (key) do update set value = excluded.value;
notify pgrst, 'reload schema';
commit;
