/* Read-only production diagnostics. Never writes business data. */
(function (global) {
  "use strict";
  function create(deps) {
    const { $, POSApi, esc, nf, getState, getMeta, getPermissions, getPendingCount, getFailedCount } = deps;
    let running = false;
    const TABLES = ["products", "skus", "units", "categories", "parties", "docs", "doc_lines", "payments", "stock_moves", "settings", "app_users"];
    const rows = [];
    const add = (severity, title, detail = "") => rows.push({ severity, title, detail });
    const resultRow = x => `<li class="${x.severity === "ok" ? "ok" : x.severity === "error" ? "no" : "warn"}"><b>${x.severity === "ok" ? "✓" : x.severity === "error" ? "✗" : "!"}</b><span>${esc(x.title)}${x.detail ? `<small>${esc(x.detail)}</small>` : ""}</span></li>`;
    function render(list) {
      const counts = { ok: 0, warn: 0, error: 0 };
      list.forEach(x => counts[x.severity]++);
      const status = counts.error ? "พบข้อผิดพลาด" : counts.warn ? "ผ่านบางส่วน · มีข้อควรตรวจ" : "ผ่านการตรวจที่ทำได้";
      $("#ul").innerHTML = `<li class="${counts.error ? "no" : counts.warn ? "warn" : "ok"}"><b>${counts.error ? "✗" : counts.warn ? "!" : "✓"}</b><span><strong>${status}</strong><small>ผ่าน ${nf(counts.ok)} · เตือน ${nf(counts.warn)} · ผิดพลาด ${nf(counts.error)}</small></span></li>` + list.map(resultRow).join("");
    }
    async function checkDatabase() {
      if (running) return;
      running = true;
      const button = $("#chk"); if (button) button.disabled = true;
      $("#ul").innerHTML = '<li class="warn"><span>กำลังตรวจสอบข้อมูลแบบอ่านอย่างเดียว…</span></li>';
      rows.length = 0;
      try {
        const state = getState() || {}, meta = getMeta() || {}, perms = getPermissions() || {};
        add("ok", "การเชื่อมต่อฐานข้อมูล", "คำสั่งอ่านข้อมูลเริ่มทำงานได้");
        // Verify actual table access and exact row counts without downloading all rows.
        const tableResults = await Promise.all(TABLES.map(async table => {
          try {
            const r = await POSApi.from(table).select("*", { count: "exact", head: true });
            if (r.error) return { severity: "error", title: `ตาราง ${table}`, detail: r.error.message };
            return { severity: "ok", title: `ตาราง ${table}`, detail: `อ่านได้ · ${nf(r.count || 0)} แถว` };
          } catch (e) { return { severity: "error", title: `ตาราง ${table}`, detail: e.message || String(e) }; }
        }));
        tableResults.forEach(x => add(x.severity, x.title, x.detail));

        try {
          const { data, error } = await POSApi.from("settings").select("key,value").eq("key", "schema_version").maybeSingle();
          if (error) add("error", "เวอร์ชันฐานข้อมูล", error.message);
          else {
            const version = data?.value == null ? "" : String(data.value).replace(/^"|"$/g, "");
            const compatible = !!version && !!global.POS_VERSION?.isDatabaseCompatible(version);
            add(compatible ? "ok" : "error", "เวอร์ชันฐานข้อมูล", version ? `พบ ${version} · แอปต้องการอย่างน้อย ${global.POS_VERSION?.dbPatch || "เวอร์ชันที่รองรับ"}` : "ไม่พบ schema_version");
          }
        } catch (e) { add("error", "เวอร์ชันฐานข้อมูล", e.message || String(e)); }

        try {
          const { data, error } = await POSApi.from("app_users").select("id,role,active").limit(1000);
          if (error) add("error", "สิทธิ์และบัญชีผู้ใช้", error.message);
          else {
            const users = data || [], owners = users.filter(x => String(x.role).toUpperCase() === "OWNER" && x.active === true).length;
            add(owners ? "ok" : "error", "บัญชีผู้ใช้", `${nf(users.length)} บัญชี · OWNER ที่เปิดใช้งาน ${nf(owners)}`);
            if (users.length === 1000) add("warn", "ขอบเขตบัญชีผู้ใช้", "อ่านตัวอย่างสูงสุด 1,000 บัญชี");
          }
        } catch (e) { add("error", "สิทธิ์และบัญชีผู้ใช้", e.message || String(e)); }

        // Server-side read-only integrity function covers all SKUs, duplicate barcodes and ledger differences.
        try {
          const { data, error } = await POSApi.rpc("product_integrity_check");
          if (error) add("error", "ตรวจความถูกต้องสินค้า/สต็อกจากฐานข้อมูล", `${error.message} · ต้องติดตั้ง Full Install ที่มี product_integrity_check()`);
          else {
            const checks = [
              ["สินค้าไม่มีหน่วยขาย", "missing_units"], ["หน่วยขายราคาศูนย์/ติดลบ", "zero_price_units"],
              ["สต็อกติดลบ", "negative_stock"], ["บาร์โค้ดซ้ำ", "barcode_duplicates"], ["สต็อกไม่ตรงบัญชีเคลื่อนไหว", "stock_mismatches"]
            ];
            add("ok", "ตรวจข้อมูลสินค้าฝั่งฐานข้อมูล", `ตรวจ ${nf(data?.sku_count || 0)} SKU · ${data?.checked_at || "เวลาตรวจไม่ระบุ"}`);
            checks.forEach(([label, key]) => {
              const count = Number(data?.[key]);
              add(Number.isFinite(count) && count === 0 ? "ok" : "error", label, Number.isFinite(count) ? `${nf(count)} รายการ` : "ผลตรวจไม่มีตัวเลขที่ถูกต้อง");
            });
          }
        } catch (e) { add("error", "ตรวจความถูกต้องสินค้า/สต็อกจากฐานข้อมูล", e.message || String(e)); }

        // Document checks are explicitly bounded and report the bound rather than implying full history.
        try {
          const { data, error } = await POSApi.from("docs").select("id,doc_no,subtotal,discount,tax,total,paid").order("created_at", { ascending: false }).limit(5000);
          if (error) add("error", "ตรวจสูตรยอดเอกสาร", error.message);
          else {
            const docs = data || [];
            const badMath = docs.filter(d => {
              const [s, off, tax, total] = [d.subtotal, d.discount, d.tax, d.total].map(Number);
              return ![s, off, tax, total].every(Number.isFinite) || Math.abs(total - (s - off + tax)) > .011 || off < 0 || off > s + .011;
            });
            const badPaid = docs.filter(d => { const paid = Number(d.paid), total = Number(d.total); return !Number.isFinite(paid) || !Number.isFinite(total) || paid < -.011 || paid > total + .011; });
            add(badMath.length ? "error" : "ok", "สูตรยอดเอกสาร", `${nf(badMath.length)} ผิดปกติ จาก ${nf(docs.length)} เอกสาร${badMath.length ? ` · ${badMath.slice(0, 5).map(d => d.doc_no || d.id).join(", ")}` : ""}`);
            add(badPaid.length ? "error" : "ok", "ยอดชำระ", `${nf(badPaid.length)} ผิดปกติ จาก ${nf(docs.length)} เอกสาร${badPaid.length ? ` · ${badPaid.slice(0, 5).map(d => d.doc_no || d.id).join(", ")}` : ""}`);
            if (docs.length === 5000) add("warn", "ขอบเขตประวัติเอกสาร", "ตรวจเฉพาะ 5,000 เอกสารล่าสุด ไม่ใช่ประวัติทั้งหมด");
          }
        } catch (e) { add("error", "ตรวจสูตรยอดเอกสาร", e.message || String(e)); }

        add(state.skuCount > 0 ? "ok" : "warn", "ข้อมูลสินค้าในเครื่อง", `${nf(state.skuCount || 0)} SKU · ขายได้ ${nf(state.sellableCount || 0)}`);
        add(getPendingCount() ? "warn" : "ok", "คิวบิลรอซิงก์", `${nf(getPendingCount())} บิล`);
        add(getFailedCount() ? "error" : "ok", "คิวบิลส่งไม่สำเร็จ", `${nf(getFailedCount())} บิล · ตรวจและส่งซ้ำก่อนปิดงาน`);
        add(perms.canEdit ? "ok" : "warn", "สิทธิ์แก้ไขข้อมูล", perms.canEdit ? "บัญชีนี้มีสิทธิ์แก้ไข" : "บัญชีนี้ไม่มีสิทธิ์แก้ไขสินค้า/ข้อมูลธุรกิจ");
        add("ok", "ขอบเขตการตรวจ", "อ่านอย่างเดียว ไม่สร้างบิล ไม่ปรับสต็อก ไม่แก้ยอดเงิน และไม่ลบข้อมูล");
      } catch (e) {
        add("error", "การตรวจสอบหยุดก่อนเสร็จ", e.message || String(e));
      } finally {
        render(rows);
        running = false;
        if (button) button.disabled = false;
      }
    }
    async function testDocumentFlow() {
      // Do not create a real document in production. Re-run the complete read-only diagnostic.
      await checkDatabase();
    }
    function info() {
      if (!$("#info")) return;
      const meta = getMeta(), state = getState(), permissions = getPermissions();
      $("#info").innerHTML = [["แอป", meta.appVersion], ["ฐานข้อมูล", meta.projectRef + (meta.customConfig ? " (ตั้งค่าเอง)" : " (ค่าเริ่มต้น)")], ["ร้านค้า", meta.shopName || "ไม่พบข้อมูลร้าน"], ["VAT", `${(Number(meta.vatRate) * 100).toFixed(2)}%`], ["เวอร์ชันฐานข้อมูล", meta.dbVersion || "ไม่พบ"], ["ผู้ใช้", state.user ? `${esc(state.user.name)} · ${esc(state.user.role)}` : "ยังไม่มีสิทธิ์"], ["บิลรอส่ง", getPendingCount()], ["บิลไม่สำเร็จ", getFailedCount()]].map(([k,v]) => `<div class="kv"><span class="m">${esc(k)}</span><span>${esc(v)}</span></div>`).join("");
      if ($("#cat-add")) $("#cat-add").disabled = !permissions.canEdit;
      if ($("#tst")) $("#tst").disabled = !permissions.canVoid;
    }
    function init() { if ($("#chk")) $("#chk").onclick = checkDatabase; if ($("#tst")) $("#tst").onclick = testDocumentFlow; }
    return Object.freeze({ init, info, checkDatabase, testDocumentFlow });
  }
  global.POSSystemFeature = Object.freeze({ create });
})(window);
