-- ============================================================================
-- SMART-POS: ตั้งอีเมลของคุณเป็นบัญชีเจ้าของร้าน (OWNER) ครั้งแรก
-- ----------------------------------------------------------------------------
-- ก่อนรัน:
--   1) Supabase → Authentication → Users → Add user → ใส่อีเมล + รหัสผ่าน และติ๊ก "Auto Confirm User"
--   2) แก้อีเมลในบรรทัด  v_email  ด้านล่างให้เป็นอีเมลเดียวกับข้อ 1 (และแก้ชื่อที่แสดงได้ที่ v_name)
--   3) วางทั้งไฟล์ใน SQL Editor แล้วกด Run
-- รันซ้ำได้ปลอดภัย: ถ้าอีเมลนี้มีใน app_users แล้ว จะปรับเป็น OWNER และเปิดใช้งานให้
-- ใช้ได้ทั้งตอนติดตั้งครั้งแรก และตอนกู้สิทธิ์เจ้าของที่ล็อกตัวเองออก
-- ต้องรันหลังติดตั้งฐานข้อมูล (FULL-INSTALL) เสร็จแล้ว
-- ============================================================================
do $$
declare
  v_email text := lower(trim('YOUR_EMAIL@example.com'));   -- <== แก้ตรงนี้: อีเมลของคุณ
  v_name  text := 'เจ้าของร้าน';                            -- <== ชื่อที่แสดงในระบบ (แก้ได้)
  v_uid   uuid;
  v_app   uuid;
  v_other int;
begin
  if v_email = '' or v_email like 'your\_email@%' then
    raise exception 'ยังไม่ได้แก้อีเมล: แก้ค่า v_email ในบรรทัดบนสุดของ DO block ให้เป็นอีเมลของคุณก่อน';
  end if;

  select id into v_uid from auth.users where lower(email) = v_email;
  if v_uid is null then
    raise exception 'ไม่พบอีเมล % ใน Authentication → Users: สร้างผู้ใช้ก่อน (Add user + Auto Confirm) แล้วรันใหม่', v_email;
  end if;

  select count(*) into v_other from public.app_users where role = 'OWNER' and active and auth_id <> v_uid;

  insert into public.app_users(auth_id, email, name, role, active)
  values (v_uid, v_email, coalesce(nullif(trim(v_name), ''), 'เจ้าของร้าน'), 'OWNER', true)
  on conflict (auth_id) do update
    set role = 'OWNER', active = true, email = excluded.email
  returning id into v_app;

  insert into public.audit_logs(user_id, action, detail)
  values (v_app, 'SET_FIRST_OWNER', jsonb_build_object('email', v_email, 'other_active_owners', v_other));

  raise notice 'ตั้ง % เป็นเจ้าของร้าน (OWNER) เรียบร้อย — ตอนนี้เข้าสู่ระบบด้วยอีเมลนี้ได้เลย%', v_email,
    case when v_other > 0 then format(' (หมายเหตุ: มีเจ้าของที่ใช้งานอยู่คนอื่นอีก %s คน)', v_other) else '' end;
end $$;

-- ตรวจผล: ควรเห็นอีเมลของคุณ role = OWNER, active = true
select email, name, role, active from public.app_users order by created_at;
