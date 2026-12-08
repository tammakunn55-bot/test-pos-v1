# SMART-POS 1.7.5 — Production hardening

## แก้ไขเพื่อความปลอดภัยของข้อมูล
- เปลี่ยนการบันทึกหน้าสินค้าให้เรียก RPC `save_product_editor` เพียงครั้งเดียว ทำให้ชื่อกลุ่ม, SKU, หน่วยขาย และหมวดหมู่บันทึกแบบ atomic (สำเร็จทั้งหมดหรือ rollback ทั้งหมด)
- ตรวจค่าหน่วยขายอย่างเข้มงวด ไม่แปลงอัตราส่วนว่าง/ศูนย์เป็น 1 โดยเงียบ ๆ
- ป้องกันการเปลี่ยนชื่อหรืออัตราส่วนหน่วยขายที่มีประวัติในบิล/ใบสั่งซื้อ เพราะข้อมูลประวัติเดิมอ้างอิง unit id และอัตราส่วนปัจจุบัน
- ป้องกันการลบหน่วยขายที่ถูกใช้ในบิลหรือใบสั่งซื้อ
- ทำให้การสร้างใบสั่งซื้อ lock SKU/หน่วยขายและ serialize client id เพื่อป้องกันการแก้หน่วยพร้อมกับสร้างใบสั่งซื้อ
- ปรับ trigger หมวดหมู่ให้ lock หมวดแม่ก่อนตรวจระดับ ป้องกันการเปลี่ยนโครงสร้างผิดระดับเมื่อมีการแก้ไขพร้อมกัน
- ปรับการจัดการข้อผิดพลาดหน้าหมวดหมู่ และแสดงชื่อหมวดย่อยพร้อมชื่อหมวดหลักในหน้าสินค้า
- ป้องกันการขายเชื่อขณะออฟไลน์ และบล็อกการขายเกินสต็อกสำเนาในเครื่อง (ยังต้องตรวจสต็อกกลางอีกครั้งเมื่อซิงก์)
- ปรับคิวบิลออฟไลน์ให้เก็บบิลไว้เมื่อคำขอเครือข่ายถูก reject, ตรวจ response ก่อนยืนยันคิว และลองส่งอีกครั้งเมื่อกลับมาเปิดแอป
- เปลี่ยน Service Worker cache เพื่อบังคับโหลดไฟล์เวอร์ชันใหม่

## การอัปเกรดฐานข้อมูลเดิม
- เพิ่มเลขฐานข้อมูลเป็น `1.2.6` เพื่อให้แอปตรวจได้ว่า RPC ชุดใหม่ติดตั้งแล้วจริง
1. สำรองข้อมูลจากหน้า ตั้งค่า → สำรองข้อมูล
2. ปิดแอปบนทุกอุปกรณ์ชั่วคราว
3. รัน `db/PATCH-1.7.5-production-hardening.sql` หนึ่งครั้งใน Supabase SQL Editor
4. อัปโหลดไฟล์แอป 1.7.5 และเปิดใหม่ทุกอุปกรณ์

ไม่ต้องรัน Full Install ซ้ำ และไม่ต้องลบข้อมูลเดิม

## การตรวจสอบ
- JavaScript syntax check ผ่านทุกไฟล์
- Automated smoke tests ผ่านทั้งหมด
- ตรวจสอบการอ้างอิงไฟล์ JavaScript ใน index.html ครบทุกไฟล์
- ยังต้องทดสอบ SQL patch บนฐานข้อมูลสำรอง/ทดสอบ และทดสอบ workflow จริงก่อนเปิดขายจริง


## Image display correction (1.7.5 image-fix1)
- Resolve product thumbnails from the current Storage convention `product-images/p/<products.id>.jpg`.
- Keep the previous `image_url` value as a fallback for older public URLs or legacy object names.
- No SQL migration, product-row update, object rename, or Storage deletion is required.
- Service-worker cache name changed so deployed clients fetch the corrected runtime and app code.
