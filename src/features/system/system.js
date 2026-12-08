(function (global) {
  "use strict";
  function create(deps) {
    const { $, POSApi, toast, esc, nf, r2, uid, load, getState, getMeta, getPermissions, getPendingCount, getFailedCount } = deps;

    function info() {
      if (!$("#info")) return;
      const meta = getMeta(), state = getState(), permissions = getPermissions();
      $("#info").innerHTML = [
        ["แอป", meta.appVersion],
        ["ฐานข้อมูล", meta.projectRef + (meta.customConfig ? " (ตั้งค่าเอง)" : " (ค่าเริ่มต้น)")],
        ["ร้านค้า", meta.shopName || "ไม่พบข้อมูลร้าน"],
        ["VAT", `${(Number(meta.vatRate) * 100).toFixed(2)}%`],
        ["เวอร์ชันฐานข้อมูล", meta.dbVersion || "ไม่พบ"],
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

    async function testDocumentFlow() {
      const list = $("#ul"), button = $("#tst"), permissions = getPermissions();
      list.innerHTML = "";
      const add = (kind, title, detail) => list.insertAdjacentHTML("beforeend", resultRow(kind, title, detail));
      if (!permissions.canVoid) return add("no", "ต้องใช้บัญชีเจ้าของ/ผู้จัดการ หรือผู้มีสิทธิ์กลับรายการก่อนทดสอบ");
      button.disabled = true;
      try {
        const sku = getState().skus.find(item => item.stock >= 1);
        if (!sku) return add("no", "ไม่มีสินค้าที่มีสต็อกให้ทดสอบ");
        const unit = sku.units.find(item => item.r === 1) || sku.units[0];
        const clientId = "test-" + uid();
        const lines = [{ sku_id: sku.id, unit_id: unit.id, qty: 1 }];
        const readStock = async () => {
          const result = await POSApi.from("skus").select("stock").eq("id", sku.id).single();
          if (result.error) throw result.error;
          return Number(result.data.stock);
        };
        const before = await readStock(), started = performance.now();
        const sale = await POSApi.rpc("post_doc", { p_client_id: clientId, p_type: "SALE", p_lines: lines });
        if (sale.error) throw sale.error;
        add("ok", `ขายทดสอบ ${sku.code} 1 ${unit.n} ได้เลขที่ ${sale.data.doc_no} ใน ${Math.round(performance.now() - started)} ms`);
        const afterSale = await readStock();
        add(afterSale === r2(before - unit.r) ? "ok" : "no", `สต็อกหลังขาย (${nf(before)} → ${nf(afterSale)})`);
        const duplicate = await POSApi.rpc("post_doc", { p_client_id: clientId, p_type: "SALE", p_lines: lines });
        add(!duplicate.error && duplicate.data && duplicate.data.dup && duplicate.data.id === sale.data.id ? "ok" : "no", "ส่งซ้ำด้วยรหัสเดิม ไม่เกิดบิลซ้ำ", duplicate.error ? duplicate.error.message : "");
        const reversal = await POSApi.rpc("post_doc", { p_client_id: "void-" + clientId, p_type: "VOID", p_ref_doc: sale.data.id });
        if (reversal.error) throw new Error(`ขายทดสอบสำเร็จแต่กลับรายการไม่สำเร็จ (บิล ${sale.data.doc_no} ยังอยู่): ${reversal.error.message}`);
        const afterVoid = await readStock();
        add(afterVoid === before ? "ok" : "no", `กลับรายการแล้วสต็อกกลับเท่าเดิม (${nf(afterVoid)})`);
        await load();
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
