/* Full business-data backup and guarded transactional restore for schema 1.1.0.
   User/account records, settings, audit history and Storage binaries are intentionally excluded. */
(function (global) {
  "use strict";
  const FORMAT = "SMART_POS_BACKUP";
  const FORMAT_VERSION = 2;
  const SCHEMA_FINGERPRINT = "smart-pos-schema-1.1.0-16-table";
  const TABLES = [
    "products", "categories", "parties", "skus", "units", "product_categories",
    "shifts", "purchase_orders", "po_lines", "docs", "doc_lines", "payments", "stock_moves"
  ];
  const ORDER_FIELDS = {
    products: ["id"], categories: ["id"], parties: ["id"], skus: ["id"], units: ["id"],
    product_categories: ["product_id", "category_id"], shifts: ["id"], purchase_orders: ["id"],
    po_lines: ["id"], docs: ["id"], doc_lines: ["id"], payments: ["id"], stock_moves: ["id"]
  };
  const MAX_FILE_BYTES = 10 * 1024 * 1024;
  const MAX_ROWS_PER_TABLE = 250000;
  const MAX_TOTAL_ROWS = 500000;
  const $ = id => global.document.getElementById(id);
  const say = message => { const el = $("backup-status"); if (el) el.textContent = message; };

  async function readTable(api, table) {
    const rows = []; let from = 0;
    for (;;) {
      let query = api.from(table).select("*");
      for (const field of ORDER_FIELDS[table]) query = query.order(field, { ascending: true });
      const { data, error } = await query.range(from, from + 499);
      if (error) throw new Error(`${table}: ${error.message || error}`);
      const page = data || [];
      rows.push(...page);
      if (rows.length > MAX_ROWS_PER_TABLE) throw new Error(`${table}: มีข้อมูลเกินขีดจำกัด ${MAX_ROWS_PER_TABLE.toLocaleString()} แถว`);
      if (page.length < 500) break;
      from += 500;
    }
    return rows;
  }

  function checksumPayload(payload) {
    const copy = { ...payload };
    delete copy.integrity;
    return JSON.stringify(copy);
  }
  async function sha256(text) {
    if (!global.crypto?.subtle || !global.TextEncoder) return null;
    const bytes = new TextEncoder().encode(text);
    const digest = await global.crypto.subtle.digest("SHA-256", bytes);
    return Array.from(new Uint8Array(digest), b => b.toString(16).padStart(2, "0")).join("");
  }

  async function exportBackup(api, context) {
    if (context.role !== "OWNER") throw new Error("สำรองข้อมูลได้เฉพาะบัญชี OWNER");
    const authResult = await api.auth().getUser();
    if (authResult.error || !authResult.data?.user?.id) throw new Error("ตรวจสอบบัญชีผู้ใช้ปัจจุบันไม่ได้");
    const data = {};
    let totalRows = 0;
    for (const table of TABLES) {
      data[table] = await readTable(api, table);
      totalRows += data[table].length;
      if (totalRows > MAX_TOTAL_ROWS) throw new Error(`ข้อมูลรวมเกินขีดจำกัด ${MAX_TOTAL_ROWS.toLocaleString()} แถว`);
    }
    const payload = {
      format: FORMAT,
      formatVersion: FORMAT_VERSION,
      schemaFingerprint: SCHEMA_FINGERPRINT,
      schemaVersion: context.dbVersion || null,
      createdAt: new Date().toISOString(),
      appVersion: global.POS_VERSION?.app || "unknown",
      sourceAuthUserId: authResult.data.user.id,
      scope: "all-13-business-tables-visible-to-current-authenticated-user-under-RLS",
      coverage: "complete-business-tables-for-schema-1.1.0; excludes-app_users-settings-audit_logs-and-storage-binaries",
      tables: TABLES.slice(),
      rowCount: totalRows,
      data
    };
    const digest = await sha256(checksumPayload(payload));
    if (!digest) throw new Error("อุปกรณ์ไม่รองรับ SHA-256 จึงไม่สร้างไฟล์สำรองที่ตรวจสอบความถูกต้องได้");
    payload.integrity = { algorithm: "SHA-256", digest };
    if (new TextEncoder().encode(JSON.stringify(payload)).length > MAX_FILE_BYTES) {
      throw new Error("ไฟล์สำรองมีขนาดเกิน 10 MB; ยังไม่รองรับการ Restore ผ่าน RPC ในขนาดนี้");
    }
    return payload;
  }

  function validateBackup(value, context) {
    const errors = [], warnings = [];
    let totalRows = 0;
    if (!value || typeof value !== "object" || Array.isArray(value)) {
      errors.push("ไฟล์ไม่ใช่ JSON Object");
      return { valid: false, safeForRestore: false, errors, warnings, totalRows };
    }
    if (value.format !== FORMAT) errors.push("ไม่ใช่ไฟล์สำรอง SMART-POS");
    if (value.formatVersion !== FORMAT_VERSION) errors.push("เวอร์ชันรูปแบบไฟล์ไม่รองรับ; ไฟล์ V1.3.4/V1.3.5 ไม่ใช่ Full Backup");
    if (value.schemaFingerprint !== SCHEMA_FINGERPRINT) errors.push("Schema Fingerprint ไม่ตรงกับฐานข้อมูล SMART-POS 1.1.0");
    if (!Array.isArray(value.tables) || JSON.stringify(value.tables) !== JSON.stringify(TABLES)) errors.push("รายการตารางในไฟล์ไม่ตรงกับรายการที่ระบบรองรับ");
    if (context.dbVersion && value.schemaVersion !== context.dbVersion) errors.push("Schema Version ของไฟล์ไม่ตรงกับฐานข้อมูลปัจจุบัน");
    if (!value.sourceAuthUserId || !/^[0-9a-f-]{36}$/i.test(value.sourceAuthUserId)) errors.push("ไม่มีรหัสบัญชีผู้ใช้ต้นทางที่ถูกต้อง");
    if (context.authUserId && value.sourceAuthUserId !== context.authUserId) errors.push("ไฟล์นี้สร้างจากบัญชี Supabase อื่น; Restore ถูกจำกัดให้ใช้บัญชีเจ้าของเดิม");
    if (!value.data || typeof value.data !== "object" || Array.isArray(value.data)) {
      errors.push("ไม่พบข้อมูลตารางในไฟล์");
    } else {
      TABLES.forEach(table => {
        if (!Array.isArray(value.data[table])) errors.push(`ไม่มีข้อมูลตาราง ${table} หรือรูปแบบไม่ถูกต้อง`);
        else {
          totalRows += value.data[table].length;
          if (value.data[table].length > MAX_ROWS_PER_TABLE) errors.push(`${table} มีจำนวนแถวเกินขีดจำกัด`);
          if (value.data[table].some(row => !row || typeof row !== "object" || Array.isArray(row))) errors.push(`${table} มีแถวข้อมูลที่ไม่ใช่ Object`);
        }
      });
      Object.keys(value.data).forEach(table => { if (!TABLES.includes(table)) errors.push(`พบตารางที่ไม่อยู่ในรายการอนุญาต: ${table}`); });
    }
    if (totalRows > MAX_TOTAL_ROWS) errors.push("จำนวนข้อมูลรวมเกินขีดจำกัด");
    if (value.rowCount !== totalRows) errors.push("จำนวนแถวรวมไม่ตรงกับข้อมูลจริง");
    if (!value.createdAt || Number.isNaN(Date.parse(value.createdAt))) errors.push("วันเวลาสำรองข้อมูลไม่ถูกต้อง");
    if (!value.integrity || value.integrity.algorithm !== "SHA-256" || !/^[a-f0-9]{64}$/i.test(value.integrity.digest || "")) errors.push("ไม่มีค่า SHA-256 ที่ถูกต้อง");
    return { valid: errors.length === 0, safeForRestore: false, errors, warnings, totalRows };
  }

  async function verifyIntegrity(value) {
    if (!value?.integrity) return { checked: false, valid: false, reason: "ไม่มีค่า SHA-256" };
    if (value.integrity.algorithm !== "SHA-256") return { checked: true, valid: false, reason: "ไม่รองรับอัลกอริทึม" };
    const actual = await sha256(checksumPayload(value));
    if (!actual) return { checked: false, valid: false, reason: "อุปกรณ์ไม่รองรับ Web Crypto" };
    return { checked: true, valid: actual === value.integrity.digest, reason: actual === value.integrity.digest ? "SHA-256 ถูกต้อง" : "SHA-256 ไม่ตรง ไฟล์อาจถูกแก้ไขหรือเสียหาย" };
  }

  function download(payload) {
    const blob = new Blob([JSON.stringify(payload)], { type: "application/json;charset=utf-8" });
    const url = URL.createObjectURL(blob), a = global.document.createElement("a");
    a.href = url; a.download = `smart-pos-full-backup-${new Date().toISOString().replace(/[:.]/g, "-")}.json`;
    global.document.body.appendChild(a); a.click(); a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  }

  async function getSelectedBackup(context) {
    const file = $("backup-file")?.files?.[0];
    if (!file) throw new Error("กรุณาเลือกไฟล์สำรองก่อน");
    if (file.size > MAX_FILE_BYTES) throw new Error("ไฟล์ใหญ่เกิน 10 MB; ไม่ส่งข้อมูลขนาดใหญ่นี้ไปยัง RPC");
    const parsed = JSON.parse(await file.text());
    const result = validateBackup(parsed, context);
    const integrity = await verifyIntegrity(parsed);
    if (integrity.checked && !integrity.valid) result.errors.push(integrity.reason);
    else if (!integrity.checked) result.errors.push(integrity.reason);
    result.valid = result.errors.length === 0;
    if (!result.valid) throw new Error(result.errors.join("; "));
    return { parsed, result };
  }

  function init({ api, getContext }) {
    const exportBtn = $("backup-export"), fileInput = $("backup-file"), validateBtn = $("backup-validate"), restoreBtn = $("backup-restore");
    exportBtn?.addEventListener("click", async () => {
      exportBtn.disabled = true; say("กำลังสำรองข้อมูลธุรกิจทั้ง 13 ตาราง...");
      try {
        const payload = await exportBackup(api, getContext()); download(payload);
        const counts = TABLES.map(t => `${t}: ${payload.data[t].length}`).join(" | ");
        say(`สร้าง Full Business Backup แล้ว (${payload.rowCount.toLocaleString()} แถว). ${counts}. ไม่รวมผู้ใช้ การตั้งค่า ประวัติ Audit และไฟล์จริงใน Storage`);
      } catch (e) { say(`สำรองข้อมูลไม่สำเร็จ: ${e.message || e}`); }
      finally { exportBtn.disabled = false; }
    });
    validateBtn?.addEventListener("click", async () => {
      validateBtn.disabled = true; say("กำลังตรวจสอบ Schema, บัญชีต้นทาง และ SHA-256...");
      try {
        const current = getContext();
        if (current.role !== "OWNER") throw new Error("ตรวจสอบหรือ Restore ไฟล์ได้เฉพาะบัญชี OWNER");
        const auth = await api.auth().getUser();
        if (auth.error) throw auth.error;
        const { parsed, result } = await getSelectedBackup({ ...current, authUserId: auth.data?.user?.id });
        const counts = TABLES.map(t => `${t}: ${parsed.data[t].length}`).join(" | ");
        say(`ผ่านการตรวจสอบเบื้องต้น รวม ${result.totalRows.toLocaleString()} แถว. ${counts}. Restore ใช้โหมดแทนที่ข้อมูลธุรกิจทั้งหมด`);
      } catch (e) { say(`ไม่ผ่านการตรวจสอบ: ${e.message || e}`); }
      finally { validateBtn.disabled = false; }
    });
    restoreBtn?.addEventListener("click", async () => {
      restoreBtn.disabled = true;
      try {
        const auth = await api.auth().getUser();
        if (auth.error || !auth.data?.user?.id) throw new Error("ไม่พบเซสชันผู้ใช้");
        const current = getContext();
        if (current.role !== "OWNER") throw new Error("Restore ได้เฉพาะบัญชี OWNER");
        const context = { ...current, authUserId: auth.data.user.id };
        const { parsed, result } = await getSelectedBackup(context);
        const confirmation = global.prompt(
          `คำเตือน: Restore จะแทนที่ข้อมูลธุรกิจทั้งหมดในฐานข้อมูลนี้ (${result.totalRows.toLocaleString()} แถว) และไม่สามารถยกเลิกจากหน้าเว็บได้\n\nพิมพ์ RESTORE เพื่อยืนยัน`
        );
        if (confirmation !== "RESTORE") { say("ยกเลิก Restore แล้ว ไม่มีการส่งคำสั่งไปฐานข้อมูล"); return; }
        say("กำลัง Restore แบบ Transaction; ห้ามปิดหน้านี้...");
        const { data, error } = await api.rpc("restore_business_backup", { p_payload: parsed });
        if (error) throw error;
        say(`Restore สำเร็จ: ${JSON.stringify(data)}. กรุณาโหลดหน้าเว็บใหม่`);
      } catch (e) { say(`Restore ไม่สำเร็จ และ Transaction ถูกยกเลิก: ${e.message || e}`); }
      finally { restoreBtn.disabled = false; }
    });
  }

  global.POSBackup = Object.freeze({ init, validateBackup, verifyIntegrity, tables: TABLES.slice(), restoreEnabled: true });
})(window);
