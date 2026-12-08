-- ============================================================================
-- SMART-POS · ติดตั้ง/อัปเดตฐานข้อมูลเต็ม (รวมทุกไฟล์ตามลำดับ) สำหรับแอป 1.6.2
-- รันซ้ำได้อย่างปลอดภัย: ใช้ได้ทั้งโปรเจกต์ว่างและโปรเจกต์ที่มีข้อมูลอยู่แล้ว
--   - ไม่ลบตาราง/ข้อมูล: ตาราง ดัชนี sequence เป็น "if not exists"
--   - ฟังก์ชัน/วิว "or replace", trigger/policy ลบแล้วสร้างใหม่ให้ตรงกับไฟล์นี้
--   - ค่าตั้งต้น (ชื่อร้าน VAT ฯลฯ) ใช้ "on conflict do nothing" ไม่ทับค่าที่ตั้งไว้
--   - ทั้งไฟล์อยู่ในทรานแซกชันเดียว: ถ้ามี error จะไม่มีอะไรถูกเปลี่ยนเลย
-- ลำดับ: schema-1.1.0 → patch 1.1.1 → rls 1.1.2 → device-presence 1.1.3
--        → catalog-snapshot 1.1.4 → clear-products 1.1.5 → restore-business-backup → product-delete-archive 1.1.6 → product-catalog-maintenance 1.1.7 → sequence-permissions 1.1.8 → recode-confirm-fix 1.1.9 → product-order-pin-images 1.2.0 → regroup-by-name 1.2.1 → health-fix-recode 1.2.2 → upsert-party 1.2.3 → ผูกบัญชีเจ้าของ (OWNER)
-- วิธีใช้: SQL Editor → วางทั้งไฟล์ → Run (แก้อีเมลในหัวข้อ "ผูกบัญชีเจ้าของ" ท้ายไฟล์ก่อน)
-- หมายเหตุ: ไฟล์นี้สร้างจาก tools/build-full-install.py ห้ามแก้ส่วนที่มาจากไฟล์ต้นทางด้วยมือ
-- ============================================================================

begin;


-- ############################################################################
-- ## 1/8 schema-1.1.0 (ตาราง ฟังก์ชัน trigger นโยบายเริ่มต้น)
-- ## ที่มา: db/schema-1.1.0.sql
-- ############################################################################

-- ============================================================================
-- SMART-POS 1.1.0 · สคริปต์ติดตั้งฐานข้อมูลฉบับสมบูรณ์ (Supabase / PostgreSQL 15+)
-- อัปเดต: เพิ่มระบบสร้างรหัสอัตโนมัติ (สินค้า, บาร์โค้ด, หมวดหมู่, ใบสั่งซื้อ, บิล) และระบบนำเข้าสินค้า
-- ============================================================================

-- ===== 1. ตาราง =====
create table if not exists app_users (
  id         uuid primary key default gen_random_uuid(),
  auth_id    uuid not null unique references auth.users(id) on delete cascade,
  email      text,
  name       text not null,
  role       text not null default 'CASHIER' check (role in ('OWNER','MANAGER','CASHIER','VIEWER')),
  flags      text[] not null default '{}',
  active     boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists products (                    -- กลุ่มสินค้า: ชื่อเดียวกัน ต่างยี่ห้อ/สี/ขนาด
  id         uuid primary key default gen_random_uuid(),
  code       text unique,                  -- รหัสหลักของกลุ่ม (สร้างอัตโนมัติ G0001 หากไม่ระบุ)
  name       text not null,
  group_name text,
  image_url  text,
  active     boolean not null default true,
  created_at timestamptz not null default now()
);
create index if not exists products_name_idx on products (name);

create table if not exists skus (                        -- ตัวสินค้าจริง
  id         uuid primary key default gen_random_uuid(),
  product_id uuid not null references products(id) on delete cascade,
  seq        int,                          -- ลำดับในกลุ่ม (เติมอัตโนมัติ)
  code       text unique,                  -- = รหัสหลัก + ลำดับ 2 หลัก (สร้างอัตโนมัติ)
  legacy_sku text,
  variant    text not null default '',     -- ยี่ห้อ/สี/ขนาด
  barcode    text unique,                  -- บาร์โค้ด (สร้างอัตโนมัติ 885... หากไม่ระบุ)
  base_unit  text not null default 'ชิ้น',
  cost       numeric not null default 0 check (cost >= 0),
  stock      numeric not null default 0,
  min_stock  numeric not null default 0,
  active     boolean not null default true
);
create index if not exists skus_product_idx on skus (product_id);

create table if not exists units (                       -- หน่วยขาย/หน่วยย่อย
  id      uuid primary key default gen_random_uuid(),
  sku_id  uuid not null references skus(id) on delete cascade,
  name    text not null,
  ratio   numeric not null default 1 check (ratio > 0),
  price   numeric not null default 0 check (price >= 0),
  barcode text unique
);
create index if not exists units_sku_idx on units (sku_id);

create table if not exists categories (
  id   uuid primary key default gen_random_uuid(),
  code text unique,                        -- รหัสหมวดหมู่ (สร้างอัตโนมัติ CAT-001 หากไม่ระบุ)
  name text not null,
  sort int not null default 0
);
create table if not exists product_categories (
  product_id  uuid references products(id) on delete cascade,
  category_id uuid references categories(id) on delete cascade,
  primary key (product_id, category_id)
);

create table if not exists parties (
  id           uuid primary key default gen_random_uuid(),
  code         text unique,                -- รหัสคู่ค้า (สร้างอัตโนมัติ C0001 / S0001 หากไม่ระบุ)
  kind         text not null default 'CUSTOMER' check (kind in ('CUSTOMER','SUPPLIER')),
  name         text not null,
  phone        text,
  address      text,
  credit_limit numeric not null default 0 check (credit_limit >= 0),
  active       boolean not null default true
);

create table if not exists shifts (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null references app_users(id),
  opened_at     timestamptz not null default now(),
  closed_at     timestamptz,
  open_cash     numeric not null default 0 check (open_cash >= 0),
  counted_cash  numeric,
  expected_cash numeric,
  note          text
);
create unique index if not exists shifts_one_open_per_user on shifts (user_id) where closed_at is null;

create table if not exists purchase_orders (
  id            uuid primary key default gen_random_uuid(),
  client_id     text not null unique,
  po_no         text unique,                -- สร้างอัตโนมัติ PO-YYMMDD-00001 หากไม่ระบุ
  supplier_id   uuid not null references parties(id),
  status        text not null default 'OPEN' check (status in ('OPEN','PARTIAL','RECEIVED','CANCELLED')),
  note          text,
  expected_date date,
  created_by    uuid references app_users(id),
  created_at    timestamptz not null default now()
);
create table if not exists po_lines (
  id           uuid primary key default gen_random_uuid(),
  po_id        uuid not null references purchase_orders(id) on delete cascade,
  sku_id       uuid not null references skus(id),
  unit_id      uuid not null references units(id),
  qty          numeric not null check (qty > 0),
  cost         numeric not null default 0 check (cost >= 0),
  received_qty numeric not null default 0
);
create index if not exists po_lines_po_idx on po_lines (po_id);

create table if not exists docs (
  id         uuid primary key default gen_random_uuid(),
  client_id  text not null unique,
  doc_type   text not null check (doc_type in ('SALE','RECEIVE','RETURN','VOID','OPENING')),
  doc_no     text unique,                  -- สร้างอัตโนมัติ [TYPE]-YYMMDD-00001 หากไม่ระบุ
  party_id   uuid references parties(id),
  user_id    uuid references app_users(id),
  shift_id   uuid references shifts(id),
  po_id      uuid references purchase_orders(id),
  ref_doc    uuid references docs(id),
  voided     boolean not null default false,
  subtotal   numeric not null default 0,
  discount   numeric not null default 0,
  tax        numeric not null default 0,
  total      numeric not null default 0,
  paid       numeric not null default 0,
  cash       numeric not null default 0,
  pay_method text not null default 'CASH' check (pay_method in ('CASH','TRANSFER','CREDIT')),
  note       text,
  created_at timestamptz not null default now()
);
create index if not exists docs_created_idx on docs (created_at desc);
create index if not exists docs_party_idx on docs (party_id);
create index if not exists docs_shift_idx on docs (shift_id);
create index if not exists docs_ref_idx on docs (ref_doc);

create table if not exists doc_lines (
  id          uuid primary key default gen_random_uuid(),
  doc_id      uuid not null references docs(id) on delete cascade,
  sku_id      uuid not null references skus(id),
  unit_id     uuid references units(id),
  po_line_id  uuid references po_lines(id),
  qty         numeric not null check (qty > 0),
  unit_price  numeric not null,
  line_total  numeric not null,
  base_qty    numeric not null,
  cost        numeric not null default 0
);
create index if not exists doc_lines_doc_idx on doc_lines (doc_id);
create index if not exists doc_lines_sku_idx on doc_lines (sku_id);

create table if not exists payments (
  id         uuid primary key default gen_random_uuid(),
  batch_id   text not null,
  doc_id     uuid references docs(id),
  party_id   uuid not null references parties(id),
  direction  text not null check (direction in ('IN','OUT')),
  method     text not null check (method in ('CASH','TRANSFER','CREDIT_NOTE')),
  amount     numeric not null check (amount > 0),
  shift_id   uuid references shifts(id),
  user_id    uuid references app_users(id),
  note       text,
  created_at timestamptz not null default now()
);
create index if not exists payments_batch_idx on payments (batch_id);
create index if not exists payments_doc_idx on payments (doc_id);
create index if not exists payments_shift_idx on payments (shift_id);

create table if not exists stock_moves (
  id         bigint generated always as identity primary key,
  sku_id     uuid not null references skus(id),
  qty        numeric not null,
  doc_id     uuid references docs(id),
  reason     text not null default 'DOC',
  client_id  text unique,
  note       text,
  created_by uuid references app_users(id),
  created_at timestamptz not null default now()
);
create index if not exists stock_moves_sku_idx on stock_moves (sku_id);
create index if not exists stock_moves_doc_idx on stock_moves (doc_id);

create table if not exists settings (key text primary key, value jsonb not null);
create table if not exists audit_logs (
  id         bigint generated always as identity primary key,
  user_id    uuid,
  action     text not null,
  detail     jsonb,
  created_at timestamptz not null default now()
);

create sequence if not exists doc_seq;
create sequence if not exists group_seq;
create sequence if not exists po_seq;
create sequence if not exists cat_seq;
create sequence if not exists party_seq;
create sequence if not exists barcode_seq start 100001;

-- ===== 2. ผู้ใช้และสิทธิ์ =====
create or replace function _me() returns app_users
language sql stable security definer set search_path = public as $$
  select * from app_users where auth_id = auth.uid() and active $$;

create or replace function me() returns jsonb
language sql stable security definer set search_path = public as $$
  select to_jsonb(r) from (select id, name, role, flags, email from _me()) r where r.id is not null $$;

create or replace function can_do(p_flag text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select role in ('OWNER','MANAGER') or p_flag = any(flags) from _me()), false) $$;

