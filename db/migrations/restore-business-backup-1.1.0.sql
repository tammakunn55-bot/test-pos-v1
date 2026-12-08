-- SMART-POS V1.3.6: transactional business-data restore for schema 1.2.3.
-- Apply only after reviewing the matching schema.sql. Restore replaces business rows.
begin;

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
     or p_payload->>'schemaFingerprint' is distinct from 'smart-pos-schema-1.2.3-12-table' then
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

notify pgrst, 'reload schema';
commit;
