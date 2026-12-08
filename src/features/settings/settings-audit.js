/* Read-only configuration audit. This module deliberately does not write DB settings. */
(function (global) {
  "use strict";
  function create(options) {
    const $ = options.$;
    const getMeta = options.getMeta;
    const getConfig = options.getConfig;
    function jwtRole(key) {
      try {
        const part = String(key || "").split(".")[1];
        if (!part) return null;
        const normalized = part.replace(/-/g, "+").replace(/_/g, "/");
        return JSON.parse(global.atob(normalized)).role || null;
      } catch (_) { return null; }
    }
    function inspect() {
      const meta = getMeta() || {};
      const config = getConfig() || {};
      const role = jwtRole(config.key);
      const checks = [];
      const add = (label, ok, detail, severity = "warning") => checks.push({ label, ok: !!ok, detail, severity });
      add("Supabase URL", /^https:\/\/[a-z0-9-]+\.supabase\.co\/?$/i.test(config.url || ""), config.url ? "ใช้ HTTPS และรูปแบบ Project URL" : "ยังไม่พบ Project URL", "error");
      const isPublishable = /^sb_publishable_[A-Za-z0-9_-]+$/.test(config.key || "");
      add("คีย์สำหรับเว็บ", isPublishable || role === "anon", isPublishable ? "publishable key" : role ? `JWT role: ${role}` : "ตรวจชนิดคีย์ไม่ได้; ใช้ anon/publishable key เท่านั้น", "error");
      add("Database version", !!meta.dbVersion && String(meta.dbVersion).split(".")[0] === String(meta.dbMajor || "1"), meta.dbVersion ? `พบ ${meta.dbVersion}` : "ไม่พบ schema_version ใน settings", "error");
      add("ชื่อร้าน", !!meta.shopName && meta.shopName !== "ยังไม่ตั้งชื่อร้าน", meta.shopName || "ยังไม่ตั้งชื่อร้าน");
      const vat = Number(meta.vatRate);
      add("VAT", Number.isFinite(vat) && vat >= 0 && vat <= 1, Number.isFinite(vat) ? `${Math.round(vat * 10000) / 100}%` : "ค่า VAT ไม่ถูกต้อง", "error");
      return checks;
    }
    function render() {
      const root = $("#settings-audit-results");
      if (!root) return [];
      const checks = inspect();
      root.replaceChildren();
      const summary = global.document.createElement("p");
      const errors = checks.filter(x => !x.ok && x.severity === "error").length;
      const warnings = checks.filter(x => !x.ok && x.severity !== "error").length;
      summary.textContent = errors ? `พบข้อผิดพลาด ${errors} รายการ และข้อควรตรวจสอบ ${warnings} รายการ` : warnings ? `ค่าหลักผ่าน แต่มี ${warnings} รายการที่ควรตรวจสอบ` : "ค่าตั้งค่าที่ตรวจได้ผ่านทั้งหมด";
      root.appendChild(summary);
      const list = global.document.createElement("ul");
      checks.forEach(item => {
        const li = global.document.createElement("li");
        li.textContent = `${item.ok ? "ผ่าน" : item.severity === "error" ? "ผิดพลาด" : "ตรวจสอบ"} — ${item.label}: ${item.detail}`;
        list.appendChild(li);
      });
      root.appendChild(list);
      return checks;
    }
    function init() { const button = $("#settings-audit-run"); if (button) button.addEventListener("click", render); }
    return Object.freeze({ init, inspect, render });
  }
  global.POSSettingsAudit = Object.freeze({ create });
})(window);
