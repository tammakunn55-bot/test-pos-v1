-- ============================================================================
-- SMART-POS 1.1.0 · สคริปต์ติดตั้งฐานข้อมูลฉบับสมบูรณ์ (Supabase / PostgreSQL 15+)
-- อัปเดต: เพิ่มระบบสร้างรหัสอัตโนมัติ (สินค้า, บาร์โค้ด, หมวดหมู่, ใบสั่งซื้อ, บิล) และระบบนำเข้าสินค้า
-- ============================================================================

-- ===== 1. ตาราง =====
create table app_users (
  id         uuid primary key default gen_random_uuid(),
  auth_id    uuid not null unique references auth.users(id) on delete cascade,
  email      text,
  name       text not null,
  role       text not null default 'CASHIER' check (role in ('OWNER','MANAGER','CASHIER','VIEWER')),
  flags      text[] not null default '{}',
  active     boolean not null default true,
  created_at timestamptz not null default now()
);

create table products (                    -- กลุ่มสินค้า: ชื่อเดียวกัน ต่างยี่ห้อ/สี/ขนาด
  id         uuid primary key default gen_random_uuid(),
  code       text unique,                  -- รหัสหลักของกลุ่ม (สร้างอัตโนมัติ G0001 หากไม่ระบุ)
  name       text not null,
  group_name text,
  image_url  text,
  active     boolean not null default true,
  created_at timestamptz not null default now()
);
create index products_name_idx on products (name);

create table skus (                        -- ตัวสินค้าจริง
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
create index skus_product_idx on skus (product_id);

create table units (                       -- หน่วยขาย/หน่วยย่อย
  id      uuid primary key default gen_random_uuid(),
  sku_id  uuid not null references skus(id) on delete cascade,
  name    text not null,
  ratio   numeric not null default 1 check (ratio > 0),
  price   numeric not null default 0 check (price >= 0),
  barcode text unique
);
create index units_sku_idx on units (sku_id);

create table categories (
  id   uuid primary key default gen_random_uuid(),
  code text unique,                        -- รหัสหมวดหมู่ (สร้างอัตโนมัติ CAT-001 หากไม่ระบุ)
  name text not null,
  sort int not null default 0
);
create table product_categories (
  product_id  uuid references products(id) on delete cascade,
  category_id uuid references categories(id) on delete cascade,
  primary key (product_id, category_id)
);

create table parties (
  id           uuid primary key default gen_random_uuid(),
  code         text unique,                -- รหัสคู่ค้า (สร้างอัตโนมัติ C0001 / S0001 หากไม่ระบุ)
  kind         text not null default 'CUSTOMER' check (kind in ('CUSTOMER','SUPPLIER')),
  name         text not null,
  phone        text,
  address      text,
  credit_limit numeric not null default 0 check (credit_limit >= 0),
  active       boolean not null default true
);


create table purchase_orders (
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
create table po_lines (
  id           uuid primary key default gen_random_uuid(),
  po_id        uuid not null references purchase_orders(id) on delete cascade,
  sku_id       uuid not null references skus(id),
  unit_id      uuid not null references units(id),
  qty          numeric not null check (qty > 0),
  cost         numeric not null default 0 check (cost >= 0),
  received_qty numeric not null default 0
);
create index po_lines_po_idx on po_lines (po_id);

create table docs (
  id         uuid primary key default gen_random_uuid(),
  client_id  text not null unique,
  doc_type   text not null check (doc_type in ('SALE','RECEIVE','RETURN','VOID','OPENING')),
  doc_no     text unique,                  -- สร้างอัตโนมัติ [TYPE]-YYMMDD-00001 หากไม่ระบุ
  party_id   uuid references parties(id),
  user_id    uuid references app_users(id),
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
create index docs_created_idx on docs (created_at desc);
create index docs_party_idx on docs (party_id);
create index docs_ref_idx on docs (ref_doc);

create table doc_lines (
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
create index doc_lines_doc_idx on doc_lines (doc_id);
create index doc_lines_sku_idx on doc_lines (sku_id);

create table payments (
  id         uuid primary key default gen_random_uuid(),
  batch_id   text not null,
  doc_id     uuid references docs(id),
  party_id   uuid not null references parties(id),
  direction  text not null check (direction in ('IN','OUT')),
  method     text not null check (method in ('CASH','TRANSFER','CREDIT_NOTE')),
  amount     numeric not null check (amount > 0),
  user_id    uuid references app_users(id),
  note       text,
  created_at timestamptz not null default now()
);
create index payments_batch_idx on payments (batch_id);
create index payments_doc_idx on payments (doc_id);

create table stock_moves (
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
create index stock_moves_sku_idx on stock_moves (sku_id);
create index stock_moves_doc_idx on stock_moves (doc_id);

create table settings (key text primary key, value jsonb not null);
create table audit_logs (
  id         bigint generated always as identity primary key,
  user_id    uuid,
  action     text not null,
  detail     jsonb,
  created_at timestamptz not null default now()
);

create sequence doc_seq;
create sequence group_seq;
create sequence po_seq;
create sequence cat_seq;
create sequence party_seq;
create sequence barcode_seq start 100001;

-- ===== 2. ผู้ใช้และสิทธิ์ =====
create function _me() returns app_users
language sql stable security definer set search_path = public as $$
  select * from app_users where auth_id = auth.uid() and active $$;

create function me() returns jsonb
language sql stable security definer set search_path = public as $$
  select to_jsonb(r) from (select id, name, role, flags, email from _me()) r where r.id is not null $$;

create function can_do(p_flag text) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select role in ('OWNER','MANAGER') or p_flag = any(flags) from _me()), false) $$;

create function is_manager() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select role in ('OWNER','MANAGER') from _me()), false) $$;

create function is_staff() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select role <> 'VIEWER' from _me()), false) $$;

