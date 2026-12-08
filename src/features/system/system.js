(function (global) {
  "use strict";
  function create(deps) {
    const { $, POSApi, toast, esc, nf, r2, uid, load, getState, getMeta, getPermissions, getPendingCount, getFailedCount } = deps;

    function info() {
      if (!$("#info")) return;
      const meta = getMeta(), state = getState(), permissions = getPermissions();
      $("#info").innerHTML = [
        ["แอป", esc(meta.appVersion)],
        ["ฐานข้อมูล", esc(meta.projectRef) + (meta.customConfig ? " (ตั้งค่าเอง)" : " (ค่าเริ่มต้น)")],
        ["ร้านค้า", esc(meta.shopName || "ไม่พบข้อมูลร้าน")],
        ["VAT", `${(Number(meta.vatRate) * 100).toFixed(2)}%`],
        ["เวอร์ชันฐานข้อมูล", esc(meta.dbVersion || "ไม่พบ")],
        ["ผู้ใช้", state.user ? `${esc(state.user.name)} · ${esc(state.user.role)}` : "ยังไม่มีสิทธิ์"],
        ["บิลรอส่ง", getPendingCount()],
        ["บิลไม่สำเร็จ", getFailedCount()]
      ].map(([label, value]) => `<div class="kv"><span class="m">${label}</span><span>${value}</span></div>`).join("");
      if ($("#cat-add")) $("#cat-add").disabled = !permissions.canEdit;
      if ($("#tst")) $("#tst").disabled = !permissions.canVoid;
    }

    const resultRow = (kind, title, detail) => `<li class="${kind}"><b>${kind === "ok" ? "✓" : kind === "no" ? "✗" : "!"}</b><span>${title}${detail ? `<small>${esc(detail)}</small>` : ""}</span></li>`;

    async function checkDatabase() {
      const list = $("#ul");
      list.innerHTML = "";
      const add = (kind, title, detail) => list.insertAdjacentHTML("beforeend", resultRow(kind, title, detail));
      for (const table of ["products", "skus", "units", "categories", "parties", "docs", "stock_moves"]) {
        const { count, error } = await POSApi.from(table).select("*", { count: "exact", head: true });
        if (error) add("no", `ตาราง ${table}`, error.message);
        else add("ok", `ตาราง ${table}: ${count} แถว`);
      }
      const { data: mismatches, error } = await POSApi.from("stock_check").select("code,stock,ledger").limit(5);
      if (error) add("no", "stock_check", error.message);
      else add(mismatches.length ? "no" : "ok", mismatches.length ? "สต็อกไม่ตรงสมุดบัญชี" : "สต็อกตรงกับสมุดบัญชีทุกรายการ", mismatches.length ? JSON.stringify(mismatches) : "");
      const state = getState();
      add(state.sellableCount ? "ok" : "no", `สินค้าที่ขายได้ (มีหน่วยขาย): ${state.sellableCount} จาก ${state.skuCount}`);
    }

    // ทดสอบฝั่งฐานข้อมูลแบบ rollback: ขาย → ส่งซ้ำ → กลับรายการ แล้วย้อนทั้งหมด ไม่ทิ้งบิล ไม่แตะกะ/รายงาน
    async function testDocumentFlow() {
      const list = $("#ul"), button = $("#tst"), permissions = getPermissions();
      list.innerHTML = "";
      const add = (kind, title, detail) => list.insertAdjacentHTML("beforeend", resultRow(kind, title, detail));
      if (!permissions.canVoid) return add("no", "ต้องใช้บัญชีเจ้าของ/ผู้จัดการ หรือผู้มีสิทธิ์กลับรายการก่อนทดสอบ");
      button.disabled = true;
      try {
        const started = performance.now();
        const { data, error } = await POSApi.rpc("selftest_post_doc");
        if (error) {
          const missing = /could not find the function|PGRST202/i.test(error.message || "");
          throw new Error(missing ? "ฐานข้อมูลยังไม่มี selftest_post_doc — รัน db/migrations/1.3.0.sql ก่อน" : error.message);
        }
        add("ok", `ทดสอบ ${data.sku} เสร็จใน ${Math.round(performance.now() - started)} ms (ทุกอย่างถูกย้อนกลับ ไม่มีบิลค้างในระบบ)`);
        add(data.afterSale === r2(data.before - 1) ? "ok" : "no", `สต็อกหลังขาย (${nf(data.before)} → ${nf(data.afterSale)})`);
        add(data.dup ? "ok" : "no", "ส่งซ้ำด้วยรหัสเดิม ไม่เกิดบิลซ้ำ");
        add(data.afterVoid === data.before ? "ok" : "no", `กลับรายการแล้วสต็อกกลับเท่าเดิม (${nf(data.afterVoid)})`);
      } catch (error) {
        add("no", "ทดสอบไม่สำเร็จ", error.message || JSON.stringify(error));
      } finally {
        button.disabled = false;
      }
    }

    function init() {
      $("#chk").onclick = checkDatabase;
      $("#tst").onclick = testDocumentFlow;
    }

    return Object.freeze({ init, info, checkDatabase, testDocumentFlow });
  }
  global.POSSystemFeature = Object.freeze({ create });
})(window);