create or replace function is_manager() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select role in ('OWNER','MANAGER') from _me()), false) $$;

create or replace function is_staff() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select role <> 'VIEWER' from _me()), false) $$;

create or replace function claim_first_owner(p_name text default 'เจ้าของ') returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'ต้องเข้าสู่ระบบก่อน'; end if;
  lock table app_users in share row exclusive mode;
  if exists (select 1 from app_users) then
    raise exception 'มีผู้ใช้ในระบบแล้ว ให้เจ้าของเพิ่มสิทธิ์ให้';
  end if;
  insert into app_users(auth_id, email, name, role)
    values (auth.uid(), (select lower(email) from auth.users where id = auth.uid()),
            coalesce(nullif(trim(p_name), ''), 'เจ้าของ'), 'OWNER');
  return me();
end $$;

create or replace function set_staff(p_email text, p_name text, p_role text, p_flags text[] default '{}', p_active boolean default true)
returns jsonb language plpgsql security definer set search_path = public as $$
declare u app_users; v_auth uuid;
begin
  select * into u from _me();
  if u.id is null or u.role <> 'OWNER' then raise exception 'เฉพาะเจ้าของเท่านั้น'; end if;
  if p_role not in ('OWNER','MANAGER','CASHIER','VIEWER') then raise exception 'บทบาทไม่ถูกต้อง'; end if;
  select id into v_auth from auth.users where lower(email) = lower(trim(p_email));
  if v_auth is null then raise exception 'ไม่พบอีเมลนี้ใน Authentication (ให้สร้างผู้ใช้ก่อน)'; end if;
  insert into app_users(auth_id, email, name, role, flags, active)
    values (v_auth, lower(trim(p_email)), coalesce(nullif(trim(p_name), ''), trim(p_email)), p_role, coalesce(p_flags, '{}'), p_active)
  on conflict (auth_id) do update
    set email = excluded.email, name = excluded.name, role = excluded.role, flags = excluded.flags, active = excluded.active;
  if not exists (select 1 from app_users where role = 'OWNER' and active) then
    raise exception 'ต้องมีเจ้าของที่ใช้งานอยู่อย่างน้อย 1 คน';
  end if;
  insert into audit_logs(user_id, action, detail)
    values (u.id, 'SET_STAFF', jsonb_build_object('email', lower(trim(p_email)), 'role', p_role, 'active', p_active));
  return jsonb_build_object('ok', true);
end $$;

