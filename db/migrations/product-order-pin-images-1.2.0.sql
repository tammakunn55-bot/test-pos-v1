-- SMART-POS DB patch 1.2.0
--  1) เรียงสินค้าในกลุ่มตามขนาด (1/2 < 3/4 < 1 < 1-1/4 < 2, 4 หุน = 1/2 นิ้ว) แล้วจัดรหัสให้เรียงตามนั้น
--     รหัสกลุ่ม = รหัสกลุ่ม + ลำดับ 2 หลัก (เหมือนที่ trigger สร้างให้สินค้าใหม่) และตั้ง skus.seq ให้ตรงกัน
--  2) PIN ยืนยันการลบสินค้ารวมประวัติ (เฉพาะ OWNER) เก็บแบบแฮช+salt ในตารางที่ผู้ใช้อ่านตรงไม่ได้
--  3) นโยบาย Storage: อัปโหลดทับ (upsert) และลบรูปเดิมใน bucket product-images
-- รันซ้ำได้

begin;

-- ===== 1. ขนาดสำหรับเรียง (พอร์ตจาก POSProductSearch.sizeKey) =====
create or replace function public.sku_size_key(p_text text)
returns numeric
language plpgsql immutable
set search_path = public, pg_temp
as $$
declare t text; m text[];
begin
  t := translate(lower(coalesce(p_text, '')), '๐๑๒๓๔๕๖๗๘๙', '0123456789');
  t := regexp_replace(t, '[\u200b-\u200d\u2060\ufeff"''“”‘’″′`]', '', 'g');
  t := regexp_replace(t, '\s+', ' ', 'g');
  m := regexp_match(t, '(\d+)\s*-\s*(\d+)/(\d+)');
  if m is not null then
    if m[3]::numeric = 0 then return null; end if;
    return m[1]::numeric + m[2]::numeric / m[3]::numeric;
  end if;
  m := regexp_match(t, '(\d+(?:\.\d+)?)\s*หุน');
  if m is not null then return m[1]::numeric / 8; end if;
  m := regexp_match(t, '(\d+)/(\d+)');
  if m is not null then
    if m[2]::numeric = 0 then return null; end if;
    return m[1]::numeric / m[2]::numeric;
  end if;
  m := regexp_match(t, '(\d+(?:\.\d+)?)');
  if m is not null then return m[1]::numeric; end if;
  return null;   -- ไม่มีตัวเลข: เรียงไว้ท้ายกลุ่ม
end $$;
grant execute on function public.sku_size_key(text) to authenticated;

