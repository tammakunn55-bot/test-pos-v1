(function (global) {
  "use strict";
  function create(deps) {
    const { $, POSApi, toast, fmt, nf, esc, r2, uid, getState, getSuppliers, getVAT, load, picker, isUrl, th } = deps;
function LE(p, onchg) {
  const o = {
    rows: [], sum() { return r2(this.rows.reduce((a, r) => a + r.q * r.c, 0)); },
    add(s, u, q, c, plid) {
      u = u || s.units[0]; const L = plid ? null : this.rows.find(r => r.s === s && r.u === u && !r.plid);
      if (L) L.q += q || 1; else this.rows.push({ s, u, q: q || 1, c: c ?? r2(s.cost * u.r), plid }); this.render();
    },
    render() {
      $(`#${p}-tbl`).innerHTML = this.rows.length ? this.rows.map((r, i) => `<tr><td><b>${esc(r.s.name)}</b> <small>${esc(r.s.v)}</small>${r.plid ? ' <span class="tag">PO</span>' : ""}</td>
        <td><select data-a="u" data-i="${i}" ${r.plid ? "disabled" : ""} aria-label="หน่วย">${r.s.units.map((u, j) => `<option value="${j}" ${u === r.u ? "selected" : ""}>${esc(u.n)}</option>`).join("")}</select></td>
        <td><input data-a="q" data-i="${i}" value="${r.q}" inputmode="decimal" aria-label="จำนวน"></td><td><input data-a="c" data-i="${i}" value="${r.c}" inputmode="decimal" aria-label="ต้นทุนต่อหน่วย"></td>
        <td class="r">${fmt(r.q * r.c)}</td><td><button class="x" data-a="d" data-i="${i}" aria-label="ลบ">×</button></td></tr>`).join("") : '<tr><td class="empty">ยังไม่มีรายการ ค้นหาสินค้าด้านบน</td></tr>';
      if (o.picker) o.picker.repaint();   // refresh the "✓ already in this document" badges
      if (onchg) onchg();
    }
  };
  const t = $(`#${p}-tbl`);
  // Product selection is the shared POSProductPicker table (same rules as the product page); this screen only decides what a pick does.
  o.picker = picker.create({
    $, esc, nf, fmt, id: p, mount: `#${p}-pick`, value: "cost", thumb: th ? (s => isUrl(s.img) ? th(s) : '<span class="th ph" aria-hidden="true">📦</span>') : null,
    placeholder: p === "po" ? "ค้นหาสินค้าที่จะสั่ง (ชื่อ รหัส บาร์โค้ด)" : "ค้นหาสินค้าที่รับ (ชื่อ รหัส บาร์โค้ด)",
    getData: () => { const st = getState(); return { skus: st.SK, categories: st.CATS, productCategories: st.PC, barcodes: st.BC }; },
    getAdded: s => o.rows.reduce((n, r) => n + (r.s === s ? r.q : 0), 0),
    onPick: (s, u) => o.add(s, u)
  });
  t.addEventListener("change", e => {
    const r = o.rows[+e.target.dataset.i], a = e.target.dataset.a; if (!r) return;
    if (a === "u") { r.u = r.s.units[+e.target.value]; r.c = r2(r.s.cost * r.u.r); }
    if (a === "q") r.q = Math.max(.01, parseFloat(e.target.value) || 1);
    if (a === "c") r.c = Math.max(0, parseFloat(e.target.value) || 0); o.render();
  });
  t.addEventListener("click", e => { const b = e.target.closest("button[data-a=d]"); if (b) { o.rows.splice(+b.dataset.i, 1); o.render(); } });
  return o;
}
let RV, PO_, POS = [], rvM = "CASH", rvCid = null, poCid = null;
const supOpts = () => '<option value="">เลือกผู้จำหน่าย</option>' + getSuppliers().map(p => `<option value="${p.id}">${esc(p.name)}</option>`).join("");
function rcvInit() {
  if (!RV) {
    RV = LE("rv", rvChk); PO_ = LE("po", poChk);
    $("#rv-sup").onchange = rvPoOpts; $("#rv-po").onchange = rvFromPo; $("#po-sup").onchange = poChk; $("#rv-paid").oninput = rvChk;
    $("#rv-ok").onclick = rvPost; $("#po-ok").onclick = poCreate;
    $("#rv-m").addEventListener("click", e => {
      const b = e.target.closest(".mt"); if (!b) return; rvM = b.dataset.m;
      document.querySelectorAll("#rv-m .mt").forEach(x => x.classList.toggle("on", x === b)); $("#rv-paid").style.display = rvM === "CREDIT" ? "none" : ""; rvChk();
    });
    $("#po-list").addEventListener("click", e => { const b = e.target.closest("button[data-a]"); if (!b) return; const po = POS[+b.dataset.i]; if (b.dataset.a === "rcv") poRecv(po); else poCancel(po); });
    RV.render(); PO_.render();
  } else { RV.picker.refresh(); PO_.picker.refresh(); }   // catalog may have been reloaded since the last visit
  const a = $("#rv-sup").value, b = $("#po-sup").value; $("#rv-sup").innerHTML = $("#po-sup").innerHTML = supOpts(); $("#rv-sup").value = a; $("#po-sup").value = b;
  poLoad();
}
function rvChk() { rvCid = null; $("#rv-tot").textContent = fmt(r2(RV.sum() * (1 + getVAT()))); $("#rv-ok").disabled = !RV.rows.length; }
function poChk() { poCid = null; $("#po-ok").disabled = !PO_.rows.length || !$("#po-sup").value; }
function rvPoOpts() {
  const s = $("#rv-sup").value, cur = $("#rv-po").value;
  $("#rv-po").innerHTML = '<option value="">ไม่อ้างใบสั่งซื้อ</option>' + POS.filter(p => !s || p.supplier_id === s).map(p => `<option value="${p.id}">${esc(p.po_no)} (${p.status === "PARTIAL" ? "รับบางส่วน" : "ค้างรับ"})</option>`).join(""); $("#rv-po").value = cur;
}
function rvFromPo() {
  const po = POS.find(p => p.id === $("#rv-po").value); RV.rows = [];
  if (po) {
    $("#rv-sup").value = po.supplier_id;
    po.po_lines.forEach(l => { const s = getState().S.find(x => x.id === l.sku_id), u = s && s.units.find(x => x.id === l.unit_id), rem = r2(l.qty - l.received_qty); if (s && u && rem > 0) RV.add(s, u, rem, +l.cost, l.id); });
  }
  RV.render();
}
async function poLoad() {
  const { data, error } = await POSApi.from("purchase_orders").select("id,po_no,status,supplier_id,note,created_at,po_lines(id,sku_id,unit_id,qty,cost,received_qty)").in("status", ["OPEN", "PARTIAL"]).order("created_at", { ascending: false });
  if (error) return toast(error.message); POS = data; rvPoOpts();
  $("#po-list").innerHTML = POS.length ? POS.map((p, i) => {
    const sup = (getSuppliers().find(x => x.id === p.supplier_id) || {}).name || "", done = p.po_lines.filter(l => l.received_qty >= l.qty).length;
    return `<li><div><b>${esc(p.po_no)}</b> <span class="tag">${p.status === "PARTIAL" ? "รับบางส่วน" : "ค้างรับ"}</span><br><small class="m">${esc(sup)} · ${p.po_lines.length} รายการ · รับครบ ${done}</small></div>
    <div><button data-a="rcv" data-i="${i}">รับสินค้า</button>${p.status === "OPEN" ? ` <button data-a="cx" data-i="${i}">ยกเลิก</button>` : ""}</div></li>`;
  }).join("") : '<li class="m">ไม่มีใบสั่งซื้อค้างรับ</li>';
}
function poRecv(po) { $("#rv-sup").value = po.supplier_id; rvPoOpts(); $("#rv-po").value = po.id; rvFromPo(); RV.picker.focus(); }
async function poCancel(po) {
  if (!confirm(`ยกเลิกใบสั่งซื้อ ${po.po_no}?`)) return; const { error } = await POSApi.rpc("cancel_po", { p_po: po.id });
  if (error) return toast(error.message); toast("ยกเลิกแล้ว"); poLoad();
}
async function poCreate() {
  const b = $("#po-ok"); b.disabled = true; poCid = poCid || uid();
  const { data, error } = await POSApi.rpc("create_po", { p_client_id: poCid, p_supplier: $("#po-sup").value, p_note: $("#po-note").value.trim() || null,
    p_lines: PO_.rows.map(r => ({ sku_id: r.s.id, unit_id: r.u.id, qty: r.q, cost: r.c })) });
  if (error) { b.disabled = false; return toast(error.message); }
  toast(`สร้างใบสั่งซื้อ ${data.po_no} แล้ว`); PO_.rows = []; $("#po-note").value = ""; PO_.render(); poLoad();
}
async function rvPost() {
  const b = $("#rv-ok"); b.disabled = true; rvCid = rvCid || uid();
  const tot = r2(RV.sum() * (1 + getVAT())), paid = rvM === "CREDIT" ? 0 : ($("#rv-paid").value === "" ? tot : Math.min(tot, parseFloat($("#rv-paid").value) || 0));
  const { data, error } = await POSApi.rpc("post_doc", { p_client_id: rvCid, p_type: "RECEIVE", p_party: $("#rv-sup").value || null, p_pay_method: rvM, p_paid: paid,
    p_po: $("#rv-po").value || null, p_note: $("#rv-note").value.trim() || null,
    p_lines: RV.rows.map(r => ({ sku_id: r.s.id, unit_id: r.u.id, qty: r.q, price: r.c, po_line_id: r.plid || null })) });
  if (error) { b.disabled = false; $("#rv-msg").className = "sm low"; $("#rv-msg").textContent = error.message; return; }
  $("#rv-msg").className = "sm"; $("#rv-msg").textContent = `บันทึกรับสินค้า ${data.doc_no} ยอด ${fmt(data.total)} บาท`;
  RV.rows = []; $("#rv-paid").value = ""; $("#rv-note").value = ""; RV.render(); await load(); poLoad();
}
    return { init: rcvInit, reload: poLoad, isInitialized: () => !!RV };
  }
  global.POSReceivingFeature = Object.freeze({ create });
})(window);