create or replace function set_setting(p_key text, p_value jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare u app_users;
begin
  select * into u from _me();
  if u.id is null or u.role <> 'OWNER' then raise exception 'เฉพาะเจ้าของเท่านั้น'; end if;
  if p_key = 'vat_rate' then
    if jsonb_typeof(p_value) <> 'number' or (p_value #>> '{}')::numeric < 0 or (p_value #>> '{}')::numeric > 1 then
      raise exception 'vat_rate ต้องเป็นตัวเลข 0-1 (เช่น 0.07)'; end if;
  elsif p_key = 'require_shift' then
    if jsonb_typeof(p_value) <> 'boolean' then raise exception 'require_shift ต้องเป็น true/false'; end if;
  elsif p_key = 'shop' then
    if jsonb_typeof(p_value) <> 'object' then raise exception 'shop ต้องเป็นออบเจ็กต์ {name,address,phone,tax_id}'; end if;
  else
    raise exception 'ไม่รองรับการตั้งค่า: %', p_key;
  end if;
  insert into settings(key, value) values (p_key, p_value)
    on conflict (key) do update set value = excluded.value;
  insert into audit_logs(user_id, action, detail) values (u.id, 'SET_SETTING', jsonb_build_object('key', p_key));
end $$;

-- ===== 3. ระบบสร้างรหัสอัตโนมัติ (Auto-Code Triggers) =====
-- สร้างเลขบาร์โค้ด EAN-13 มาตรฐานไทย (ขึ้นต้น 885 + เลข 9 หลัก + Check Digit)
create or replace function gen_ean13() returns text language plpgsql as $$
declare
  base12 text;
  s int := 0;
  i int;
  chk int;
  res text;
begin
  loop
    base12 := '885' || lpad((nextval('barcode_seq') % 1000000000)::text, 9, '0');
    s := 0;
    for i in 1..12 loop
      s := s + substring(base12, i, 1)::int * (case when i % 2 = 0 then 3 else 1 end);
    end loop;
    chk := (10 - (s % 10)) % 10;
    res := base12 || chk::text;
    exit when not exists (select 1 from skus where barcode = res)
          and not exists (select 1 from units where barcode = res);
  end loop;
  return res;
end $$;

create or replace function trg_auto_codes() returns trigger language plpgsql as $$
declare c text;
begin
  if tg_table_name = 'products' then
    if coalesce(trim(new.code), '') = '' then
      loop
        c := 'G' || lpad(nextval('group_seq')::text, 4, '0');
        exit when not exists (select 1 from products where code = c);
      end loop;
      new.code := c;
    end if;
  elsif tg_table_name = 'categories' then
    if coalesce(trim(new.code), '') = '' then
      loop
        c := 'CAT-' || lpad(nextval('cat_seq')::text, 3, '0');
        exit when not exists (select 1 from categories where code = c);
      end loop;
      new.code := c;
    end if;
  elsif tg_table_name = 'parties' then
    if coalesce(trim(new.code), '') = '' then
      loop
        c := (case when new.kind = 'SUPPLIER' then 'SUP-' else 'CUS-' end) || lpad(nextval('party_seq')::text, 4, '0');
        exit when not exists (select 1 from parties where code = c);
      end loop;
      new.code := c;
    end if;
  elsif tg_table_name = 'purchase_orders' then
    if coalesce(trim(new.po_no), '') = '' then
      new.po_no := 'PO-' || to_char(now(), 'YYMMDD') || '-' || lpad(nextval('po_seq')::text, 5, '0');
    end if;
  elsif tg_table_name = 'docs' then
    if coalesce(trim(new.doc_no), '') = '' then
      new.doc_no := new.doc_type || '-' || to_char(now(), 'YYMMDD') || '-' || lpad(nextval('doc_seq')::text, 5, '0');
    end if;
  end if;
  return new;
end $$;

drop trigger if exists auto_code_products on products;
create trigger auto_code_products before insert on products for each row execute function trg_auto_codes();
drop trigger if exists auto_code_categories on categories;
create trigger auto_code_categories before insert on categories for each row execute function trg_auto_codes();
drop trigger if exists auto_code_parties on parties;
create trigger auto_code_parties before insert on parties for each row execute function trg_auto_codes();
drop trigger if exists auto_code_po on purchase_orders;
create trigger auto_code_po before insert on purchase_orders for each row execute function trg_auto_codes();
drop trigger if exists auto_code_docs on docs;
create trigger auto_code_docs before insert on docs for each row execute function trg_auto_codes();

create or replace function trg_sku_code() returns trigger language plpgsql as $$
begin
  if new.seq is null then
    select coalesce(max(seq), 0) + 1 into new.seq from skus where product_id = new.product_id;
  end if;
  if coalesce(trim(new.code), '') = '' then
    new.code := (select code from products where id = new.product_id)
                || lpad(new.seq::text, greatest(2, length(new.seq::text)), '0');
  end if;
  if coalesce(trim(new.barcode), '') = '' then
    new.barcode := gen_ean13();
  end if;
  return new;
end $$;
drop trigger if exists sku_code on skus;
create trigger sku_code before insert on skus for each row execute function trg_sku_code();

create or replace function trg_apply_move() returns trigger language plpgsql as $$
begin
  update skus set stock = stock + new.qty where id = new.sku_id;
  return new;
end $$;
drop trigger if exists apply_move on stock_moves;
create trigger apply_move after insert on stock_moves for each row execute function trg_apply_move();

create or replace view stock_check with (security_invoker = true) as
select s.id, s.code, s.stock, coalesce(sum(m.qty), 0) as ledger
from skus s left join stock_moves m on m.sku_id = s.id
group by s.id having s.stock <> coalesce(sum(m.qty), 0);

create or replace view v_open_docs with (security_invoker = true) as
select d.id, d.doc_no, d.doc_type, d.party_id, p.name as party_name, p.kind as party_kind,
       d.total, d.paid, d.total - d.paid as due, d.created_at
from docs d join parties p on p.id = d.party_id
where d.doc_type in ('SALE','RECEIVE','OPENING') and not d.voided and d.total > d.paid;

create or replace view v_balances with (security_invoker = true) as
select p.id as party_id, p.name, p.kind, p.phone, sum(o.due) as balance, count(*) as docs, min(o.created_at) as oldest
from v_open_docs o join parties p on p.id = o.party_id
group by p.id;

-- ===== 4. ฟังก์ชันจัดการสินค้าและนำเข้าสินค้าจำนวนมาก =====
create or replace function upsert_product_item(
  p_sku_id uuid default null,
  p_group_code text default null,
  p_name text default '',
  p_variant text default '',
  p_barcode text default null,
  p_base_unit text default 'ชิ้น',
  p_cost numeric default 0,
  p_price numeric default 0,
  p_stock numeric default null,
  p_min_stock numeric default 0,
  p_category text default null,
  p_image_url text default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  u app_users;
  v_prod_id uuid;
  v_sku_id uuid;
  v_cat_id uuid;
  v_delta numeric;
  v_clean_bc text := nullif(trim(p_barcode), '');
  v_clean_gcode text := nullif(trim(p_group_code), '');
  v_clean_name text := trim(p_name);
  v_clean_cat text := nullif(trim(p_category), '');
begin
  select * into u from _me();
  if u.id is null or not can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์จัดการสินค้า'; end if;
  if v_clean_name = '' then raise exception 'ต้องระบุชื่อสินค้า'; end if;

  -- จัดการหมวดหมู่ (ถ้ามีระบุชื่อหรือรหัสหมวดหมู่)
  if v_clean_cat is not null then
    select id into v_cat_id from categories where lower(name) = lower(v_clean_cat) or lower(code) = lower(v_clean_cat) limit 1;
    if v_cat_id is null then
      insert into categories(name, sort) values (v_clean_cat, (select coalesce(max(sort), 0) + 1 from categories)) returning id into v_cat_id;
    end if;
  end if;

  -- กรณีแก้ไขสินค้าเดิม
  if p_sku_id is not null then
    select product_id into v_prod_id from skus where id = p_sku_id;
    if v_prod_id is null then raise exception 'ไม่พบรายการสินค้า'; end if;
    update products set name = v_clean_name, image_url = coalesce(nullif(trim(p_image_url), ''), image_url) where id = v_prod_id;
    update skus set variant = coalesce(trim(p_variant), ''),
                    barcode = coalesce(v_clean_bc, barcode),
                    base_unit = coalesce(nullif(trim(p_base_unit), ''), 'ชิ้น'),
                    cost = greatest(coalesce(p_cost, 0), 0),
                    min_stock = greatest(coalesce(p_min_stock, 0), 0)
     where id = p_sku_id;
    update units set name = coalesce(nullif(trim(p_base_unit), ''), 'ชิ้น'), price = greatest(coalesce(p_price, 0), 0)
     where sku_id = p_sku_id and ratio = 1;
    v_sku_id := p_sku_id;
  else
    -- ตรวจสอบว่ามีบาร์โค้ดนี้ในระบบแล้วหรือไม่ (ถ้ามีให้อัปเดตแทนการสร้างซ้ำ)
    if v_clean_bc is not null then
      select id, product_id into v_sku_id, v_prod_id from skus where barcode = v_clean_bc limit 1;
    end if;

    if v_sku_id is not null then
      update products set name = v_clean_name, image_url = coalesce(nullif(trim(p_image_url), ''), image_url) where id = v_prod_id;
      update skus set variant = coalesce(trim(p_variant), ''),
                      base_unit = coalesce(nullif(trim(p_base_unit), ''), 'ชิ้น'),
                      cost = greatest(coalesce(p_cost, 0), 0),
                      min_stock = greatest(coalesce(p_min_stock, 0), 0)
       where id = v_sku_id;
      update units set name = coalesce(nullif(trim(p_base_unit), ''), 'ชิ้น'), price = greatest(coalesce(p_price, 0), 0)
       where sku_id = v_sku_id and ratio = 1;
    else
      -- ค้นหาหรือสร้างกลุ่มสินค้า (products)
      if v_clean_gcode is not null then
        select id into v_prod_id from products where lower(code) = lower(v_clean_gcode) limit 1;
      end if;
      if v_prod_id is null then
        select id into v_prod_id from products where lower(name) = lower(v_clean_name) limit 1;
      end if;
      if v_prod_id is null then
        insert into products(code, name, image_url)
          values (v_clean_gcode, v_clean_name, nullif(trim(p_image_url), ''))
          returning id into v_prod_id;
      elsif nullif(trim(p_image_url), '') is not null then
        update products set image_url = trim(p_image_url) where id = v_prod_id;
      end if;

      -- สร้าง SKU ใหม่ (Trigger จะสร้าง code และ barcode อัตโนมัติหากเป็น null)
      insert into skus(product_id, variant, barcode, base_unit, cost, min_stock)
        values (v_prod_id, coalesce(trim(p_variant), ''), v_clean_bc,
                coalesce(nullif(trim(p_base_unit), ''), 'ชิ้น'),
                greatest(coalesce(p_cost, 0), 0), greatest(coalesce(p_min_stock, 0), 0))
        returning id into v_sku_id;

      -- สร้างหน่วยฐานเริ่มต้น
      insert into units(sku_id, name, ratio, price)
        values (v_sku_id, coalesce(nullif(trim(p_base_unit), ''), 'ชิ้น'), 1, greatest(coalesce(p_price, 0), 0));
    end if;
  end if;

  if v_cat_id is not null then
    insert into product_categories(product_id, category_id) values (v_prod_id, v_cat_id) on conflict do nothing;
  end if;

  -- ปรับยอดสต็อกเริ่มต้น (หากมีการระบุจำนวนสต็อก)
  if p_stock is not null then
    select p_stock - stock into v_delta from skus where id = v_sku_id;
    if v_delta <> 0 then
      insert into stock_moves(sku_id, qty, reason, note, created_by)
        values (v_sku_id, v_delta, 'IMPORT', 'ตั้งค่า/นำเข้าสินค้า', u.id);
    end if;
  end if;

  return (select jsonb_build_object('id', s.id, 'code', s.code, 'barcode', s.barcode, 'group_code', p.code)
            from skus s join products p on p.id = s.product_id where s.id = v_sku_id);
end $$;

-- ===== 5. ใบสั่งซื้อ =====
create or replace function po_refresh(p_po uuid) returns void
language plpgsql security definer set search_path = public as $$
declare v_all int; v_done int; v_any numeric;
begin
  update po_lines pl set received_qty =
    coalesce((select sum(dl.base_qty) from doc_lines dl join docs dd on dd.id = dl.doc_id
               where dl.po_line_id = pl.id and dd.doc_type = 'RECEIVE' and not dd.voided), 0)
    / (select ratio from units where id = pl.unit_id)
  where pl.po_id = p_po;
  select count(*), count(*) filter (where received_qty >= qty), coalesce(sum(received_qty), 0)
    into v_all, v_done, v_any from po_lines where po_id = p_po;
  update purchase_orders set status = case when status = 'CANCELLED' then status
                                           when v_all > 0 and v_done = v_all then 'RECEIVED'
                                           when v_any > 0 then 'PARTIAL' else 'OPEN' end
   where id = p_po;
end $$;

create or replace function create_po(p_client_id text, p_supplier uuid, p_lines jsonb, p_note text default null, p_expected date default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare u app_users; po purchase_orders; pk parties; l jsonb; sk skus; un units; v_qty numeric;
begin
  select * into po from purchase_orders where client_id = p_client_id;
  if found then return jsonb_build_object('id', po.id, 'po_no', po.po_no, 'dup', true); end if;
  select * into u from _me();
  if u.id is null or not can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์สั่งซื้อ'; end if;
  select * into pk from parties where id = p_supplier;
  if pk.id is null or pk.kind <> 'SUPPLIER' then raise exception 'ต้องเลือกผู้จำหน่าย'; end if;
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then raise exception 'ไม่มีรายการสินค้า'; end if;
  insert into purchase_orders(client_id, supplier_id, note, expected_date, created_by)
    values (p_client_id, p_supplier, p_note, p_expected, u.id)
    returning * into po;
  for l in select * from jsonb_array_elements(p_lines) loop
    v_qty := (l->>'qty')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'จำนวนต้องมากกว่า 0'; end if;
    select * into sk from skus where id = (l->>'sku_id')::uuid;
    if sk.id is null then raise exception 'ไม่พบสินค้า'; end if;
    select * into un from units where id = nullif(l->>'unit_id', '')::uuid and sku_id = sk.id;
    if un.id is null then raise exception 'หน่วยไม่ถูกต้อง: %', sk.code; end if;
    insert into po_lines(po_id, sku_id, unit_id, qty, cost)
      values (po.id, sk.id, un.id, v_qty, coalesce((l->>'cost')::numeric, sk.cost * un.ratio));
  end loop;
  insert into audit_logs(user_id, action, detail) values (u.id, 'CREATE_PO', jsonb_build_object('po', po.po_no));
  return jsonb_build_object('id', po.id, 'po_no', po.po_no, 'dup', false);
end $$;

create or replace function cancel_po(p_po uuid) returns void
language plpgsql security definer set search_path = public as $$
declare po purchase_orders;
begin
  if not can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์'; end if;
  select * into po from purchase_orders where id = p_po for update;
  if po.id is null then raise exception 'ไม่พบใบสั่งซื้อ'; end if;
  if po.status <> 'OPEN' then raise exception 'ยกเลิกได้เฉพาะใบสั่งซื้อที่ยังไม่มีการรับสินค้า'; end if;
  update purchase_orders set status = 'CANCELLED' where id = p_po;
end $$;

-- ===== 6. บันทึกเอกสาร =====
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

  select id into v_shift from shifts where user_id = u.id and closed_at is null;
  if v_req and v_shift is null then raise exception 'ต้องเปิดกะก่อนทำรายการ'; end if;

  if p_type = 'VOID' then
    select * into ref from docs where id = p_ref_doc for update;
    if ref.id is null or ref.doc_type not in ('SALE','RECEIVE','RETURN') then raise exception 'ไม่พบเอกสารที่จะกลับรายการ'; end if;
    if ref.voided then raise exception 'เอกสารนี้ถูกกลับรายการแล้ว'; end if;
    if exists (select 1 from payments where doc_id = ref.id and method <> 'CREDIT_NOTE')
       or exists (select 1 from payments where batch_id = 'RET:' || ref.id) then
      raise exception 'เอกสารนี้มีการชำระหนี้/หักหนี้แล้ว กลับรายการไม่ได้'; end if;
    p_party := ref.party_id;
    p_lines := (select coalesce(jsonb_agg(jsonb_build_object('sku_id', sku_id, 'unit_id', unit_id, 'qty', qty,
                  'price', unit_price, 'po_line_id', po_line_id)), '[]'::jsonb) from doc_lines where doc_id = ref.id);
  elsif p_type = 'RETURN' and p_ref_doc is not null then
    select * into ref from docs where id = p_ref_doc;
    if ref.id is null or ref.doc_type <> 'SALE' or ref.voided then raise exception 'ใบขายที่อ้างถึงไม่ถูกต้อง'; end if;
    if p_party is null then p_party := ref.party_id; end if;
  end if;

  if p_party is not null then
    select * into pk from parties where id = p_party;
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

    if p_type = 'RETURN' and ref.id is not null and
       v_bq + coalesce((select sum(dl.base_qty) from doc_lines dl join docs dd on dd.id = dl.doc_id
                         where dd.ref_doc = ref.id and dd.doc_type = 'RETURN' and not dd.voided and dl.sku_id = sk.id), 0)
       > coalesce((select sum(base_qty) from doc_lines where doc_id = ref.id and sku_id = sk.id), 0) then
      raise exception 'คืนเกินจำนวนที่ขาย: %', sk.code; end if;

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

-- ===== 7. ชำระหนี้ =====
create or replace function settle_party(p_batch text, p_party uuid, p_amount numeric, p_method text default 'CASH', p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare u app_users; pk parties; r record; v_shift uuid; v_due numeric; v_rem numeric; v_x numeric; v_dir text; v_n int := 0;
begin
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

-- ===== 8. กะและลิ้นชักเงินสด =====
create or replace function open_shift(p_open_cash numeric default 0) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u app_users; sh shifts;
begin
  select * into u from _me();
  if u.id is null or u.role = 'VIEWER' then raise exception 'ไม่มีสิทธิ์เปิดกะ'; end if;
  if exists (select 1 from shifts where user_id = u.id and closed_at is null) then raise exception 'คุณมีกะที่เปิดอยู่แล้ว'; end if;
  insert into shifts(user_id, open_cash) values (u.id, greatest(coalesce(p_open_cash, 0), 0)) returning * into sh;
  return jsonb_build_object('id', sh.id, 'opened_at', sh.opened_at);
end $$;

create or replace function shift_summary(p_shift uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare u app_users; sh shifts; v jsonb;
begin
  select * into u from _me();
  select * into sh from shifts where id = p_shift;
  if u.id is null or sh.id is null then raise exception 'ไม่พบกะ'; end if;
  if sh.user_id <> u.id and not is_manager() then raise exception 'ไม่มีสิทธิ์ดูกะของผู้อื่น'; end if;
  select jsonb_build_object(
    'shift', to_jsonb(sh),
    'sales_count', (select count(*) from docs where shift_id = sh.id and doc_type = 'SALE' and not voided),
    'sales_total', (select coalesce(sum(total), 0) from docs where shift_id = sh.id and doc_type = 'SALE' and not voided),
    'by_method', (select coalesce(jsonb_object_agg(pay_method, t), '{}'::jsonb)
                    from (select pay_method, sum(total) t from docs
                           where shift_id = sh.id and doc_type = 'SALE' and not voided group by 1) x),
    'returns_total', (select coalesce(sum(total), 0) from docs where shift_id = sh.id and doc_type = 'RETURN' and not voided),
    'receives_total', (select coalesce(sum(total), 0) from docs where shift_id = sh.id and doc_type = 'RECEIVE' and not voided),
    'doc_cash', (select coalesce(sum(cash), 0) from docs where shift_id = sh.id),
    'pay_cash', (select coalesce(sum(case direction when 'IN' then amount else -amount end), 0)
                   from payments where shift_id = sh.id and method = 'CASH')
  ) into v;
  return v || jsonb_build_object('expected_cash', sh.open_cash + (v->>'doc_cash')::numeric + (v->>'pay_cash')::numeric);
end $$;

create or replace function close_shift(p_shift uuid, p_counted numeric, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u app_users; sh shifts; v jsonb; v_exp numeric;
begin
  select * into u from _me();
  select * into sh from shifts where id = p_shift for update;
  if u.id is null or sh.id is null then raise exception 'ไม่พบกะ'; end if;
  if sh.user_id <> u.id and not is_manager() then raise exception 'ไม่มีสิทธิ์ปิดกะของผู้อื่น'; end if;
  if sh.closed_at is not null then raise exception 'กะนี้ปิดไปแล้ว'; end if;
  if p_counted is null or p_counted < 0 then raise exception 'ต้องระบุเงินที่นับได้'; end if;
  v := shift_summary(p_shift);
  v_exp := (v->>'expected_cash')::numeric;
  update shifts set closed_at = now(), counted_cash = p_counted, expected_cash = v_exp, note = p_note where id = p_shift;
  insert into audit_logs(user_id, action, detail)
    values (u.id, 'CLOSE_SHIFT', jsonb_build_object('shift', p_shift, 'expected', v_exp, 'counted', p_counted));
  return v || jsonb_build_object('counted_cash', p_counted, 'variance', p_counted - v_exp);
end $$;

-- ===== 9. ปรับสต็อก / หมวดหมู่ / จัดกลุ่มสินค้า =====
create or replace function adjust_stock(p_client_id text, p_sku uuid, p_counted numeric, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u app_users; sk skus; v_delta numeric;
begin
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

create or replace function set_product_categories(p_product uuid, p_cats uuid[]) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์แก้หมวดหมู่'; end if;
  delete from product_categories where product_id = p_product;
  insert into product_categories(product_id, category_id)
    select distinct p_product, c from unnest(coalesce(p_cats, '{}'::uuid[])) c;
end $$;

create or replace function move_skus(p_ids uuid[], p_product uuid) returns int
language plpgsql security definer set search_path = public as $$
declare k int; pc text; r record; n int := 0;
begin
  if not can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์จัดกลุ่มสินค้า'; end if;
  select code into pc from products where id = p_product;
  if pc is null then raise exception 'ไม่พบกลุ่มปลายทาง'; end if;
  select coalesce(max(seq), 0) into k from skus where product_id = p_product;
  for r in select id from skus where id = any(p_ids) and product_id <> p_product order by code loop
    k := k + 1;
    update skus set product_id = p_product, seq = k,
           code = pc || lpad(k::text, greatest(2, length(k::text)), '0')
     where id = r.id;
    n := n + 1;
  end loop;
  insert into audit_logs(user_id, action, detail)
    select id, 'MOVE_SKUS', jsonb_build_object('n', n, 'to', pc) from _me();
  return n;
end $$;

create or replace function create_group(p_name text, p_ids uuid[]) returns uuid
language plpgsql security definer set search_path = public as $$
declare pid uuid; c text;
begin
  if not can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์จัดกลุ่มสินค้า'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'ต้องระบุชื่อกลุ่ม'; end if;
  insert into products(name) values (trim(p_name)) returning id into pid;
  perform move_skus(p_ids, pid);
  return pid;
end $$;

create or replace function remove_from_group(p_ids uuid[]) returns int
language plpgsql security definer set search_path = public as $$
declare r record; pid uuid; n int := 0;
begin
  if not can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์จัดกลุ่มสินค้า'; end if;
  for r in
    select s.id, s.product_id, p.name from skus s join products p on p.id = s.product_id
     where s.id = any(p_ids) and (select count(*) from skus x where x.product_id = s.product_id) > 1
  loop
    pid := create_group(r.name, array[r.id]);
    insert into product_categories(product_id, category_id)
      select pid, category_id from product_categories where product_id = r.product_id;
    n := n + 1;
  end loop;
  return n;
end $$;

-- ===== 10. รายงาน =====
create or replace function report_summary(p_from timestamptz, p_to timestamptz) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  if not is_manager() then raise exception 'ไม่มีสิทธิ์ดูรายงาน'; end if;
  with live as (
    select * from docs where created_at >= p_from and created_at < p_to
       and doc_type in ('SALE','RETURN','RECEIVE') and not voided),
  ln as (
    select l.*, live.doc_type from doc_lines l join live on live.id = l.doc_id)
  select jsonb_build_object(
    'sales',    (select jsonb_build_object('count', count(*), 'subtotal', coalesce(sum(subtotal), 0), 'discount', coalesce(sum(discount), 0),
                   'tax', coalesce(sum(tax), 0), 'total', coalesce(sum(total), 0)) from live where doc_type = 'SALE'),
    'returns',  (select jsonb_build_object('count', count(*), 'subtotal', coalesce(sum(subtotal), 0), 'discount', coalesce(sum(discount), 0),
                   'tax', coalesce(sum(tax), 0), 'total', coalesce(sum(total), 0)) from live where doc_type = 'RETURN'),
    'receives', (select jsonb_build_object('count', count(*), 'total', coalesce(sum(total), 0)) from live where doc_type = 'RECEIVE'),
    'cost_sold', (select coalesce(sum(case doc_type when 'SALE' then cost else -cost end), 0) from ln where doc_type in ('SALE','RETURN')),
    'by_method', (select coalesce(jsonb_object_agg(pay_method, t), '{}'::jsonb)
                    from (select pay_method, sum(total) t from live where doc_type = 'SALE' group by 1) x),
    'by_day',   (select coalesce(jsonb_agg(jsonb_build_object('d', d, 'total', t, 'count', c) order by d), '[]'::jsonb)
                   from (select (created_at at time zone 'Asia/Bangkok')::date d, sum(total) t, count(*) c
                           from live where doc_type = 'SALE' group by 1) x),
    'top',      (select coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb)
                   from (select s.code, p.name, s.variant, sum(ln.base_qty) as qty, sum(ln.line_total) as amount
                           from ln join skus s on s.id = ln.sku_id join products p on p.id = s.product_id
                          where ln.doc_type = 'SALE' group by s.code, p.name, s.variant
                          order by sum(ln.line_total) desc limit 10) x),
    'ar_total', (select coalesce(sum(due), 0) from v_open_docs where party_kind = 'CUSTOMER'),
    'ap_total', (select coalesce(sum(due), 0) from v_open_docs where party_kind = 'SUPPLIER'),
    'stock_value', (select coalesce(sum(stock * cost), 0) from skus where active),
    'low_stock', (select count(*) from skus where active and min_stock > 0 and stock <= min_stock)
  ) into r;
  return r;
end $$;

-- ===== 11. ความปลอดภัยของข้อมูล (RLS) และสิทธิ์เข้าถึง =====
do $$
declare t text;
begin
  foreach t in array array['app_users','products','skus','units','categories','product_categories','parties','shifts',
                           'purchase_orders','po_lines','docs','doc_lines','payments','stock_moves','settings','audit_logs'] loop
    execute format('alter table %I enable row level security', t);
  end loop;
  foreach t in array array['app_users','products','skus','units','categories','product_categories','parties','shifts',
                           'purchase_orders','po_lines','docs','doc_lines','payments','stock_moves','settings'] loop
    execute format('drop policy if exists read_all on %I', t);
    execute format('create policy read_all on %I for select to authenticated using (true)', t);
  end loop;
  foreach t in array array['products','skus','units','categories','product_categories','parties'] loop
    execute format('drop policy if exists write_mgr on %I', t);
    execute format('create policy write_mgr on %I for all to authenticated using (can_do(''STOCK_ADJ'')) with check (can_do(''STOCK_ADJ''))', t);
  end loop;
end $$;
drop policy if exists parties_staff_insert on parties;
create policy parties_staff_insert on parties for insert to authenticated with check (is_staff());
drop policy if exists read_mgr on audit_logs;
create policy read_mgr on audit_logs for select to authenticated using (is_manager());

revoke all on all tables in schema public from anon, authenticated;
grant usage on schema public to authenticated;
grant select on products, skus, units, categories, product_categories, parties, shifts, purchase_orders, po_lines, docs, doc_lines,
                payments, stock_moves, settings, audit_logs, stock_check, v_open_docs, v_balances to authenticated;
grant select (id, auth_id, email, name, role, flags, active, created_at) on app_users to authenticated;
grant insert, update, delete on products, units, categories, product_categories to authenticated;
grant insert, update, delete on parties to authenticated;
grant insert (product_id, seq, code, variant, barcode, base_unit, cost, min_stock, active) on skus to authenticated;
grant update (variant, barcode, base_unit, cost, min_stock, active) on skus to authenticated;
grant delete on skus to authenticated;

revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function me(), can_do(text), is_manager(), is_staff(), claim_first_owner(text), set_staff(text, text, text, text[], boolean),
  set_setting(text, jsonb), upsert_product_item(uuid, text, text, text, text, text, numeric, numeric, numeric, numeric, text, text),
  create_po(text, uuid, jsonb, text, date), cancel_po(uuid),
  post_doc(text, text, uuid, numeric, text, numeric, jsonb, uuid, uuid, text),
  settle_party(text, uuid, numeric, text, text), open_shift(numeric), shift_summary(uuid), close_shift(uuid, numeric, text),
  adjust_stock(text, uuid, numeric, text), set_product_categories(uuid, uuid[]),
  move_skus(uuid[], uuid), create_group(text, uuid[]), remove_from_group(uuid[]), report_summary(timestamptz, timestamptz)
  to authenticated;

-- ===== 12. รูปสินค้า (Storage) =====
insert into storage.buckets (id, name, public) values ('product-images', 'product-images', true)
  on conflict (id) do nothing;
drop policy if exists "pos upload product images" on storage.objects;
create policy "pos upload product images" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'product-images' and public.can_do('STOCK_ADJ'));

-- ===== 13. ค่าเริ่มต้น =====
insert into settings(key, value) values
  ('schema_version', '"1.1.0"'),
  ('vat_rate', '0'),
  ('require_shift', 'false'),
  ('shop', '{"name":"","address":"","phone":"","tax_id":""}')
  on conflict (key) do nothing;

notify pgrst, 'reload schema';


-- ############################################################################
-- ## 2/8 schema-patch-1.1.1
-- ## ที่มา: db/migrations/schema-patch-1.1.1.sql
-- ############################################################################

-- ============================================================================
-- SMART-POS database patch 1.1.1
-- Apply AFTER schema(1).sql (schema 1.1.0). Do not run the base schema again.
-- ============================================================================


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

notify pgrst, 'reload schema';


-- ############################################################################
-- ## 3/8 rls-hardening-1.1.2 (จำกัดสิทธิ์อ่านเฉพาะผู้ใช้ที่ active)
-- ## ที่มา: db/migrations/rls-hardening-1.1.2.sql
-- ############################################################################

-- SMART-POS database patch 1.1.2
-- Purpose: remove anonymous-to-app-user-wide reads caused by read_all USING (true).
-- Scope: single shared shop only. This is NOT multi-tenant isolation; schema 1.1.0 has no shop_id.
-- Prerequisite: schema.sql 1.1.0 and schema-patch-1.1.1.sql.
-- Apply in Supabase SQL Editor after taking a database backup.


-- Ensure RLS remains enabled on every application table.
alter table public.app_users enable row level security;
alter table public.products enable row level security;
alter table public.skus enable row level security;
alter table public.units enable row level security;
alter table public.categories enable row level security;
alter table public.product_categories enable row level security;
alter table public.parties enable row level security;
alter table public.shifts enable row level security;
alter table public.purchase_orders enable row level security;
alter table public.po_lines enable row level security;
alter table public.docs enable row level security;
alter table public.doc_lines enable row level security;
alter table public.payments enable row level security;
alter table public.stock_moves enable row level security;
alter table public.settings enable row level security;
alter table public.audit_logs enable row level security;

-- Remove the permissive policies from the base schema. Keep the narrower
-- app_users_read_self policy created by schema-patch-1.1.1.sql.
drop policy if exists read_all on public.app_users;
drop policy if exists read_all on public.products;
drop policy if exists read_all on public.skus;
drop policy if exists read_all on public.units;
drop policy if exists read_all on public.categories;
drop policy if exists read_all on public.product_categories;
drop policy if exists read_all on public.parties;
drop policy if exists read_all on public.shifts;
drop policy if exists read_all on public.purchase_orders;
drop policy if exists read_all on public.po_lines;
drop policy if exists read_all on public.docs;
drop policy if exists read_all on public.doc_lines;
drop policy if exists read_all on public.payments;
drop policy if exists read_all on public.stock_moves;
drop policy if exists read_all on public.settings;
drop policy if exists read_all on public.audit_logs;

-- Drop/recreate the application read policy so this migration is repeatable.
drop policy if exists business_active_read on public.products;
drop policy if exists business_active_read on public.skus;
drop policy if exists business_active_read on public.units;
drop policy if exists business_active_read on public.categories;
drop policy if exists business_active_read on public.product_categories;
drop policy if exists business_active_read on public.parties;
drop policy if exists business_active_read on public.shifts;
drop policy if exists business_active_read on public.purchase_orders;
drop policy if exists business_active_read on public.po_lines;
drop policy if exists business_active_read on public.docs;
drop policy if exists business_active_read on public.doc_lines;
drop policy if exists business_active_read on public.payments;
drop policy if exists business_active_read on public.stock_moves;
drop policy if exists business_active_read on public.settings;

-- A business row is visible only to a currently active app_users account.
-- me() is SECURITY DEFINER and returns NULL when auth.uid() has no active mapping.
create policy business_active_read on public.products
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.skus
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.units
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.categories
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.product_categories
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.parties
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.shifts
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.purchase_orders
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.po_lines
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.docs
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.doc_lines
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.payments
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.stock_moves
  for select to authenticated using (public.me() is not null);
create policy business_active_read on public.settings
  for select to authenticated using (public.me() is not null);

-- User records: an active user can read only their own mapping row.
-- Keep this narrower than manager access; staff administration remains via set_staff().
drop policy if exists app_users_read_self on public.app_users;
create policy app_users_read_self on public.app_users
  for select to authenticated
  using (auth_id = auth.uid() and active = true);

-- Audit history is restricted to active OWNER/MANAGER accounts.
drop policy if exists read_mgr on public.audit_logs;
drop policy if exists audit_logs_manager_read on public.audit_logs;
create policy audit_logs_manager_read on public.audit_logs
  for select to authenticated using (public.is_manager());

-- Preserve existing write authorization for catalog/party maintenance.
-- can_do() itself returns false when there is no active app_users mapping.
drop policy if exists write_mgr on public.products;
drop policy if exists write_mgr on public.skus;
drop policy if exists write_mgr on public.units;
drop policy if exists write_mgr on public.categories;
drop policy if exists write_mgr on public.product_categories;
drop policy if exists write_mgr on public.parties;
create policy write_mgr on public.products for all to authenticated
  using (public.can_do('STOCK_ADJ')) with check (public.can_do('STOCK_ADJ'));
create policy write_mgr on public.skus for all to authenticated
  using (public.can_do('STOCK_ADJ')) with check (public.can_do('STOCK_ADJ'));
create policy write_mgr on public.units for all to authenticated
  using (public.can_do('STOCK_ADJ')) with check (public.can_do('STOCK_ADJ'));
create policy write_mgr on public.categories for all to authenticated
  using (public.can_do('STOCK_ADJ')) with check (public.can_do('STOCK_ADJ'));
create policy write_mgr on public.product_categories for all to authenticated
  using (public.can_do('STOCK_ADJ')) with check (public.can_do('STOCK_ADJ'));
create policy write_mgr on public.parties for all to authenticated
  using (public.can_do('STOCK_ADJ')) with check (public.can_do('STOCK_ADJ'));

-- Retain the explicit staff insert path for parties, matching the original schema.
drop policy if exists parties_staff_insert on public.parties;
create policy parties_staff_insert on public.parties
  for insert to authenticated with check (public.is_staff());

-- Transaction tables remain RPC-write-only under the grants in schema.sql.
-- Do not add direct INSERT/UPDATE/DELETE policies to shifts, purchase_orders,
-- po_lines, docs, doc_lines, payments, stock_moves, or settings.

insert into public.settings(key, value)
values ('rls_policy_version', '"1.1.2"'::jsonb)
on conflict (key) do update set value = excluded.value;

notify pgrst, 'reload schema';


-- ############################################################################
-- ## 4/8 device-presence-1.1.3 (สถานะอุปกรณ์)
-- ## ที่มา: db/migrations/device-presence-1.1.3.sql
-- ############################################################################

-- SMART-POS 1.1.3 — Family device presence
-- ร้านเดียว / สมาชิกครอบครัวหลายบัญชี / ไม่เพิ่ม shop_id
-- ใช้ RPC เท่านั้น; ไม่เปิดสิทธิ์อ่าน/เขียนตารางโดยตรงให้ authenticated

create table if not exists public.device_sessions (
  user_id uuid not null references public.app_users(id) on delete cascade,
  device_id text not null check (length(device_id) between 8 and 80),
  device_label text not null default 'อุปกรณ์',
  app_version text,
  last_seen_at timestamptz not null default now(),
  last_refresh_at timestamptz,
  last_upload_at timestamptz,
  created_at timestamptz not null default now(),
  primary key (user_id, device_id)
);

create index if not exists device_sessions_last_seen_idx
  on public.device_sessions (last_seen_at desc);

alter table public.device_sessions enable row level security;
revoke all on public.device_sessions from anon, authenticated;

create or replace function public.device_heartbeat(
  p_device_id text,
  p_device_label text default 'อุปกรณ์',
  p_app_version text default null,
  p_last_refresh_at timestamptz default null,
  p_last_upload_at timestamptz default null
) returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  u public.app_users;
  v_seen timestamptz;
begin
  select * into u from public._me();
  if u.id is null then raise exception 'บัญชีนี้ไม่มีสิทธิ์ใช้งาน'; end if;
  if p_device_id is null or length(p_device_id) < 8 or length(p_device_id) > 80 then
    raise exception 'รหัสอุปกรณ์ไม่ถูกต้อง';
  end if;

  insert into public.device_sessions
    (user_id, device_id, device_label, app_version, last_seen_at, last_refresh_at, last_upload_at)
  values
    (u.id, p_device_id, coalesce(nullif(left(trim(p_device_label), 60), ''), 'อุปกรณ์'),
     nullif(left(trim(coalesce(p_app_version, '')), 20), ''),
     now(), p_last_refresh_at, p_last_upload_at)
  on conflict (user_id, device_id) do update set
    device_label = excluded.device_label,
    app_version = excluded.app_version,
    last_seen_at = now(),
    last_refresh_at = coalesce(excluded.last_refresh_at, device_sessions.last_refresh_at),
    last_upload_at = coalesce(excluded.last_upload_at, device_sessions.last_upload_at)
  returning last_seen_at into v_seen;

  return jsonb_build_object('ok', true, 'last_seen_at', v_seen);
end $$;

create or replace function public.family_device_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  u public.app_users;
  result jsonb;
begin
  select * into u from public._me();
  if u.id is null then raise exception 'บัญชีนี้ไม่มีสิทธิ์ใช้งาน'; end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'device_id', left(d.device_id, 8),
    'device_label', d.device_label,
    'user_name', a.name,
    'role', a.role,
    'app_version', d.app_version,
    'last_seen_at', d.last_seen_at,
    'last_refresh_at', d.last_refresh_at,
    'last_upload_at', d.last_upload_at,
    'online', d.last_seen_at >= now() - interval '90 seconds'
  ) order by d.last_seen_at desc), '[]'::jsonb)
  into result
  from public.device_sessions d
  join public.app_users a on a.id = d.user_id and a.active
  where d.last_seen_at >= now() - interval '30 days'
    and (u.role in ('OWNER','MANAGER') or d.user_id = u.id);

  return result;
end $$;

revoke all on function public.device_heartbeat(text,text,text,timestamptz,timestamptz) from public, anon, authenticated;
revoke all on function public.family_device_status() from public, anon, authenticated;
grant execute on function public.device_heartbeat(text,text,text,timestamptz,timestamptz) to authenticated;
grant execute on function public.family_device_status() to authenticated;


-- ############################################################################
-- ## 5/8 catalog-snapshot-1.1.4 (โหลดสินค้าครั้งเดียว)
-- ## ที่มา: db/migrations/catalog-snapshot-1.1.4.sql
-- ############################################################################

-- SMART-POS 1.1.4: consolidate six catalog reads into one RLS-respecting RPC.
-- Run after schema 1.1.0 and migrations through 1.1.3.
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
      'cost', cost, 'stock', stock, 'min_stock', min_stock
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

revoke all on function public.catalog_snapshot() from public, anon;
grant execute on function public.catalog_snapshot() to authenticated;


-- ############################################################################
-- ## 6/8 clear-products-1.1.5 (ล้างสินค้าทั้งหมด เฉพาะเจ้าของ)
-- ## ที่มา: db/migrations/clear-products-1.1.5.sql
-- ############################################################################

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

notify pgrst, 'reload schema';


-- ############################################################################
-- ## 7/8 restore-business-backup-1.1.0 (กู้คืนข้อมูลสำรอง)
-- ## ที่มา: db/migrations/restore-business-backup-1.1.0.sql
-- ############################################################################

-- SMART-POS V1.3.6: transactional business-data restore for schema 1.1.0.
-- Apply only after reviewing the matching schema.sql. Restore replaces business rows.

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
    select * from jsonb_populate_recordset(null::public.shifts, p_payload->'data'->'shifts');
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

revoke all on function public.restore_business_backup(jsonb) from public, anon, authenticated;
grant execute on function public.restore_business_backup(jsonb) to authenticated;

notify pgrst, 'reload schema';


-- ############################################################################
-- ## 8/9 product-delete-archive-1.1.6 (ลบแยกรายการและปิดใช้งานสินค้า)
-- ## ที่มา: db/migrations/product-delete-archive-1.1.6.sql
-- ############################################################################

-- SMART-POS migration 1.1.6
-- Safe per-SKU deletion and reversible product deactivation.
-- Apply after migrations through 1.1.5. Existing sales, voids, receipts,
-- returns, purchase lines and stock movements are never deleted.


-- The return type changes from integer to jsonb, so PostgreSQL requires DROP.
drop function if exists public.delete_skus(uuid[]);

create function public.delete_skus(p_ids uuid[])
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  r record;
  v_user_id uuid;
  v_deleted integer := 0;
  v_skipped jsonb := '[]'::jsonb;
  v_reason text;
begin
  if not public.can_do('STOCK_ADJ') then
    raise exception 'ไม่มีสิทธิ์ลบสินค้า';
  end if;

  select id into v_user_id from public._me();
  if coalesce(cardinality(p_ids), 0) = 0 then
    return jsonb_build_object('deleted', 0, 'skipped', v_skipped);
  end if;

  for r in
    select s.id, s.product_id, s.code
      from public.skus s
     where s.id = any(p_ids)
     order by s.id
     for update
  loop
    v_reason := null;

    if exists (select 1 from public.doc_lines d where d.sku_id = r.id) then
      v_reason := 'มีประวัติเอกสารขาย/ยกเลิก/รับ/คืน';
    elsif exists (select 1 from public.po_lines l where l.sku_id = r.id) then
      v_reason := 'มีประวัติใบสั่งซื้อ';
    elsif exists (
      select 1 from public.stock_moves m
       where m.sku_id = r.id and m.reason <> 'IMPORT'
    ) then
      v_reason := 'มีประวัติปรับสต็อกหรือเคลื่อนไหวที่ไม่ใช่การนำเข้า';
    end if;

    if v_reason is not null then
      v_skipped := v_skipped || jsonb_build_array(
        jsonb_build_object('id', r.id, 'code', r.code, 'reason', v_reason)
      );
      continue;
    end if;

    -- Only IMPORT ledger rows may be removed, and only when no other
    -- document, purchase or stock history references this SKU.
    delete from public.stock_moves where sku_id = r.id and reason = 'IMPORT';
    delete from public.units where sku_id = r.id;
    delete from public.skus where id = r.id;
    v_deleted := v_deleted + 1;

    delete from public.products p
     where p.id = r.product_id
       and not exists (select 1 from public.skus s where s.product_id = p.id);
  end loop;

  insert into public.audit_logs(user_id, action, detail)
  values (
    v_user_id,
    'DELETE_SKUS',
    jsonb_build_object('requested', cardinality(coalesce(p_ids, '{}'::uuid[])), 'deleted', v_deleted, 'skipped', v_skipped)
  );

  return jsonb_build_object('deleted', v_deleted, 'skipped', v_skipped);
end;
$$;

revoke all on function public.delete_skus(uuid[]) from public, anon, authenticated;
grant execute on function public.delete_skus(uuid[]) to authenticated;

create or replace function public.set_skus_active(p_ids uuid[], p_active boolean)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user_id uuid;
  v_updated integer := 0;
begin
  if not public.can_do('STOCK_ADJ') then
    raise exception 'ไม่มีสิทธิ์เปลี่ยนสถานะสินค้า';
  end if;
  if p_active is null then
    raise exception 'ต้องระบุสถานะสินค้า';
  end if;

  select id into v_user_id from public._me();
  update public.skus
     set active = p_active
   where id = any(coalesce(p_ids, '{}'::uuid[]))
     and active is distinct from p_active;
  get diagnostics v_updated = row_count;

  insert into public.audit_logs(user_id, action, detail)
  values (
    v_user_id,
    case when p_active then 'ACTIVATE_SKUS' else 'DEACTIVATE_SKUS' end,
    jsonb_build_object('requested', cardinality(coalesce(p_ids, '{}'::uuid[])), 'updated', v_updated)
  );

  return jsonb_build_object('updated', v_updated, 'active', p_active);
end;
$$;

revoke all on function public.set_skus_active(uuid[], boolean) from public, anon, authenticated;
grant execute on function public.set_skus_active(uuid[], boolean) to authenticated;

-- Include SKU active state in the single catalog request.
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
      'cost', cost, 'stock', stock, 'min_stock', min_stock, 'active', active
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

revoke all on function public.catalog_snapshot() from public, anon;
grant execute on function public.catalog_snapshot() to authenticated;

insert into public.settings(key, value)
values ('schema_version', '"1.1.6"'::jsonb)
on conflict (key) do update set value = excluded.value;

notify pgrst, 'reload schema';


-- ############################################################################
-- ## 9/10 product-catalog-maintenance-1.1.7 (จัดรหัสสินค้าใหม่พร้อมตัวอย่าง)
-- ## ที่มา: db/migrations/product-catalog-maintenance-1.1.7.sql
-- ############################################################################

-- SMART-POS 1.1.7: deterministic SKU code re-numbering with preview and audit.
-- UUID primary keys and all historical document/stock references remain unchanged.

create or replace function public._sku_recode_rows(p_mode text)
returns table(id uuid, new_code text)
language sql stable security invoker
set search_path = public, pg_temp
as $$
  with base as (
    select s.id, s.product_id, p.code as group_code,
      coalesce(cat.code, 'UNCAT') as category_code,
      coalesce(cat.category_id::text, 'uncategorized') as category_id,
      row_number() over (order by lower(p.name), lower(coalesce(s.variant,'')), s.id) as global_no,
      row_number() over (partition by s.product_id order by lower(coalesce(s.variant,'')), s.id) as group_no,
      row_number() over (partition by coalesce(cat.category_id::text,'uncategorized') order by lower(p.name), lower(coalesce(s.variant,'')), s.id) as category_no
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
      when 'GROUP' then p.gp || case when p.gp_collisions > 1 then '-' || left(replace(p.product_id::text,'-',''),8) else '' end || '-' || lpad(p.group_no::text, 4, '0')
      when 'CATEGORY' then p.cp || case when p.cp_collisions > 1 then '-' || left(replace(p.category_id,'-',''),8) else '' end || '-' || lpad(p.category_no::text, 4, '0')
      else null
    end as new_code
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
    order by lower(p.name), lower(coalesce(s.variant,'')), s.id limit 30
  ) q;
  return jsonb_build_object('mode', upper(p_mode), 'total', v_count, 'samples', v_samples);
end;
$$;

create or replace function public.recode_skus(p_mode text, p_confirm text)
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_count integer; v_uid uuid;
begin
  if not public.can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์จัดการรหัสสินค้า'; end if;
  if p_confirm <> 'ยืนยันสร้างรหัสสินค้าใหม่' then raise exception 'คำยืนยันไม่ถูกต้อง'; end if;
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
  update public.skus s set code = r.new_code
  from public._sku_recode_rows(upper(p_mode)) r where r.id = s.id;
  select id into v_uid from public.app_users where auth_id = auth.uid() and active;
  insert into public.audit_logs(user_id, action, detail)
  values (v_uid, 'RECODE_SKU_CODES', jsonb_build_object('mode', upper(p_mode), 'updated', v_count,
    'preserved', 'SKU UUID, stock, barcodes, document history and stock movement history'));
  return jsonb_build_object('updated',v_count,'mode',upper(p_mode));
end;
$$;

revoke all on function public.preview_sku_recode(text) from public, anon;
grant execute on function public.preview_sku_recode(text) to authenticated;
revoke all on function public.recode_skus(text,text) from public, anon;
grant execute on function public.recode_skus(text,text) to authenticated;

insert into public.settings(key,value) values ('schema_version','"1.1.7"'::jsonb)
on conflict (key) do update set value = excluded.value;
notify pgrst, 'reload schema';

-- Compact, read-only database integrity report. Does not repair or mutate records.
create or replace function public.product_integrity_check()
returns jsonb
language sql stable security invoker
set search_path = public, pg_temp
as $$
  with barcode_rows as (
    select nullif(btrim(barcode),'') as barcode, id as ref_id, 'SKU'::text as source
    from public.skus where nullif(btrim(barcode),'') is not null
    union all
    select nullif(btrim(barcode),''), id, 'UNIT'
    from public.units where nullif(btrim(barcode),'') is not null
  ), dup_barcode as (
    select barcode, count(*) as uses from barcode_rows group by barcode having count(*) > 1
  ), mismatch as (
    select id, code, stock, ledger from public.stock_check
  )
  select jsonb_build_object(
    'checked_at', now(),
    'sku_count', (select count(*) from public.skus),
    'missing_units', (select count(*) from public.skus s where not exists (select 1 from public.units u where u.sku_id=s.id)),
    'zero_price_units', (select count(*) from public.units where price <= 0),
    'negative_stock', (select count(*) from public.skus where stock < 0),
    'barcode_duplicates', (select count(*) from dup_barcode),
    'stock_mismatches', (select count(*) from mismatch),
    'duplicate_samples', coalesce((select jsonb_agg(jsonb_build_object('barcode',barcode,'uses',uses)) from (select * from dup_barcode order by barcode limit 20) d),'[]'::jsonb),
    'stock_samples', coalesce((select jsonb_agg(jsonb_build_object('id',id,'code',code,'stock',stock,'ledger',ledger)) from (select * from mismatch order by code limit 20) m),'[]'::jsonb)
  );
$$;
revoke all on function public.product_integrity_check() from public, anon;
grant execute on function public.product_integrity_check() to authenticated;


-- ############################################################################
-- ## 10/14 sequence-permissions-1.1.8 (แก้สิทธิ์สร้างรหัสลูกค้า/ผู้จำหน่าย)
-- ## ที่มา: db/migrations/sequence-permissions-1.1.8.sql
-- ############################################################################

-- SMART-POS DB patch 1.1.8
-- Fix: authenticated inserts that invoke trg_auto_codes() need USAGE on party_seq.
-- Keep grants limited to the sequence used to generate customer/supplier codes.


grant usage, select on sequence public.party_seq to authenticated;

insert into public.settings(key, value)
values ('schema_version', '"1.1.8"'::jsonb)
on conflict (key) do update set value = excluded.value;

notify pgrst, 'reload schema';


-- ############################################################################
-- ## 11/14 recode-confirm-fix-1.1.9 (คำยืนยันจัดรหัสสินค้าใหม่ห้ามเป็น NULL)
-- ## ที่มา: db/migrations/recode-confirm-fix-1.1.9.sql
-- ############################################################################

-- SMART-POS DB patch 1.1.9
-- Fix: recode_skus() confirmation could be skipped by passing NULL.
-- In PL/pgSQL "NULL <> 'text'" is NULL (not true), so the old check never raised.
-- "is distinct from" treats NULL as different and rejects it.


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
  update public.skus s set code = r.new_code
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

insert into public.settings(key, value)
values ('schema_version', '"1.1.9"'::jsonb)
on conflict (key) do update set value = excluded.value;

notify pgrst, 'reload schema';


-- ############################################################################
-- ## 12/14 product-order-pin-images-1.2.0 (เรียงตามขนาด PIN ลบสินค้า นโยบายรูป)
-- ## ที่มา: db/migrations/product-order-pin-images-1.2.0.sql
-- ############################################################################

-- SMART-POS DB patch 1.2.0
--  1) เรียงสินค้าในกลุ่มตามขนาด (1/2 < 3/4 < 1 < 1-1/4 < 2, 4 หุน = 1/2 นิ้ว) แล้วจัดรหัสให้เรียงตามนั้น
--     รหัสกลุ่ม = รหัสกลุ่ม + ลำดับ 2 หลัก (เหมือนที่ trigger สร้างให้สินค้าใหม่) และตั้ง skus.seq ให้ตรงกัน
--  2) PIN ยืนยันการลบสินค้ารวมประวัติ (เฉพาะ OWNER) เก็บแบบแฮช+salt ในตารางที่ผู้ใช้อ่านตรงไม่ได้
--  3) นโยบาย Storage: อัปโหลดทับ (upsert) และลบรูปเดิมใน bucket product-images
-- รันซ้ำได้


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
create function public._sku_recode_rows(p_mode text)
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