create function claim_first_owner(p_name text default 'เจ้าของ') returns jsonb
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

create function set_staff(p_email text, p_name text, p_role text, p_flags text[] default '{}', p_active boolean default true)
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

create function set_setting(p_key text, p_value jsonb) returns void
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

-- ===== 3. ระบบสร้างรหัสอัตโนมัติ (Auto-Code Triggers) =====
-- สร้างเลขบาร์โค้ด EAN-13 มาตรฐานไทย (ขึ้นต้น 885 + เลข 9 หลัก + Check Digit)
create function gen_ean13() returns text language plpgsql as $$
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

create function trg_auto_codes() returns trigger language plpgsql as $$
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

create trigger auto_code_products before insert on products for each row execute function trg_auto_codes();
create trigger auto_code_categories before insert on categories for each row execute function trg_auto_codes();
create trigger auto_code_parties before insert on parties for each row execute function trg_auto_codes();
create trigger auto_code_po before insert on purchase_orders for each row execute function trg_auto_codes();
create trigger auto_code_docs before insert on docs for each row execute function trg_auto_codes();

create function trg_sku_code() returns trigger language plpgsql as $$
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
create trigger sku_code before insert on skus for each row execute function trg_sku_code();

create function trg_apply_move() returns trigger language plpgsql as $$
begin
  update skus set stock = stock + new.qty where id = new.sku_id;
  return new;
end $$;
create trigger apply_move after insert on stock_moves for each row execute function trg_apply_move();

create view stock_check with (security_invoker = true) as
select s.id, s.code, s.stock, coalesce(sum(m.qty), 0) as ledger
from skus s left join stock_moves m on m.sku_id = s.id
group by s.id having s.stock <> coalesce(sum(m.qty), 0);

create view v_open_docs with (security_invoker = true) as
select d.id, d.doc_no, d.doc_type, d.party_id, p.name as party_name, p.kind as party_kind,
       d.total, d.paid, d.total - d.paid as due, d.created_at
