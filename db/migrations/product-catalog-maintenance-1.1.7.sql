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