-- ############################################################################
-- ## 13/14 regroup-by-name-1.2.1 (จัดกลุ่มสินค้าตามชื่อ)
-- ## ที่มา: db/migrations/regroup-by-name-1.2.1.sql
-- ############################################################################

-- SMART-POS DB patch 1.2.1
-- จัดกลุ่มสินค้าตามชื่อ: รวมสินค้าที่ชื่อเดียวกัน (ต่างกันที่ขนาด/ยี่ห้อต่อท้ายชื่อ) เป็นกลุ่มเดียว
-- แผนคำนวณในแอป (src/features/products/product-regroup.js) ส่งเป็น jsonb:
--   [{ "target": uuid กลุ่มปลายทาง, "name": ชื่อกลุ่มใหม่, "ids": [uuid SKU ที่ย้ายเข้า] }, ...]
-- ทำในธุรกรรมเดียว: เปลี่ยนชื่อกลุ่ม, ย้าย SKU (รหัสต่อท้ายรหัสกลุ่มปลายทาง), ย้ายรูป/หมวดหมู่จากกลุ่มต้นทางถ้าปลายทางยังไม่มี,
-- ลบกลุ่มต้นทางที่ว่างแล้ว ไม่แตะบิล สต็อก ประวัติ หรือ UUID ของ SKU รันซ้ำได้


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


