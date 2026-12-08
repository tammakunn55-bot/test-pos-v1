# SMART-POS 1.6.3 — Release notes

## Changes

- Require every RETURN document to reference a valid, non-voided SALE document.
- Verify that the return customer matches the original sale.
- Serialize returns against the original sale and include earlier lines in the same return when checking returned quantities; duplicate SKU lines can no longer bypass the quantity cap.
- Reject negative discounts and payment amounts outside the range 0..net total at the database boundary.
- Serialize counterparty sales/receipts and debt settlements with a party-row lock; serialize settlement batch IDs with a transaction advisory lock.
- Fail if debt settlement cannot allocate the full payment amount.
- Authenticate before returning an idempotent document result.
- Lock the PIN-attempt state row so concurrent wrong attempts cannot bypass the attempt counter.
- Require a minimum database schema version (1.2.4); incompatible clients disable business controls instead of attempting transactions against an older schema.
- Version the service-worker cache for this release and add 192px/512px PWA icons.
- Add Node.js smoke tests for version compatibility, local queue behavior, PWA assets, and key SQL guards.

## Upgrade

1. Take a verified Supabase database backup first.
2. For an existing installation, run `db/PATCH-1.6.3.sql` in Supabase SQL Editor.
3. Deploy the complete `SMART-POS` folder, including `sw.js`, `manifest.webmanifest`, and `assets/icons`.
4. Close/reopen the installed PWA or reload it after the new service worker activates.
5. Verify the database version shown in Settings is 1.2.4 or newer.
6. Run the smoke tests from the project directory with `node --test tests/smoke.test.cjs`.

For a new installation, use `db/FULL-INSTALL-1.6.3.sql` instead of the patch. Review the OWNER email near the end of that file before running it.

## Important validation limits

- SQL was reviewed and structurally checked, but was not executed against a live PostgreSQL/Supabase instance in this environment. Apply the patch to a staging project first and run the transaction scenarios before production.
- No live multi-device concurrency, browser checkout, printer, payment terminal, or restore-from-backup test was possible here.
- The existing delete PIN uses salted SHA-256. The attempt counter is now serialized, but replacing the PIN hash with a slow password hash (Argon2id/bcrypt/PBKDF2) requires a coordinated format migration and should be a separate security migration after confirming the available PostgreSQL extension/functions.
- The current business backup intentionally does not export Supabase Auth identities, RLS policies, secrets, or Storage object bytes. Those require a separate operator-controlled disaster-recovery procedure; do not treat the business JSON backup as a full Supabase project backup.
- LocalStorage has no atomic transaction across the pending and failed queue keys. Retry remains server-idempotent by client ID; an interrupted move can leave a duplicate local copy, but should not create a duplicate server document.

## SMART-POS 1.6.4 – Read-only health checks and sound feedback

- Database health check now inspects table accessibility/counts, schema version, active OWNER availability, recent document arithmetic, paid-amount bounds, and stock ledger differences.
- Removed the old live-document test flow from the health-check button. Health checks no longer create a sale or reversal document and do not mutate stock or financial records.
- Added optional local sound cues for successful server acknowledgement and rejected bill sync, with an enable/disable control and test sound.
- Improved mobile settings layout and touch target sizing.
- No database migration is required. Existing VAT, discount, rounding, payment, and stock calculation rules are intentionally unchanged.
- The financial audit currently checks up to the 5,000 most recent documents through the Data API; it is not a full accounting reconciliation or database backup.

## ตรวจระบบแบบอ่านอย่างเดียว (Audit refresh)
- ปรับหน้าตรวจระบบใหม่ให้ตรวจสิทธิ์อ่านตารางหลัก 11 ตาราง, schema_version, บัญชี OWNER, product_integrity_check(), สูตรยอด/ยอดชำระของเอกสารล่าสุด และสถานะคิวซิงก์
- แสดงจำนวนผ่าน/เตือน/ผิดพลาดแยกชัดเจน พร้อมระบุขอบเขต 5,000 เอกสาร ไม่แสดงผลเหมือนตรวจประวัติทั้งหมด
- ตรวจฐานข้อมูลผ่าน RPC ฝั่งเซิร์ฟเวอร์สำหรับ SKU, หน่วยขาย, บาร์โค้ดซ้ำ และสต็อกเทียบบัญชีเคลื่อนไหว
- การตรวจยังเป็น read-only ไม่สร้างบิล ไม่ปรับสต็อก และไม่แก้ไขยอดเงิน
- เพิ่ม automated regression tests และเปลี่ยน Service Worker cache เพื่อให้โหลดไฟล์ตรวจระบบใหม่
