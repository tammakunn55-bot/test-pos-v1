(function (global) {
  "use strict";
  function create(deps) {
    const { $, POSApi, toast, fmt, esc, r2, uid, load, hasOpenShift, loadShift, receivingInit } = deps;
let finV = "ar", finRows = [], setCid = null;
async function finLoad() {
  document.querySelectorAll("#fin-seg button").forEach(b => b.classList.toggle("on", b.dataset.v === finV));
  const L = $("#fin-list"), bal = finV === "ar" || finV === "ap", kind = (finV === "ar" || finV === "cu") ? "CUSTOMER" : "SUPPLIER";
  $("#fin-add").style.display = bal ? "none" : "";
  $("#fin-inact-lbl").style.display = bal ? "none" : "inline-flex";
  L.innerHTML = '<li class="m">กำลังโหลด...</li>';
  if (bal) {
    const { data, error } = await POSApi.from("v_balances").select("party_id,name,phone,balance,docs,oldest").eq("kind", kind).order("balance", { ascending: false });
    if (error) { L.innerHTML = ""; return toast(error.message); }
    $("#fin-sum").textContent = `${finV === "ar" ? "ลูกหนี้ค้างรับรวม" : "เจ้าหนี้ค้างจ่ายรวม"} ${fmt(data.reduce((a, r) => a + +r.balance, 0))} บาท · ${data.length} ราย`;
    L.innerHTML = data.length ? data.map(r => `<li data-id="${r.party_id}" data-n="${esc(r.name)}"><div><b>${esc(r.name)}</b><br><small class="m">${r.docs} ใบ · ค้างตั้งแต่ ${new Date(r.oldest).toLocaleDateString("th-TH")}</small></div><b>${fmt(r.balance)}</b></li>`).join("") : '<li class="m">ไม่มียอดค้าง</li>';
  } else {
    let q = POSApi.from("parties").select("id,code,kind,name,phone,address,credit_limit,active").eq("kind", kind).order("name");
    if (!$("#fin-inact").checked) q = q.eq("active", true);
    const { data, error } = await q;
    if (error) { L.innerHTML = ""; return toast(error.message); } finRows = data; $("#fin-sum").textContent = `${data.length} ราย`;
    L.innerHTML = data.length ? data.map((r, i) => `<li data-p="${i}" style="cursor:pointer"><div><b>${esc(r.name)}</b> <small class="m">${esc(r.code || "")}</small> ${r.active ? "" : '<span class="tag low">ปิดใช้งาน</span>'}<br><small class="m">${esc(r.phone || "")} ${kind === "CUSTOMER" && +r.credit_limit ? "· วงเงิน " + fmt(r.credit_limit) : ""}</small></div><span class="m">แก้ไข</span></li>`).join("") : '<li class="m">ยังไม่มีรายชื่อ</li>';
  }
}
$("#fin-seg").addEventListener("click", e => { const b = e.target.closest("button[data-v]"); if (b) { finV = b.dataset.v; finLoad(); } });
$("#fin-inact").addEventListener("change", finLoad);
$("#fin-add").onclick = () => partyForm(null);
$("#fin-list").addEventListener("click", e => {
  const li = e.target.closest("li"); if (!li) return;
  if (li.dataset.id) settleDrawer(li.dataset.id, li.dataset.n); else if (li.dataset.p !== undefined) partyForm(finRows[+li.dataset.p]);
});
async function settleDrawer(id, name) {
  const { data, error } = await POSApi.from("v_open_docs").select("id,doc_no,doc_type,due,created_at").eq("party_id", id).order("created_at"); if (error) return toast(error.message);
  if (!data.length) return toast("ไม่มียอดค้าง"); const due = r2(data.reduce((a, r) => a + +r.due, 0)), ar = finV === "ar"; setCid = null;
  $("#dr").innerHTML = `<h2>${esc(name)}</h2><div class="m sm">${ar ? "รับชำระ" : "จ่ายชำระ"} ตัดเอกสารที่เก่าสุดก่อน</div>
  <ul class="bl">${data.map(r => `<li><span>${esc(r.doc_no || "ยอดยกมา")} <small class="m">${new Date(r.created_at).toLocaleDateString("th-TH")}</small></span><b>${fmt(r.due)}</b></li>`).join("")}</ul>
  <div class="kv"><b>ค้างรวม</b><b>${fmt(due)}</b></div><label>จำนวนเงิน${ar ? "ที่รับ" : "ที่จ่าย"}</label><input id="st-a" type="number" step="any" inputmode="decimal" value="${due}">
  <label>วิธีชำระ</label><select id="st-m"><option value="CASH">เงินสด</option><option value="TRANSFER">โอน</option></select><label>หมายเหตุ</label><input id="st-n">
  <div class="row"><button class="pri" id="st-ok">${ar ? "บันทึกรับชำระ" : "บันทึกจ่ายชำระ"}</button><button id="st-cx">ปิด</button></div>`;
  $("#dr").classList.add("on"); $("#st-cx").onclick = () => $("#dr").classList.remove("on");
  $("#st-ok").onclick = async () => {
    const amt = parseFloat($("#st-a").value); if (!(amt > 0)) return toast("กรอกจำนวนเงิน"); setCid = setCid || uid();
    const { data: r, error: e } = await POSApi.rpc("settle_party", { p_batch: setCid, p_party: id, p_amount: amt, p_method: $("#st-m").value, p_note: $("#st-n").value.trim() || null });
    if (e) return toast(e.message); $("#dr").classList.remove("on"); toast(`บันทึกแล้ว คงเหลือ ${fmt(r.remaining || 0)} บาท`); finLoad(); if (hasOpenShift()) loadShift();
  };
}
function partyForm(p) {
  const kind = p ? p.kind : (finV === "cu" ? "CUSTOMER" : "SUPPLIER"), cust = kind === "CUSTOMER";
  $("#dr").innerHTML = `<h2>${p ? "แก้ไข" : "เพิ่ม"}${cust ? "ลูกค้า" : "ผู้จำหน่าย"}</h2>
  <label>รหัส (เว้นว่าง = สร้างอัตโนมัติ)</label><input id="pf-c2" value="${esc(p && p.code)}" placeholder="เช่น ${cust ? "CUS-0001" : "SUP-0001"}">
  <label>ชื่อ *</label><input id="pf-n" value="${esc(p && p.name)}" placeholder="ระบุชื่อ${cust ? "ลูกค้า" : "ผู้จำหน่าย"}">
  <label>โทรศัพท์</label><input id="pf-p" value="${esc(p && p.phone)}">
  <label>ที่อยู่</label><input id="pf-a" value="${esc(p && p.address)}">
  ${cust ? `<label>วงเงินเชื่อ (บาท, 0 = ไม่จำกัด)</label><input id="pf-c" type="number" step="any" value="${p ? p.credit_limit : 0}">` : ""}
  <label style="display:flex;gap:8px;align-items:center"><input type="checkbox" id="pf-x" style="width:auto" ${!p || p.active ? "checked" : ""}> ใช้งาน</label>
  <div class="row"><button class="pri" id="pf-ok">บันทึก</button><button id="pf-cx">ปิด</button></div>`;
  $("#dr").classList.add("on");
  $("#pf-cx").onclick = () => $("#dr").classList.remove("on");
  $("#pf-ok").onclick = async () => {
    const name = $("#pf-n").value.trim();
    if (!name) return toast("กรุณากรอกชื่อ");
    const b = $("#pf-ok"); b.disabled = true; b.textContent = "กำลังบันทึก...";
    try {
      const code = $("#pf-c2").value.trim() || null;
      const phone = $("#pf-p").value.trim() || null;
      const address = $("#pf-a").value.trim() || null;
      const active = $("#pf-x").checked;
      const credit_limit = cust ? Math.max(0, parseFloat($("#pf-c").value) || 0) : 0;

      let { data, error } = await POSApi.rpc("upsert_party", {
        p_id: p ? p.id : null,
        p_kind: kind,
        p_code: code,
        p_name: name,
        p_phone: phone,
        p_address: address,
        p_credit_limit: credit_limit,
        p_active: active
      });

      if (error && /Could not find the function|upsert_party/i.test(error.message)) {
        const row = { code, name, phone, address, active };
        if (cust) row.credit_limit = credit_limit;
        const res = p
          ? await POSApi.from("parties").update(row).eq("id", p.id).select("code").single()
          : await POSApi.from("parties").insert({ ...row, kind }).select("code").single();
        if (res.error) throw res.error;
        data = res.data;
      } else if (error) {
        throw error;
      }

      $("#dr").classList.remove("on");
      toast(`บันทึก${cust ? "ลูกค้า" : "ผู้จำหน่าย"}สำเร็จ${data?.code ? " (" + data.code + ")" : ""}`);
      await load();
      finLoad();
      if (receivingInit) receivingInit();
    } catch (e) {
      toast("บันทึกไม่สำเร็จ: " + (e.message || e));
      b.disabled = false; b.textContent = "บันทึก";
    }
  };
}
    return { load: finLoad, openParty: partyForm };
  }
  global.POSFinanceFeature = Object.freeze({ create });
})(window);