-- ############################################################################
-- ## 14/15 health-fix-recode-1.2.2 (เติมทุน/ราคา เรียงตัวอักษรแล้วรันรหัส)
-- ## ที่มา: db/migrations/health-fix-recode-1.2.2.sql
-- ############################################################################

-- SMART-POS DB patch 1.2.2
--  1) fill_missing_cost_price: เติมต้นทุน/ราคาขายที่เป็น 0 ตามแผนที่แอปคำนวณ (ทุน = 80% ของราคาขาย, ราคาขาย = ทุน + 30%)
--     ฐานข้อมูลเขียนเฉพาะช่องที่ "ยังเป็น 0 อยู่จริง" ณ ตอนบันทึก จึงไม่ทับค่าที่มีคนกรอกไปแล้ว
--  2) recode_alphabetical: เรียงกลุ่มสินค้าตามลำดับที่แอปส่งมา (ตัวอักษร ก-ฮ / A-Z) แล้วรันรหัสกลุ่มใหม่ G0001...
--     และรหัสสินค้าใหม่ = รหัสกลุ่ม + ลำดับขนาด 2 หลัก ไม่แตะ UUID บาร์โค้ด สต็อก บิล หรือประวัติ
-- รันซ้ำได้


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


-- ############################################################################
-- ## 15/15 upsert-party-1.2.3 (เพิ่ม RPC บันทึกลูกค้า/ผู้จำหน่าย)
-- ## ที่มา: db/migrations/upsert-party-1.2.3.sql
-- ############################################################################

