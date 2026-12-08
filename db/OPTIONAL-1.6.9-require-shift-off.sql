-- ไม่บังคับ: ค่าเริ่มต้นเป็น false อยู่แล้ว รันเฉพาะกรณีเคยเปิด require_shift ไว้ เพื่อให้ฐานข้อมูลไม่เรียกร้องการเปิดกะ
-- (หน้าเว็บ 1.6.9 ไม่มีระบบเปิด/ปิดกะแล้ว ตาราง shifts และฟังก์ชัน open_shift/close_shift คงไว้เพื่อประวัติเดิมและการสำรอง/กู้คืน)
update settings set value = 'false'::jsonb where key = 'require_shift';