drop function if exists public._sku_recode_rows(text);
create or replace function public._sku_recode_rows(p_mode text)
returns table(id uuid, new_code text, group_no integer)
language sql stable security invoker
set search_path = public, pg_temp
as $$
  with base as (
    select s.id, s.product_id, p.code as group_code,
      coalesce(cat.code, 'UNCAT') as category_code,
      coalesce(cat.category_id::text, 'uncategorized') as category_id,
      row_number() over (order by lower(p.name), public.sku_size_key(s.variant) nulls last, lower(coalesce(s.variant,'')), s.id) as global_no,
      row_number() over (partition by s.product_id order by public.sku_size_key(s.variant) nulls last, lower(coalesce(s.variant,'')), s.id) as group_no,
      row_number() over (partition by coalesce(cat.category_id::text,'uncategorized') order by lower(p.name), public.sku_size_key(s.variant) nulls last, lower(coalesce(s.variant,'')), s.id) as category_no
    from public.skus s
    join public.products p on p.id = s.product_id
    left join lateral (
      select c.id as category_id, c.code
      from public.product_categories pc join public.categories c on c.id = pc.category_id
      where pc.product_id = p.id
      order by c.sort, c.name, c.id limit 1
    ) cat on true
  ), normalized as (
    select b.*,
      coalesce(nullif(regexp_replace(upper(coalesce(b.group_code,'')), '[^A-Z0-9]', '', 'g'),''), 'G') as gp,
      coalesce(nullif(regexp_replace(upper(coalesce(b.category_code,'')), '[^A-Z0-9]', '', 'g'),''), 'CAT') as cp
    from base b
  ), prefix_counts as (
    select cp, count(distinct category_id) as cp_collisions from normalized group by cp
  ), group_prefix_counts as (
    select gp, count(distinct product_id) as gp_collisions from normalized group by gp
  ), prefixes as (
    select n.*, pc.cp_collisions, gc.gp_collisions
    from normalized n join prefix_counts pc using (cp) join group_prefix_counts gc using (gp)
  )
  select p.id,
    case upper(p_mode)
      when 'GLOBAL' then 'P' || lpad(p.global_no::text, 6, '0')
      -- รหัสกลุ่ม + ลำดับ 2 หลักขึ้นไป (G0001 + 01 = G000101) ตรงกับ trg_sku_code
      when 'GROUP' then p.gp
        || case when p.gp_collisions > 1 then '-' || left(replace(p.product_id::text,'-',''),8) || '-' else '' end
        || case when p.group_no < 100 then lpad(p.group_no::text, 2, '0') else p.group_no::text end
      when 'CATEGORY' then p.cp || case when p.cp_collisions > 1 then '-' || left(replace(p.category_id,'-',''),8) else '' end || '-' || lpad(p.category_no::text, 4, '0')
      else null
    end as new_code,
    p.group_no::integer
  from prefixes p;
$$;
revoke all on function public._sku_recode_rows(text) from public, anon;
grant execute on function public._sku_recode_rows(text) to authenticated;

create or replace function public.preview_sku_recode(p_mode text)
returns jsonb
language plpgsql stable security invoker
set search_path = public, pg_temp
as $$
declare v_count integer; v_samples jsonb;
begin
  if upper(coalesce(p_mode,'')) not in ('GLOBAL','GROUP','CATEGORY') then
    raise exception 'รูปแบบรหัสสินค้าไม่ถูกต้อง';
  end if;
  select count(*) into v_count from public._sku_recode_rows(upper(p_mode));
  select coalesce(jsonb_agg(x), '[]'::jsonb) into v_samples from (
    select jsonb_build_object('id', s.id, 'old_code', s.code, 'new_code', r.new_code,
      'name', p.name, 'variant', s.variant) as x
    from public._sku_recode_rows(upper(p_mode)) r
    join public.skus s on s.id = r.id
    join public.products p on p.id = s.product_id
    order by lower(p.name), public.sku_size_key(s.variant) nulls last, lower(coalesce(s.variant,'')), s.id limit 30
  ) q;
  return jsonb_build_object('mode', upper(p_mode), 'total', v_count, 'samples', v_samples);
end;
$$;
grant execute on function public.preview_sku_recode(text) to authenticated;