from docs d join parties p on p.id = d.party_id
where d.doc_type in ('SALE','RECEIVE','OPENING') and not d.voided and d.total > d.paid;

create view v_balances with (security_invoker = true) as
select p.id as party_id, p.name, p.kind, p.phone, sum(o.due) as balance, count(*) as docs, min(o.created_at) as oldest
from v_open_docs o join parties p on p.id = o.party_id
group by p.id;

-- ===== 4. ฟังก์ชันจัดการสินค้าและนำเข้าสินค้าจำนวนมาก =====
create function upsert_product_item(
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
create function po_refresh(p_po uuid) returns void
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

create function create_po(p_client_id text, p_supplier uuid, p_lines jsonb, p_note text default null, p_expected date default null)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare u app_users; po purchase_orders; pk parties; l jsonb; sk skus; un units; v_qty numeric; v_cost numeric;
begin
  select * into u from public._me();
  if u.id is null or not public.can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์สั่งซื้อ'; end if;
  if nullif(trim(p_client_id), '') is null then raise exception 'รหัสคำขอไม่ถูกต้อง'; end if;
  perform pg_advisory_xact_lock(hashtextextended('create_po:' || p_client_id, 0));
  select * into po from public.purchase_orders where client_id = p_client_id;
  if found then return jsonb_build_object('id', po.id, 'po_no', po.po_no, 'dup', true); end if;
  select * into pk from public.parties where id = p_supplier for key share;
  if pk.id is null or pk.kind <> 'SUPPLIER' or not pk.active then raise exception 'ต้องเลือกผู้จำหน่ายที่ใช้งานอยู่'; end if;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then raise exception 'ไม่มีรายการสินค้า'; end if;
  insert into public.purchase_orders(client_id, supplier_id, note, expected_date, created_by)
    values (p_client_id, p_supplier, p_note, p_expected, u.id)
    returning * into po;
  for l in select value from jsonb_array_elements(p_lines) loop
    v_qty := nullif(l->>'qty','')::numeric;
    if v_qty is null or v_qty <= 0 then raise exception 'จำนวนต้องมากกว่า 0'; end if;
    select * into sk from public.skus where id = (l->>'sku_id')::uuid and active for key share;
    if sk.id is null then raise exception 'ไม่พบสินค้าหรือสินค้าถูกปิดใช้งาน'; end if;
    select * into un from public.units where id = nullif(l->>'unit_id', '')::uuid and sku_id = sk.id;
    if un.id is null then raise exception 'หน่วยไม่ถูกต้อง: %', sk.code; end if;
    v_cost := coalesce(nullif(l->>'cost','')::numeric, sk.cost * un.ratio);
    if v_cost < 0 then raise exception 'ต้นทุนต้องไม่ติดลบ'; end if;
    insert into public.po_lines(po_id, sku_id, unit_id, qty, cost)
      values (po.id, sk.id, un.id, v_qty, v_cost);
  end loop;
  insert into public.audit_logs(user_id, action, detail) values (u.id, 'CREATE_PO', jsonb_build_object('po', po.po_no));
  return jsonb_build_object('id', po.id, 'po_no', po.po_no, 'dup', false);
end $$;

create function cancel_po(p_po uuid) returns void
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
create function post_doc(
  p_client_id text, p_type text, p_party uuid default null, p_discount numeric default 0,
  p_pay_method text default 'CASH', p_paid numeric default null, p_lines jsonb default '[]',
  p_ref_doc uuid default null, p_po uuid default null, p_note text default null
) returns jsonb language plpgsql security definer set search_path = public as $$
declare
  u app_users; d docs; ref docs; l jsonb; un units; sk skus; pk parties; po purchase_orders; r record;
  v_pl uuid; v_qty numeric; v_bq numeric; v_pr numeric; v_sgn int;
  v_po_line po_lines; v_received_base numeric; v_ordered_base numeric;
  v_sub numeric := 0; v_disc numeric := greatest(coalesce(p_discount, 0), 0); v_tax numeric; v_tot numeric;
  v_paid numeric; v_cash numeric := 0; v_credit numeric; v_ar numeric; v_rem numeric; v_x numeric;
  v_vat numeric := coalesce((select (value #>> '{}')::numeric from settings where key = 'vat_rate'), 0);
begin
  select * into u from public._me();
  if u.id is null or u.role = 'VIEWER' then raise exception 'ไม่มีสิทธิ์ทำรายการ'; end if;
  if nullif(trim(p_client_id), '') is null then raise exception 'รหัสคำขอไม่ถูกต้อง'; end if;
  perform pg_advisory_xact_lock(hashtextextended('post_doc:' || p_client_id, 0));
  select * into d from public.docs where client_id = p_client_id;
  if found then
    return jsonb_build_object('id', d.id, 'doc_no', d.doc_no, 'total', d.total, 'dup', true);
  end if;
  if p_discount is not null and p_discount < 0 then raise exception 'ส่วนลดต้องไม่ติดลบ'; end if;
  if p_paid is not null and p_paid < 0 then raise exception 'ยอดชำระต้องไม่ติดลบ'; end if;
  if p_type not in ('SALE','RECEIVE','RETURN','VOID') then raise exception 'ชนิดเอกสารไม่ถูกต้อง: %', p_type; end if;
  if p_type = 'RETURN' and p_ref_doc is null then raise exception 'การคืนสินค้าต้องอ้างอิงใบขายต้นฉบับ'; end if;
  if p_pay_method not in ('CASH','TRANSFER','CREDIT') then raise exception 'วิธีชำระไม่ถูกต้อง'; end if;
  if p_type = 'SALE' and v_disc > 0 and not can_do('DISCOUNT') then raise exception 'ไม่มีสิทธิ์ให้ส่วนลด'; end if;
  if p_type = 'RECEIVE' and not can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์รับสินค้า'; end if;
  if p_type in ('RETURN','VOID') and not can_do('DELETE') then raise exception 'ไม่มีสิทธิ์คืนสินค้า/กลับรายการ'; end if;


  if p_type = 'VOID' then
    select * into ref from docs where id = p_ref_doc for update;
    if ref.id is null or ref.doc_type not in ('SALE','RECEIVE','RETURN') then raise exception 'ไม่พบเอกสารที่จะกลับรายการ'; end if;
    if ref.voided then raise exception 'เอกสารนี้ถูกกลับรายการแล้ว'; end if;
    if exists (select 1 from public.docs child where child.ref_doc = ref.id and child.doc_type = 'RETURN' and not child.voided) then
      raise exception 'เอกสารนี้มีการคืนสินค้าบางส่วนแล้ว ต้องจัดการเอกสารคืนก่อนกลับรายการทั้งใบ'; end if;
    if exists (select 1 from public.payments where doc_id = ref.id and method <> 'CREDIT_NOTE')
       or exists (select 1 from public.payments where batch_id = 'RET:' || ref.id) then
      raise exception 'เอกสารนี้มีการชำระหนี้/หักหนี้แล้ว กลับรายการไม่ได้'; end if;
    p_party := ref.party_id;
    p_lines := (select coalesce(jsonb_agg(jsonb_build_object('sku_id', sku_id, 'unit_id', unit_id, 'qty', qty,
                  'price', unit_price, 'po_line_id', po_line_id)), '[]'::jsonb) from doc_lines where doc_id = ref.id);
  elsif p_type = 'RETURN' and p_ref_doc is not null then
    v_disc := 0;
    select * into ref from public.docs where id = p_ref_doc for update;
    if ref.id is null or ref.doc_type <> 'SALE' or ref.voided then raise exception 'ใบขายที่อ้างถึงไม่ถูกต้อง'; end if;
    if p_party is not null and p_party is distinct from ref.party_id then raise exception 'ลูกค้าไม่ตรงกับใบขายต้นฉบับ'; end if;
    p_party := ref.party_id;
    v_vat := case when ref.subtotal > ref.discount
                  then ref.tax / (ref.subtotal - ref.discount) else 0 end;
  end if;

  if p_party is not null then
    select * into pk from public.parties where id = p_party for update;
    if pk.id is null then raise exception 'ไม่พบคู่ค้า'; end if;
    if (p_type in ('SALE','RETURN') and pk.kind <> 'CUSTOMER') or (p_type = 'RECEIVE' and pk.kind <> 'SUPPLIER') then
      raise exception 'ชนิดคู่ค้าไม่ตรงกับเอกสาร'; end if;
  end if;

  if p_type = 'RECEIVE' and p_po is not null then
    select * into po from public.purchase_orders where id = p_po for update;
    if po.id is null or po.status in ('CANCELLED','RECEIVED') then raise exception 'ใบสั่งซื้อไม่ถูกต้อง ปิดรับแล้ว หรือถูกยกเลิก'; end if;
    if p_party is not null and p_party is distinct from po.supplier_id then raise exception 'ผู้จำหน่ายไม่ตรงกับใบสั่งซื้อ'; end if;
    p_party := po.supplier_id;
  end if;

  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then raise exception 'ไม่มีรายการสินค้า'; end if;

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
    if p_type = 'RECEIVE' and p_po is not null and v_pl is null then
      raise exception 'ต้องเลือกรายการใบสั่งซื้อสำหรับสินค้าที่รับ: %', sk.code;
    end if;
    if p_type = 'RECEIVE' and v_pl is not null then
      select * into v_po_line from public.po_lines where id = v_pl and po_id = p_po and sku_id = sk.id for update;
      if v_po_line.id is null then raise exception 'รายการไม่ตรงกับใบสั่งซื้อ: %', sk.code; end if;
      if v_po_line.unit_id <> un.id then raise exception 'หน่วยรับไม่ตรงกับหน่วยในใบสั่งซื้อ: %', sk.code; end if;
    end if;

    v_bq  := v_qty * un.ratio;
    if p_type = 'RETURN' and ref.id is not null then
      if not exists (select 1 from public.doc_lines src where src.doc_id = ref.id and src.sku_id = sk.id and src.unit_id = un.id) then
        raise exception 'สินค้า/หน่วยนี้ไม่มีในใบขายต้นฉบับ: %', sk.code;
      end if;
      select (sum(src.unit_price * src.base_qty) / nullif(sum(src.base_qty),0)) * un.ratio
             * case when ref.subtotal > 0 then greatest(ref.subtotal - ref.discount, 0) / ref.subtotal else 0 end
        into v_pr from public.doc_lines src
       where src.doc_id = ref.id and src.sku_id = sk.id and src.unit_id = un.id;
      v_pr := coalesce(v_pr, 0);
    else
      v_pr := case when p_type = 'SALE' and not can_do('PRICE') then un.price
                   else coalesce((l->>'price')::numeric, un.price) end;
    end if;
    if v_pr < 0 then raise exception 'ราคาต้องไม่ติดลบ: %', sk.code; end if;
    if p_type = 'RECEIVE' and v_pl is not null then
      v_ordered_base := v_po_line.qty * (select ratio from public.units where id = v_po_line.unit_id);
      select coalesce(sum(dl.base_qty),0) into v_received_base
        from public.doc_lines dl join public.docs dd on dd.id = dl.doc_id
       where dl.po_line_id = v_pl and dd.doc_type = 'RECEIVE' and not dd.voided;
      if v_received_base + v_bq > v_ordered_base then
        raise exception 'รับสินค้าเกินจำนวนสั่งซื้อ: % (สั่ง % หน่วยฐาน, รับแล้ว % หน่วยฐาน)', sk.code, v_ordered_base, v_received_base;
      end if;
    end if;
    v_sgn := case p_type when 'SALE' then -1 when 'RECEIVE' then 1 when 'RETURN' then 1
                         else case ref.doc_type when 'SALE' then 1 else -1 end end;

    if p_type = 'RETURN' and ref.id is not null and
       v_bq + coalesce((select sum(dl.base_qty) from doc_lines dl join docs dd on dd.id = dl.doc_id
                         where dd.ref_doc = ref.id and dd.doc_type = 'RETURN' and not dd.voided and dl.sku_id = sk.id and dl.unit_id = un.id), 0)
       > coalesce((select sum(base_qty) from doc_lines where doc_id = ref.id and sku_id = sk.id and unit_id = un.id), 0) then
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
    v_paid := coalesce(p_paid, v_tot);
    if v_paid < 0 or v_paid > v_tot then raise exception 'ยอดชำระต้องอยู่ระหว่าง 0 ถึงยอดสุทธิ'; end if;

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
create function settle_party(p_batch text, p_party uuid, p_amount numeric, p_method text default 'CASH', p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare u app_users; pk parties; r record; v_due numeric; v_rem numeric; v_x numeric; v_dir text; v_n int := 0;
begin
  select * into u from public._me();
  if u.id is null or u.role = 'VIEWER' then raise exception 'ไม่มีสิทธิ์ทำรายการ'; end if;
  if nullif(trim(p_batch), '') is null then raise exception 'รหัสรายการชำระไม่ถูกต้อง'; end if;
  perform pg_advisory_xact_lock(hashtextextended('settle_party:' || p_batch, 0));
  if exists (select 1 from public.payments where batch_id = p_batch) then return jsonb_build_object('dup', true); end if;
  if p_method not in ('CASH','TRANSFER') then raise exception 'วิธีชำระไม่ถูกต้อง'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'จำนวนเงินต้องมากกว่า 0'; end if;
  select * into pk from public.parties where id = p_party;
  if pk.id is null then raise exception 'ไม่พบคู่ค้า'; end if;
  v_dir := case pk.kind when 'CUSTOMER' then 'IN' else 'OUT' end;
  if v_dir = 'OUT' and not can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์จ่ายเจ้าหนี้'; end if;
  select * into pk from public.parties where id = p_party for update;
  if pk.id is null then raise exception 'ไม่พบคู่ค้า'; end if;
  v_dir := case pk.kind when 'CUSTOMER' then 'IN' else 'OUT' end;
  if v_dir = 'OUT' and not public.can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์จ่ายเจ้าหนี้'; end if;
  select coalesce(sum(total - paid), 0) into v_due from public.docs
   where party_id = p_party and doc_type in ('SALE','RECEIVE','OPENING') and not voided and total > paid;
  if p_amount > v_due then raise exception 'ยอดชำระ (%) เกินยอดค้าง (%)', p_amount, v_due; end if;
  v_rem := p_amount;
  for r in select id, total - paid as due from public.docs
            where party_id = p_party and doc_type in ('SALE','RECEIVE','OPENING') and not voided and total > paid
            order by created_at, id for update loop
    v_x := least(r.due, v_rem);
    update docs set paid = paid + v_x where id = r.id;
    insert into payments(batch_id, doc_id, party_id, direction, method, amount, user_id, note)
      values (p_batch, r.id, p_party, v_dir, p_method, v_x, u.id, p_note);
    v_rem := v_rem - v_x; v_n := v_n + 1;
    exit when v_rem <= 0;
  end loop;
  insert into audit_logs(user_id, action, detail)
    values (u.id, 'SETTLE_' || v_dir, jsonb_build_object('party', pk.name, 'amount', p_amount));
  return jsonb_build_object('dup', false, 'docs', v_n, 'amount', p_amount, 'remaining', v_due - p_amount);
end $$;

-- ===== 8. ปรับสต็อก / หมวดหมู่ / จัดกลุ่มสินค้า =====
-- ===== 8. ปรับสต็อก / หมวดหมู่ / จัดกลุ่มสินค้า =====
create function adjust_stock(p_client_id text, p_sku uuid, p_counted numeric, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u app_users; sk skus; v_delta numeric;
begin
  select * into u from public._me();
  if u.id is null or not public.can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์ปรับสต็อก'; end if;
  if nullif(trim(p_client_id), '') is null then raise exception 'รหัสคำขอไม่ถูกต้อง'; end if;
  perform pg_advisory_xact_lock(hashtextextended('adjust_stock:' || p_client_id, 0));
  if exists (select 1 from public.stock_moves where client_id = p_client_id) then return jsonb_build_object('dup', true); end if;
  if p_counted is null or p_counted < 0 then raise exception 'จำนวนที่นับได้ต้องไม่ติดลบ'; end if;
  select * into sk from skus where id = p_sku for update;
  if sk.id is null then raise exception 'ไม่พบสินค้า'; end if;
  v_delta := p_counted - sk.stock;
  -- บันทึกแม้ delta = 0 เพื่อให้ client_id เป็น idempotency record และไม่ถูกใช้ซ้ำภายหลัง
  insert into public.stock_moves(sku_id, qty, reason, client_id, note, created_by)
    values (sk.id, v_delta, 'ADJUST', p_client_id, p_note, u.id);
  insert into public.audit_logs(user_id, action, detail)
    values (u.id, 'ADJUST_STOCK', jsonb_build_object('sku', sk.code, 'from', sk.stock, 'to', p_counted));
  return jsonb_build_object('dup', false, 'delta', v_delta);
end $$;

-- RPC ที่ UI เรียกใช้เพื่อเพิ่ม/แก้ไขคู่ค้า (ไม่ใช้ direct table write fallback)
create or replace function public.upsert_party(
  p_id uuid default null,
  p_kind text default 'CUSTOMER',
  p_code text default null,
  p_name text default '',
  p_phone text default null,
  p_address text default null,
  p_credit_limit numeric default 0,
  p_active boolean default true
) returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  u public.app_users;
  v public.parties;
  v_kind text := upper(coalesce(nullif(trim(p_kind), ''), 'CUSTOMER'));
  v_name text := trim(coalesce(p_name, ''));
  v_credit numeric := coalesce(p_credit_limit, 0);
  v_code text := nullif(trim(p_code), '');
begin
  select * into u from public._me();
  if u.id is null or u.role = 'VIEWER' then raise exception 'ไม่มีสิทธิ์จัดการคู่ค้า'; end if;
  if v_kind not in ('CUSTOMER','SUPPLIER') then raise exception 'ประเภทคู่ค้าไม่ถูกต้อง'; end if;
  if v_name = '' then raise exception 'ต้องระบุชื่อคู่ค้า'; end if;
  if v_credit < 0 then raise exception 'วงเงินเชื่อต้องไม่ติดลบ'; end if;

  if p_id is null then
    insert into public.parties(kind, code, name, phone, address, credit_limit, active)
    values (v_kind, v_code, v_name, nullif(trim(p_phone), ''), nullif(trim(p_address), ''), v_credit, coalesce(p_active,true))
    returning * into v;
  else
    if not public.can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์แก้ไขคู่ค้า'; end if;
    select * into v from public.parties where id = p_id for update;
    if v.id is null then raise exception 'ไม่พบคู่ค้า'; end if;
    if v.kind <> v_kind and (
      exists (select 1 from public.docs where party_id = p_id) or
      exists (select 1 from public.purchase_orders where supplier_id = p_id) or
      exists (select 1 from public.payments where party_id = p_id)
    ) then raise exception 'ไม่สามารถเปลี่ยนประเภทคู่ค้าที่มีประวัติธุรกรรมแล้ว'; end if;
    update public.parties
       set kind = v_kind, code = v_code, name = v_name,
           phone = nullif(trim(p_phone), ''), address = nullif(trim(p_address), ''),
           credit_limit = v_credit, active = coalesce(p_active,true)
     where id = p_id returning * into v;
  end if;

  insert into public.audit_logs(user_id, action, detail)
  values (u.id, case when p_id is null then 'CREATE_PARTY' else 'UPDATE_PARTY' end,
          jsonb_build_object('party_id', v.id, 'kind', v.kind, 'code', v.code));
  return jsonb_build_object('id', v.id, 'code', v.code, 'kind', v.kind, 'name', v.name, 'active', v.active);
end;
$$;
revoke all on function public.upsert_party(uuid,text,text,text,text,text,numeric,boolean) from public, anon;
grant execute on function public.upsert_party(uuid,text,text,text,text,text,numeric,boolean) to authenticated;



create function set_product_categories(p_product uuid, p_cats uuid[]) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์แก้หมวดหมู่'; end if;
  delete from product_categories where product_id = p_product;
  insert into product_categories(product_id, category_id)
    select distinct p_product, c from unnest(coalesce(p_cats, '{}'::uuid[])) c;
end $$;

create function move_skus(p_ids uuid[], p_product uuid) returns int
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

create function create_group(p_name text, p_ids uuid[]) returns uuid
language plpgsql security definer set search_path = public as $$
declare pid uuid; c text;
begin
  if not can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์จัดกลุ่มสินค้า'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'ต้องระบุชื่อกลุ่ม'; end if;
  insert into products(name) values (trim(p_name)) returning id into pid;
  perform move_skus(p_ids, pid);
  return pid;
end $$;

create function remove_from_group(p_ids uuid[]) returns int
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
create function report_summary(p_from timestamptz, p_to timestamptz) returns jsonb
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
  foreach t in array array['app_users','products','skus','units','categories','product_categories','parties',
                           'purchase_orders','po_lines','docs','doc_lines','payments','stock_moves','settings','audit_logs'] loop
    execute format('alter table %I enable row level security', t);
  end loop;
  foreach t in array array['app_users','products','skus','units','categories','product_categories','parties',
                           'purchase_orders','po_lines','docs','doc_lines','payments','stock_moves','settings'] loop
    execute format('create policy read_all on %I for select to authenticated using (true)', t);
  end loop;
  foreach t in array array['products','skus','units','categories','product_categories','parties'] loop
    execute format('create policy write_mgr on %I for all to authenticated using (can_do(''STOCK_ADJ'')) with check (can_do(''STOCK_ADJ''))', t);
  end loop;
end $$;
create policy parties_staff_insert on parties for insert to authenticated with check (is_staff());
create policy read_mgr on audit_logs for select to authenticated using (is_manager());

revoke all on all tables in schema public from anon, authenticated;
grant usage on schema public to authenticated;
grant select on products, units, categories, product_categories, parties, purchase_orders, po_lines, docs, doc_lines,
                payments, stock_moves, settings, audit_logs, stock_check, v_open_docs, v_balances to authenticated;
revoke select on skus from authenticated;
grant select (id, product_id, seq, code, legacy_sku, variant, barcode, base_unit, stock, min_stock, active)
  on skus to authenticated;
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
  settle_party(text, uuid, numeric, text, text),
  adjust_stock(text, uuid, numeric, text), upsert_party(uuid, text, text, text, text, text, numeric, boolean),
  set_product_categories(uuid, uuid[]), move_skus(uuid[], uuid), create_group(text, uuid[]),
  remove_from_group(uuid[]), report_summary(timestamptz, timestamptz)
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
  ('shop', '{"name":"","address":"","phone":"","tax_id":""}');

notify pgrst, 'reload schema';