-- SMART-POS DB patch 1.2.3
-- Add the party upsert RPC used by src/features/finance/finance.js.
-- Authorization intentionally matches the existing direct-table fallback:
--   - create: any active non-VIEWER staff account (is_staff)
--   - update: STOCK_ADJ permission (OWNER/MANAGER or explicitly flagged staff)

create or replace function public.upsert_party(
  p_id uuid,
  p_kind text,
  p_code text,
  p_name text,
  p_phone text,
  p_address text,
  p_credit_limit numeric,
  p_active boolean
) returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user public.app_users;
  v_party public.parties;
begin
  select * into v_user from public._me();
  if v_user.id is null then
    raise exception 'บัญชีนี้ไม่มีสิทธิ์ใช้งาน';
  end if;

  if p_kind is null or p_kind not in ('CUSTOMER', 'SUPPLIER') then
    raise exception 'ประเภทคู่ค้าไม่ถูกต้อง';
  end if;
  if nullif(trim(coalesce(p_name, '')), '') is null then
    raise exception 'กรุณาระบุชื่อคู่ค้า';
  end if;
  if coalesce(p_credit_limit, 0) < 0 then
    raise exception 'วงเงินเชื่อต้องไม่ติดลบ';
  end if;
  if p_active is null then
    raise exception 'สถานะการใช้งานไม่ถูกต้อง';
  end if;

  if p_id is null then
    if not public.is_staff() then
      raise exception 'ไม่มีสิทธิ์เพิ่มลูกค้าหรือผู้จำหน่าย';
    end if;

    insert into public.parties (
      kind, code, name, phone, address, credit_limit, active
    ) values (
      p_kind, nullif(trim(coalesce(p_code, '')), ''), trim(p_name),
      nullif(trim(coalesce(p_phone, '')), ''),
      nullif(trim(coalesce(p_address, '')), ''),
      coalesce(p_credit_limit, 0), p_active
    )
    returning * into v_party;
  else
    if not public.can_do('STOCK_ADJ') then
      raise exception 'ไม่มีสิทธิ์แก้ไขลูกค้าหรือผู้จำหน่าย';
    end if;

    select * into v_party
      from public.parties
      where id = p_id
      for update;
    if not found then
      raise exception 'ไม่พบลูกค้าหรือผู้จำหน่ายที่ต้องการแก้ไข';
    end if;
    if v_party.kind <> p_kind then
      raise exception 'ประเภทคู่ค้าไม่ตรงกับข้อมูลเดิม';
    end if;

    update public.parties
       set code = nullif(trim(coalesce(p_code, '')), ''),
           name = trim(p_name),
           phone = nullif(trim(coalesce(p_phone, '')), ''),
           address = nullif(trim(coalesce(p_address, '')), ''),
           credit_limit = coalesce(p_credit_limit, 0),
           active = p_active
     where id = p_id
     returning * into v_party;
  end if;

  return jsonb_build_object(
    'id', v_party.id,
    'code', v_party.code,
    'kind', v_party.kind,
    'name', v_party.name,
    'phone', v_party.phone,
    'address', v_party.address,
    'credit_limit', v_party.credit_limit,
    'active', v_party.active
  );
