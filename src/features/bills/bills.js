(function (global) {
  "use strict";
  function create(deps) {
    const { $, POSApi, toast, fmt, nf, esc, r2, uid, dstr, receipt, load: loadApp, getState, getVAT, canVoid } = deps;
    const TYPE = { SALE: "ขาย", RECEIVE: "รับสินค้า", RETURN: "คืนสินค้า", VOID: "กลับรายการ", OPENING: "ยอดยกมา" };
    const PM = { CASH: "เงินสด", TRANSFER: "โอน", CREDIT: "ขายเชื่อ" };
    let rows = [], returnClientId = null;
    function init() { if (!$("#bf").value) $("#bf").value = $("#bto").value = dstr(new Date()); return load(); }
    async function load() {
      const fromText = $("#bf").value, toText = $("#bto").value;
      if (!fromText || !toText || fromText > toText) return toast("กรุณาตรวจสอบช่วงวันที่เอกสาร");
      const from = new Date(fromText + "T00:00:00"), to = new Date(toText + "T00:00:00"); to.setDate(to.getDate() + 1);
      let query = POSApi.from("docs").select("id,doc_no,doc_type,total,paid,voided,pay_method,subtotal,discount,tax,party_id,ref_doc,note,created_at")
        .gte("created_at", from.toISOString()).lt("created_at", to.toISOString()).order("created_at", { ascending: false }).limit(200);
      if ($("#bt").value) query = query.eq("doc_type", $("#bt").value);
      const number = $("#bq").value.trim(); if (number) query = query.ilike("doc_no", `%${number}%`);
      const { data, error } = await query;
      if (error) return toast(error.message);
      rows = data || []; const parties = getState().PN;
      $("#bl").innerHTML = rows.length ? rows.map((bill, index) => `<li data-i="${index}" style="cursor:pointer"><div><b>${esc(bill.doc_no)}</b> <span class="tag">${TYPE[bill.doc_type] || esc(bill.doc_type)}</span>${bill.voided ? ' <span class="tag low">ยกเลิกแล้ว</span>' : ""}${+bill.total > +bill.paid && !bill.voided && bill.doc_type !== "VOID" ? ' <span class="tag">ค้างชำระ</span>' : ""}<br><small class="m">${new Date(bill.created_at).toLocaleString("th-TH", { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" })} ${esc(parties.get(bill.party_id) || "")}</small></div><b>${fmt(bill.total)}</b></li>`).join("") : '<li class="m">ไม่พบเอกสาร</li>';
      $("#bc").textContent = rows.length >= 200 ? "แสดง 200 รายการล่าสุด ใช้ตัวกรองเพื่อจำกัดผล" : `${rows.length} รายการ`;
    }
    $("#bgo").onclick = load;
    $("#bq").addEventListener("keydown", event => { if (event.key === "Enter") load(); });
    $("#bl").addEventListener("click", event => { const item = event.target.closest("li[data-i]"); if (item) open(rows[Number(item.dataset.i)]); });
    async function open(bill) {
      if (!bill) return;
      const { data: lines, error } = await POSApi.from("doc_lines").select("sku_id,unit_id,qty,unit_price,line_total,base_qty").eq("doc_id", bill.id);
      if (error) return toast(error.message);
      const state = getState(), parties = state.PN;
      const items = (lines || []).map(line => { const sku = state.S.find(item => item.id === line.sku_id) || { name: "(ไม่พบสินค้า)", v: "", units: [], unit: "" }, unit = sku.units.find(item => item.id === line.unit_id); return { s: sku, u: unit, un: unit ? unit.n : sku.unit, q: +line.qty, p: +line.unit_price, a: +line.line_total, bq: +line.base_qty, sku: line.sku_id, uid: line.unit_id }; });
      const canReverse = ["SALE", "RECEIVE", "RETURN"].includes(bill.doc_type) && !bill.voided && canVoid();
      $("#dr").innerHTML = `<h2>${esc(bill.doc_no)} <small>${TYPE[bill.doc_type] || esc(bill.doc_type)}</small></h2><div class="m sm">${new Date(bill.created_at).toLocaleString("th-TH")} ${esc(parties.get(bill.party_id) || "")} ${bill.voided ? "· ยกเลิกแล้ว" : ""}</div>
        <table class="lt">${items.map(item => `<tr><td>${esc(item.s.name)} <small>${esc(item.s.v)}</small></td><td class="r">${nf(item.q)} ${esc(item.un)}</td><td class="r">${fmt(item.a)}</td></tr>`).join("")}</table>
        <div class="kv"><span>รวม</span><span>${fmt(bill.subtotal)}</span></div>${+bill.discount ? `<div class="kv"><span>ส่วนลด</span><span>-${fmt(bill.discount)}</span></div>` : ""}${+bill.tax ? `<div class="kv"><span>ภาษี</span><span>${fmt(bill.tax)}</span></div>` : ""}
        <div class="kv"><b>สุทธิ</b><b>${fmt(bill.total)}</b></div><div class="kv"><span>ชำระแล้ว (${PM[bill.pay_method] || "-"})</span><span>${fmt(bill.paid)}</span></div>${bill.note ? `<div class="m sm">${esc(bill.note)}</div>` : ""}
        <div class="row">${bill.doc_type === "SALE" ? '<button id="bd-pr">พิมพ์ใบเสร็จ</button>' : ""}${bill.doc_type === "SALE" && !bill.voided && canVoid() ? '<button id="bd-rt">คืนสินค้า</button>' : ""}${canReverse ? '<button id="bd-vd">กลับรายการทั้งใบ</button>' : ""}<button id="bd-cx">ปิด</button></div>`;
      $("#dr").classList.add("on"); $("#bd-cx").onclick = () => $("#dr").classList.remove("on");
      if ($("#bd-pr")) $("#bd-pr").onclick = () => receipt({ no: bill.doc_no, at: new Date(bill.created_at).toLocaleString("th-TH"), cn: parties.get(bill.party_id) || "", sub: +bill.subtotal, disc: +bill.discount, tot: +bill.total, pm: bill.pay_method, recv: +bill.paid, chg: 0, items: items.map(item => ({ name: item.s.name, v: item.s.v, u: item.un, q: item.q, p: item.p, a: item.a })), tax: +bill.tax });
      if ($("#bd-vd")) $("#bd-vd").onclick = () => voidDocument(bill);
      if ($("#bd-rt")) $("#bd-rt").onclick = () => returnForm(bill, items);
    }
    async function voidDocument(bill) {
      if (!confirm(`กลับรายการ ${bill.doc_no} ทั้งใบ? สต็อกและยอดเงินจะถูกปรับคืน`)) return;
      const { data, error } = await POSApi.rpc("post_doc", { p_client_id: "void-" + bill.id, p_type: "VOID", p_ref_doc: bill.id });
      if (error) return toast(error.message);
      $("#dr").classList.remove("on"); toast(`กลับรายการแล้ว (${data.doc_no})`); await load(); await loadApp();
    }
    async function returnForm(bill, items) {
      const { data: returnedDocs, error: returnedError } = await POSApi.from("docs").select("id").eq("ref_doc", bill.id).eq("doc_type", "RETURN").eq("voided", false);
      if (returnedError) return toast(returnedError.message);
      const returned = {};
      if (returnedDocs?.length) {
        const { data: returnLines, error } = await POSApi.from("doc_lines").select("sku_id,base_qty").in("doc_id", returnedDocs.map(item => item.id));
        if (error) return toast(error.message);
        (returnLines || []).forEach(line => returned[line.sku_id] = (returned[line.sku_id] || 0) + +line.base_qty);
      }
      const sold = {}; items.forEach(item => sold[item.sku] = (sold[item.sku] || 0) + item.bq);
      const remaining = {}; Object.keys(sold).forEach(key => remaining[key] = sold[key] - (returned[key] || 0));
      items.forEach(item => { const ratio = item.u ? item.u.r : 1; item.max = Math.max(0, Math.min(item.q, r2(remaining[item.sku] / ratio))); remaining[item.sku] -= item.max * ratio; });
      const factor = +bill.discount > 0 && +bill.subtotal > 0 ? (+bill.subtotal - +bill.discount) / +bill.subtotal : 1;
      const due = +bill.total - +bill.paid;
      let balance = 0;
      if (bill.party_id) { const result = await POSApi.from("v_balances").select("balance").eq("party_id", bill.party_id).maybeSingle(); if (result.error) return toast(result.error.message); balance = result.data ? +result.data.balance : 0; }
      $("#dr").innerHTML = `<h2>คืนสินค้า ${esc(bill.doc_no)}</h2><div class="m sm">คืนที่ราคาตามบิล${factor < 1 ? " (ลดตามสัดส่วนส่วนลดของบิล)" : ""}</div>
        <table class="lt">${items.map((item, index) => `<tr><td>${esc(item.s.name)} <small>${esc(item.s.v)}</small><br><small class="m">ขาย ${nf(item.q)} ${esc(item.un)} · คืนได้ ${nf(item.max)}</small></td><td><input data-k="${index}" value="0" inputmode="decimal" ${item.max <= 0 ? "disabled" : ""} aria-label="จำนวนที่คืน"></td></tr>`).join("")}</table>
        <div class="row"><button id="rt-all" type="button" ${items.some(item => item.max > 0) ? "" : "disabled"}>คืนทั้งหมดที่คืนได้</button></div>
        ${items.some(item => item.max > 0) ? "" : '<p class="low">ใบขายนี้คืนครบแล้ว ไม่มีรายการที่คืนได้</p>'}
        <div class="kv"><b>มูลค่าที่คืน (รวมภาษี)</b><b id="rt-t">0.00</b></div><label>วิธีคืนเงิน</label><select id="rt-m"><option value="CASH">เงินสด</option><option value="TRANSFER">โอน</option></select>
        <label>คืนเงินให้ลูกค้า (บาท) — ส่วนที่เหลือหักจากหนี้ค้าง${bill.party_id ? ` (ค้างอยู่ ${fmt(balance)})` : ""}</label><input id="rt-r" type="number" min="0" step="any" inputmode="decimal"><div class="kv"><span>หักจากหนี้ค้าง</span><span id="rt-d">0.00</span></div>
        <div class="row"><button class="pri" id="rt-ok" disabled>บันทึกคืนสินค้า</button><button id="rt-cx">ปิด</button></div>`;
      $("#dr").classList.add("on"); $("#rt-cx").onclick = () => $("#dr").classList.remove("on");
      let total = 0, autoRefund = true; returnClientId = null;
      const field = index => $(`#dr input[data-k="${index}"]`);   // the value MUST be quoted: [data-k=0] is an invalid selector and throws
      const quantity = index => { const input = field(index); return input ? Math.min(items[index].max, Math.max(0, Number(input.value) || 0)) : 0; };
      const calculate = () => {
        returnClientId = null; total = r2(items.reduce((sum, item, index) => sum + quantity(index) * item.p * factor, 0) * (1 + getVAT()));
        $("#rt-t").textContent = fmt(total);
        if (autoRefund) $("#rt-r").value = total > 0 ? r2(total - (bill.party_id && due > 0 ? Math.min(total, due, balance) : 0)) : "";
        const refund = Math.min(total, Math.max(0, Number($("#rt-r").value) || 0)); $("#rt-d").textContent = fmt(total - refund); $("#rt-ok").disabled = total <= 0;
      };
      $("#dr").querySelectorAll("input[data-k]").forEach(input => {
        input.oninput = calculate;
        input.onblur = () => { const index = Number(input.dataset.k), q = Number(input.value) || 0; if (q > items[index].max) { input.value = items[index].max; toast(`คืนได้สูงสุด ${nf(items[index].max)} ${items[index].un}`); calculate(); } };
      });
      $("#rt-all").onclick = () => { items.forEach((item, index) => { const input = field(index); if (input && item.max > 0) input.value = item.max; }); autoRefund = true; calculate(); };
      $("#rt-r").oninput = () => { autoRefund = false; calculate(); };
      $("#rt-ok").onclick = async () => {
        const button = $("#rt-ok"); if (button.disabled) return; button.disabled = true;
        try {
          const refund = Math.min(total, Math.max(0, Number($("#rt-r").value) || 0)); returnClientId = returnClientId || uid();
          const lines = items.map((item, index) => ({ item, qty: quantity(index) })).filter(entry => entry.qty > 0).map(entry => ({ sku_id: entry.item.sku, unit_id: entry.item.uid, qty: entry.qty, price: r2(entry.item.p * factor) }));
          if (!lines.length) { button.disabled = false; return toast("ระบุจำนวนที่จะคืนอย่างน้อย 1 รายการ"); }
          if (total - refund > .005 && !bill.party_id) { button.disabled = false; return toast("บิลนี้ไม่มีลูกค้า ต้องคืนเงินเต็มจำนวน (หักหนี้ค้างไม่ได้)"); }
          const { data, error } = await POSApi.rpc("post_doc", { p_client_id: returnClientId, p_type: "RETURN", p_party: bill.party_id, p_pay_method: $("#rt-m").value, p_paid: refund >= total - .005 ? null : refund, p_ref_doc: bill.id, p_lines: lines });
          if (error) { button.disabled = false; return toast(error.message); }
          $("#dr").classList.remove("on"); toast(`บันทึกคืนสินค้า ${data.doc_no} ยอด ${fmt(data.total)} บาท`); await loadApp(); await load();
        } catch (error) { button.disabled = false; toast("คืนสินค้าไม่สำเร็จ: " + (error.message || error)); }
      };
    }
    return Object.freeze({ init, load, open });
  }
  global.POSBillsFeature = Object.freeze({ create });
})(window);
