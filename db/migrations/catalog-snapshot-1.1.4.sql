-- SMART-POS 1.1.4: consolidate six catalog reads into one RLS-respecting RPC.
-- Run after schema 1.1.0 and migrations through 1.1.3.
create or replace function public.catalog_snapshot()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_user public.app_users;
  v_cost boolean;
begin
  select * into v_user from public._me();
  if v_user.id is null then raise exception 'กรุณาเข้าสู่ระบบก่อนโหลดข้อมูลสินค้า'; end if;
  v_cost := public.can_do('STOCK_ADJ');
  return jsonb_build_object(
    'p', coalesce((select jsonb_agg(jsonb_build_object(
      'id', id, 'code', code, 'name', name, 'image_url', image_url
    ) order by id) from public.products), '[]'::jsonb),
    's', coalesce((select jsonb_agg(jsonb_build_object(
      'id', id, 'product_id', product_id, 'seq', seq, 'code', code,
      'variant', variant, 'barcode', barcode, 'base_unit', base_unit,
      'cost', case when v_cost then cost else null end, 'stock', stock, 'min_stock', min_stock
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
end;
$$;

revoke all on function public.catalog_snapshot() from public, anon;
grant execute on function public.catalog_snapshot() to authenticated;


revoke all on function public.catalog_snapshot() from public, anon;
grant execute on function public.catalog_snapshot() to authenticated;