end;
$$;

revoke all on function public.upsert_party(uuid, text, text, text, text, text, numeric, boolean)
  from public, anon, authenticated;
grant execute on function public.upsert_party(uuid, text, text, text, text, text, numeric, boolean)
  to authenticated;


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


insert into public.settings(key, value)
values ('schema_version', '"1.3.0"'::jsonb)
on conflict (key) do update set value = excluded.value;

notify pgrst, 'reload schema';


-- ############################################################################
-- ## ผูกบัญชีเจ้าของ (OWNER)
-- ## แก้อีเมลด้านล่างให้ตรงกับผู้ใช้ใน Authentication → Users
-- ## รันซ้ำได้: ถ้าบัญชีนี้มีใน app_users แล้วจะไม่แก้ role/สถานะของเขา
-- ## ถ้ายังไม่มีผู้ใช้นี้ จะแจ้งเตือนและข้าม: สร้างผู้ใช้ก่อนแล้วรันไฟล์ซ้ำได้
-- ############################################################################
do $$
declare
  v_email text := 'admin001@supabase.pos';   -- <== แก้ตรงนี้
  v_uid   uuid;
begin
  select id into v_uid from auth.users where lower(email) = lower(v_email);
  if v_uid is null then
    raise notice 'ยังไม่มีผู้ใช้ % ใน Authentication → Users: สร้างก่อน แล้วรันไฟล์นี้ซ้ำ', v_email;
    return;
  end if;
  if exists (select 1 from public.app_users where auth_id = v_uid) then
    raise notice 'บัญชี % อยู่ใน app_users แล้ว: ไม่แก้ไข', v_email;
    return;
  end if;
  insert into public.app_users (auth_id, email, name, role, active)
  values (v_uid, v_email, split_part(v_email, '@', 1), 'OWNER', true);
  raise notice 'ผูกบัญชี % เป็น OWNER แล้ว', v_email;
end $$;

notify pgrst, 'reload schema';

commit;
