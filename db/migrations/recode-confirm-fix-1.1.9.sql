-- SMART-POS DB patch 1.1.9
-- Fix: recode_skus() confirmation could be skipped by passing NULL.
-- In PL/pgSQL "NULL <> 'text'" is NULL (not true), so the old check never raised.
-- "is distinct from" treats NULL as different and rejects it.

begin;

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
commit;