create or replace function public.recode_skus(p_mode text, p_confirm text)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_count integer; v_uid uuid;
begin
  if not public.can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์จัดการรหัสสินค้า'; end if;
  if p_confirm is distinct from 'ยืนยันสร้างรหัสสินค้าใหม่' then raise exception 'คำยืนยันไม่ถูกต้อง'; end if;
  if upper(coalesce(p_mode,'')) not in ('GLOBAL','GROUP','CATEGORY') then raise exception 'รูปแบบรหัสสินค้าไม่ถูกต้อง'; end if;
  perform pg_advisory_xact_lock(hashtext('smart_pos_recode_skus'));
  perform 1 from public.skus order by id for update;
  if exists (
    select new_code from public._sku_recode_rows(upper(p_mode)) group by new_code having count(*) > 1
  ) then raise exception 'รูปแบบรหัสที่เลือกทำให้เกิดรหัสซ้ำ กรุณาเลือกรูปแบบอื่น'; end if;
  select count(*) into v_count from public.skus;
  if v_count = 0 then return jsonb_build_object('updated',0,'mode',upper(p_mode)); end if;
  -- Move all current codes aside first to avoid unique-index collisions during swaps.
  update public.skus set code = '~RECODE~' || id::text;
  -- seq = ลำดับในกลุ่มตามขนาด: สินค้าที่เพิ่มทีหลังจะต่อจากลำดับสุดท้ายได้ถูกต้อง
  update public.skus s set code = r.new_code, seq = r.group_no
  from public._sku_recode_rows(upper(p_mode)) r where r.id = s.id;
  select id into v_uid from public.app_users where auth_id = auth.uid() and active;
  insert into public.audit_logs(user_id, action, detail)
  values (v_uid, 'RECODE_SKU_CODES', jsonb_build_object('mode', upper(p_mode), 'updated', v_count,
    'preserved', 'SKU UUID, stock, barcodes, document history and stock movement history'));
  return jsonb_build_object('updated',v_count,'mode',upper(p_mode));
end;
$$;
revoke all on function public.recode_skus(text,text) from public, anon;
grant execute on function public.recode_skus(text,text) to authenticated;

-- ===== 2. PIN ลบสินค้ารวมประวัติ =====
-- ตารางความลับ: เปิด RLS และไม่มี policy + เพิกถอนสิทธิ์ทั้งหมด → อ่าน/เขียนได้เฉพาะฟังก์ชัน security definer
create table if not exists public.app_secrets (key text primary key, value jsonb not null);
alter table public.app_secrets enable row level security;
revoke all on public.app_secrets from public, anon, authenticated;

create or replace function public._pin_hash(p_salt text, p_pin text)
returns text language sql immutable
set search_path = public, pg_temp
as $$ select encode(sha256(convert_to(p_salt || ':' || p_pin, 'UTF8')), 'hex') $$;
revoke all on function public._pin_hash(text, text) from public, anon, authenticated;

-- ตรวจ PIN พร้อมนับครั้งที่ผิด (5 ครั้ง → ล็อก 15 นาที)
-- ไม่ใช้ raise exception เมื่อผิด เพราะ exception จะ rollback ตัวนับ จึงคืนค่า jsonb แทน
create or replace function public._check_delete_pin(p_pin text)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_pin jsonb; v_state jsonb; v_fails integer; v_until timestamptz;
begin
  select value into v_pin from public.app_secrets where key = 'delete_pin';
  if v_pin is null then return jsonb_build_object('ok', false, 'reason', 'no_pin'); end if;
  select value into v_state from public.app_secrets where key = 'delete_pin_state';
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

create or replace function public.delete_pin_status()
returns jsonb
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
declare u public.app_users; v_state jsonb;
begin
  select * into u from public._me();
  if u.id is null or u.role <> 'OWNER' then raise exception 'เฉพาะเจ้าของเท่านั้น'; end if;
  select value into v_state from public.app_secrets where key = 'delete_pin_state';
  return jsonb_build_object(
    'has_pin', exists (select 1 from public.app_secrets where key = 'delete_pin'),
    'locked_until', case when nullif(v_state->>'locked_until','')::timestamptz > now() then v_state->>'locked_until' end);
end;
$$;
revoke all on function public.delete_pin_status() from public, anon;
grant execute on function public.delete_pin_status() to authenticated;

create or replace function public.set_delete_pin(p_new text, p_old text default null)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare u public.app_users; v_check jsonb; v_salt text;
begin
  select * into u from public._me();
  if u.id is null or u.role <> 'OWNER' then raise exception 'เฉพาะเจ้าของเท่านั้น'; end if;
  if p_new is null or p_new !~ '^[0-9]{6,12}$' then raise exception 'PIN ต้องเป็นตัวเลข 6-12 หลัก'; end if;
  if exists (select 1 from public.app_secrets where key = 'delete_pin') then
    v_check := public._check_delete_pin(p_old);
    if not coalesce((v_check->>'ok')::boolean, false) then return v_check; end if;
  end if;
  v_salt := gen_random_uuid()::text;
  insert into public.app_secrets(key, value)
    values ('delete_pin', jsonb_build_object('salt', v_salt, 'hash', public._pin_hash(v_salt, p_new)))
    on conflict (key) do update set value = excluded.value;
  insert into public.app_secrets(key, value) values ('delete_pin_state', '{"fails":0}'::jsonb)
    on conflict (key) do update set value = excluded.value;
  insert into public.audit_logs(user_id, action, detail) values (u.id, 'SET_DELETE_PIN', '{}'::jsonb);
  return jsonb_build_object('ok', true);
end;
$$;
revoke all on function public.set_delete_pin(text, text) from public, anon;
grant execute on function public.set_delete_pin(text, text) to authenticated;

-- ลบสินค้ารวมประวัติ: บิล/ใบรับ/ใบสั่งซื้อเดิมยังอยู่ (ยอดรวมไม่เปลี่ยน) แต่รายการบรรทัดของสินค้านี้ถูกลบ
create or replace function public.force_delete_skus(p_ids uuid[], p_pin text)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  u public.app_users; v_check jsonb; v_ids uuid[];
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

  -- บรรทัดเอกสารอื่นที่อ้างบรรทัดใบสั่งซื้อของสินค้านี้ → ตัดการอ้างอิง
  update public.doc_lines set po_line_id = null
   where po_line_id in (select id from public.po_lines where sku_id = any(v_ids))
     and not (sku_id = any(v_ids));
  delete from public.doc_lines where sku_id = any(v_ids);   get diagnostics n_doc = row_count;
  delete from public.po_lines  where sku_id = any(v_ids);   get diagnostics n_po = row_count;
  delete from public.stock_moves where sku_id = any(v_ids); get diagnostics n_moves = row_count;
  delete from public.units where sku_id = any(v_ids);
  delete from public.skus  where id = any(v_ids);           get diagnostics v_deleted = row_count;
  delete from public.products p where not exists (select 1 from public.skus s where s.product_id = p.id);

  insert into public.audit_logs(user_id, action, detail)
  values (u.id, 'FORCE_DELETE_SKUS', jsonb_build_object(
    'requested', cardinality(p_ids), 'deleted', v_deleted,
    'doc_lines_removed', n_doc, 'po_lines_removed', n_po, 'stock_moves_removed', n_moves,
    'documents_affected', n_docs, 'sample_codes', v_codes));
  return jsonb_build_object('ok', true, 'deleted', v_deleted, 'doc_lines', n_doc, 'po_lines', n_po,
    'stock_moves', n_moves, 'documents', n_docs);
end;
$$;
revoke all on function public.force_delete_skus(uuid[], text) from public, anon;
grant execute on function public.force_delete_skus(uuid[], text) to authenticated;

-- ===== 3. Storage: upsert / ลบรูปเดิม =====
drop policy if exists "pos read product images" on storage.objects;
create policy "pos read product images" on storage.objects
  for select to authenticated
  using (bucket_id = 'product-images');
drop policy if exists "pos update product images" on storage.objects;
create policy "pos update product images" on storage.objects
  for update to authenticated
  using (bucket_id = 'product-images' and public.can_do('STOCK_ADJ'))
  with check (bucket_id = 'product-images' and public.can_do('STOCK_ADJ'));
drop policy if exists "pos delete product images" on storage.objects;
create policy "pos delete product images" on storage.objects
  for delete to authenticated
  using (bucket_id = 'product-images' and public.can_do('STOCK_ADJ'));

insert into public.settings(key, value)
values ('schema_version', '"1.2.0"'::jsonb)
on conflict (key) do update set value = excluded.value;

notify pgrst, 'reload schema';
commit;
