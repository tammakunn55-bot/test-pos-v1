/* Product data-audit panel: the "ตรวจสอบข้อมูล" button and the #auditp results box (UI wiring only).
   The analysis itself is pure logic in product-audit.js; this file renders it and runs the fixes through
   the helpers app.js passes in. app.js owns the mutable catalogue (it is reassigned on every load), so it is
   read through getState() at call time and never captured. */
(function (root) {
  "use strict";
  function create({ $, POSApi, toast, esc, nf, load, edit, pApply, csvCell, downloadCsv, dstr, exportProductsCsv, getState }) {
    let fillMarkupPct = 30;
    function auditTags(s) {
      if (!String($("#pim").value).startsWith("audit:") || !s.audit) return "";
      return s.audit.map(t => ` <span class="tag ${POSProductAudit.TYPES[t].level === "info" ? "" : "low"}">${esc(POSProductAudit.TYPES[t].label)}</span>`).join("");
    }
    function auditUi() {
      const { AUDIT } = getState();
      if (!AUDIT) return;
      const btn = $("#paudit"), sel = $("#pim"), cur = sel.value;
      btn.textContent = AUDIT.flagged ? `ตรวจสอบข้อมูล (${nf(AUDIT.flagged)})` : "ตรวจสอบข้อมูล ✓";
      btn.className = AUDIT.errors ? "bad" : "";
      const old = sel.querySelector("#pim-audit"); if (old) old.remove();
      const og = document.createElement("optgroup"); og.id = "pim-audit"; og.label = "ตรวจสอบข้อมูล";
      const opts = [["audit:fix", `ทุกรายการที่ควรแก้ (${nf(AUDIT.flagged)})`]]
        .concat(POSProductAudit.ORDER.filter(t => AUDIT.counts[t]).map(t => [`audit:${t}`, `${POSProductAudit.TYPES[t].label} (${nf(AUDIT.counts[t])})`]));
      og.innerHTML = opts.map(([v, l]) => `<option value="${v}">${esc(l)}</option>`).join("");
      sel.appendChild(og);
      sel.value = [...sel.options].some(o => o.value === cur) ? cur : "";
      if ($("#auditp").style.display !== "none") auditPanel();
    }
    function auditPanel() {
      const { canEdit } = getState();
      const box = $("#auditp"), T = POSProductAudit.TYPES, A = getState().AUDIT, lvl = { error: "ต้องแก้", warn: "ควรตรวจ", info: "ข้อมูลเสริม" };
      const rows = POSProductAudit.ORDER.filter(t => A.counts[t]).map(t => {
        const extra = t === "NAME_SPACE" ? `<button data-act="fixspace" ${canEdit ? "" : "disabled"}>แก้อัตโนมัติ</button>`
          : t === "NO_COST" || t === "NO_PRICE" ? `<button data-act="fill" ${canEdit ? "" : "disabled"}>เติมทุน/ราคาอัตโนมัติ</button>`
          : t === "NAME_HAS_VARIANT" ? `<button data-act="regroup" ${canEdit ? "" : "disabled"}>จัดกลุ่มตามชื่อ</button>` : "";
        return `<div style="padding:8px 0;border-top:1px solid var(--line)"><div class="row" style="align-items:center;gap:8px"><span class="tag ${T[t].level === "info" ? "" : "low"}">${lvl[T[t].level]}</span><b style="flex:1">${esc(T[t].label)} · ${nf(A.counts[t])}</b><button data-act="view" data-t="${t}">ดูรายการ</button>${extra}</div><div class="m sm">${esc(T[t].hint)}</div></div>`;
      }).join("");
      box.innerHTML = `<h2>ตรวจสอบข้อมูลสินค้า</h2>
  <p class="m sm">ตรวจ ${nf(A.total)} รายการ · ควรแก้ ${nf(A.flagged)} รายการ (จุดที่ต้องแก้ ${nf(A.errors)}) · กด "ดูรายการ" แล้วแตะแถวสินค้าเพื่อแก้ไข ตรวจใหม่อัตโนมัติหลังบันทึก</p>
  ${rows || '<p class="m">ไม่พบปัญหาในข้อมูลสินค้า ✓</p>'}
  <div class="row" style="margin-top:10px"><button class="pri" data-act="viewfix" ${A.flagged ? "" : "disabled"}>ดูทุกรายการที่ควรแก้</button><button class="pri" data-act="health">ตรวจสุขภาพและแก้ไขอัตโนมัติ</button><button data-act="regroup" ${canEdit ? "" : "disabled"}>จัดกลุ่มตามชื่อ</button><button data-act="dbcheck">ตรวจฐานข้อมูลจริง</button><button data-act="ledger">ตรวจสต็อกเทียบบัญชีเคลื่อนไหว</button><button data-act="recode" ${canEdit ? "" : "disabled"}>จัดรหัสสินค้าใหม่</button><button data-act="csv">ส่งออกรายงานปัญหา CSV</button><button data-act="close">ปิด</button></div>
  <div id="audit-out" style="margin-top:8px"></div>`;
    }
    function auditView(type) {
      $("#pim").value = type; if ($("#pim").value !== type) return toast("ไม่พบรายการในหมวดนี้");
      $("#auditp").style.display = "none"; pApply(); $("#vp").scrollIntoView({ behavior: "smooth", block: "start" });
      toast("แตะแถวสินค้าเพื่อแก้ไข");
    }
    function healthPanel() {
      const out = $("#audit-out"), C = getState().AUDIT.counts, T = POSProductAudit.TYPES;
      const step = (n, title, count, desc, act, btn) => `<div class="card" style="padding:10px;margin:8px 0"><div class="row" style="justify-content:space-between;gap:8px;align-items:center"><div><b>${n}. ${title}</b> ${count ? `<span class="tag">${nf(count)} รายการ</span>` : '<span class="ok">✓ ปกติ</span>'}<div class="m sm">${desc}</div></div><button data-act="${act}" ${getState().canEdit ? "" : "disabled"}>${btn}</button></div></div>`;
      const manual = ["NEG_STOCK", "DUP_BARCODE", "LOSS_PRICE", "BAD_BARCODE", "DUP_NAME", "NO_UNIT", "NO_NAME"].filter(t => C[t])
        .map(t => `<button data-act="view" data-t="${t}">${esc(T[t].label)} (${nf(C[t])})</button>`).join(" ");
      out.innerHTML = `<div class="card" style="padding:10px;margin-top:10px">
    <h3>ตรวจสุขภาพข้อมูลสินค้า</h3>
    <p class="m sm">ทำตามลำดับ 1 → 4 ทุกขั้นมีตัวอย่างให้ตรวจก่อนบันทึก และดาวน์โหลด CSV สำรองก่อนเปลี่ยนข้อมูล ขั้นที่ 4 ควรทำเป็นขั้นสุดท้ายเพราะเปลี่ยนรหัสสินค้า</p>
    ${step(1, "ล้างช่องว่าง/อักขระซ่อนในชื่อ", C.NAME_SPACE, "ตัดช่องว่างซ้อน/หน้า-หลัง และอักขระมองไม่เห็น", "fixspace", "แก้อัตโนมัติ")}
    ${step(2, "จัดกลุ่มตามชื่อ", C.NAME_HAS_VARIANT, "ชื่อกลุ่มไม่มีขนาด/ยี่ห้อต่อท้าย สินค้าชื่อเดียวกันรวมเป็นกลุ่มเดียว", "regroup", "จัดกลุ่มตามชื่อ")}
    ${step(3, "เติมต้นทุน/ราคาขายที่เป็น 0", (C.NO_COST || 0) + (C.NO_PRICE || 0), "ไม่มีทุน → ทุน = 80% ของราคาขาย · ไม่มีราคาขาย → บวกกำไรจากทุนตามเปอร์เซ็นต์ที่กำหนด (ไม่ทับราคาที่มีอยู่แล้ว)", "fill", "เติมทุน/ราคา")}
    ${step(4, "เรียงตามตัวอักษรแล้วรันรหัสใหม่", 0, "เรียงกลุ่ม ก–ฮ / A–Z รหัสกลุ่ม G0001… และรหัสสินค้า = รหัสกลุ่ม + ลำดับขนาด (เล็กไปใหญ่)", "alpha", "เรียงและรันรหัส")}
    ${manual ? `<p class="m sm">ต้องตรวจเอง (ระบบไม่เดาให้ เพราะแก้ผิดกระทบเงิน/สต็อก): ${manual}</p>` : ""}
    <div class="row" style="margin-top:8px"><button data-act="dbcheck">ตรวจฐานข้อมูลจริง (สต็อกเทียบประวัติ)</button></div>
  </div>`;
    }
    const money = v => Number(v || 0).toLocaleString("th-TH", { maximumFractionDigits: 2 });
    function fillPanel() {
      const out = $("#audit-out"), round = !!($("#fill-round") && $("#fill-round").checked);
      const plan = POSProductHealth.planFill(getState().S, { roundPrice: round, markupPct: fillMarkupPct }), st = plan.stats;
      window.POSFillPlan = plan;
      const rows = plan.items.slice(0, 40).map(i => `<tr><td>${esc(i.code)}</td><td>${esc(i.name)} ${esc(i.variant)}</td><td class="r">${i.cost != null ? `${money(i.oldCost)} → <b>${money(i.cost)}</b>` : "—"}</td><td class="m">${i.units.map(u => `${esc(u.name)}: ${money(u.oldPrice)} → <b>${money(u.price)}</b>`).join("<br>") || "—"}</td></tr>`).join("");
      out.innerHTML = `<div class="card" style="padding:10px;margin-top:10px">
    <h3>เติมต้นทุน/ราคาขายที่เป็น 0</h3>
    <p class="m sm">ไม่มีต้นทุน → ต้นทุน = 80% ของราคาขาย (ต่อหน่วยฐาน) · ไม่มีราคาขาย → ต้นทุน × ขนาดหน่วย × (1 + % กำไร) ระบบเติมเฉพาะช่องราคาที่เป็น 0 ไม่ทับราคาที่มีอยู่แล้ว ต้นทุนที่เติมเป็นค่าประมาณ ควรตรวจสอบก่อนยืนยัน</p>
    <div class="row" style="align-items:end;gap:10px"><label class="m sm" style="flex:1">กำไรเพิ่มจากราคาทุน (%)<input id="fill-markup" type="number" min="0" max="500" step="0.5" value="${fillMarkupPct}" style="width:100%"></label><label class="m sm" style="flex:1"><input type="checkbox" id="fill-round" ${round ? "checked" : ""}> ปัดราคาขายเป็นบาทเต็ม</label></div>
    ${plan.items.length ? `<p><b>เติมทุน ${nf(st.cost)} รายการ · เติมราคา ${nf(st.price)} หน่วย</b> (${nf(st.skus)} สินค้า)</p>
    <div style="overflow:auto;max-height:280px"><table class="lt"><thead><tr><th>รหัส</th><th>สินค้า</th><th>ต้นทุน</th><th>ราคาขาย</th></tr></thead><tbody>${rows}</tbody></table></div>${plan.items.length > 40 ? `<p class="m sm">แสดง 40 จาก ${nf(plan.items.length)} รายการ</p>` : ""}` : '<p class="m">ไม่มีรายการที่เติมอัตโนมัติได้ ✓</p>'}
    ${plan.skipped.length ? `<p class="low sm"><b>ต้องกรอกเอง ${nf(plan.skipped.length)} รายการ (ข้อมูลไม่พอให้คำนวณ):</b><br>${plan.skipped.slice(0, 15).map(x => `${esc(x.code)} ${esc(x.name)} ${esc(x.variant || "")} — ${esc(x.reason)}`).join("<br>")}</p>` : ""}
    <button class="bad" id="fill-apply" ${getState().canEdit && plan.items.length ? "" : "disabled"}>ยืนยันเติมทุน/ราคา ${nf(st.skus)} สินค้า</button>
  </div>`;
      $("#fill-round").onchange = fillPanel;
      $("#fill-markup").onchange = () => {
        const value = Number($("#fill-markup").value);
        if (!Number.isFinite(value) || value < 0 || value > 500) { toast("เปอร์เซ็นต์กำไรต้องอยู่ระหว่าง 0 ถึง 500"); $("#fill-markup").value = fillMarkupPct; return; }
        fillMarkupPct = value; fillPanel();
      };
      $("#fill-apply")?.addEventListener("click", applyFill);
    }
    async function applyFill() {
      const plan = window.POSFillPlan; if (!plan || !getState().canEdit || !plan.items.length) return toast("ไม่มีสิทธิ์หรือไม่มีแผน");
      if (!confirm(`เติมต้นทุน ${nf(plan.stats.cost)} รายการ และราคาขาย ${nf(plan.stats.price)} หน่วย?\nระบบเติมเฉพาะช่องที่ยังเป็น 0 และดาวน์โหลด CSV สำรองก่อน`)) return;
      const b = $("#fill-apply"); if (b) b.disabled = true;
      exportProductsCsv("products_backup_before_fill_"); await new Promise(r => setTimeout(r, 800));
      const total = { cost_filled: 0, prices_filled: 0 }; let failed = "";
      for (let i = 0; i < plan.items.length; i += 300) {
        toast(`กำลังเติม ${nf(Math.min(i + 300, plan.items.length))}/${nf(plan.items.length)}`);
        const { data, error } = await POSApi.rpc("fill_missing_cost_price", { p_plan: plan.items.slice(i, i + 300).map(x => ({ sku: x.id, cost: x.cost, units: x.units.map(u => ({ id: u.id, price: u.price })) })) });
        if (error) { failed = error.message; break; }
        total.cost_filled += Number(data.cost_filled || 0); total.prices_filled += Number(data.prices_filled || 0);
      }
      window.POSFillPlan = null; await load(); fillPanel();
      toast(failed ? "เติมไม่สำเร็จ (ต้องรัน db/migrations/health-fix-recode-1.2.2.sql): " + failed : `เติมต้นทุน ${nf(total.cost_filled)} · ราคา ${nf(total.prices_filled)} หน่วย`);
    }
    function alphaPanel() {
      const out = $("#audit-out"), plan = POSProductHealth.alphaPlan([...getState().G.values()], getState().S);
      window.POSAlphaPlan = plan;
      const rows = plan.rows.slice(0, 40).map(r => `<tr><td><b>${esc(r.name)}</b></td><td>${esc(r.oldCode)} → <b>${esc(r.newCode)}</b></td><td class="r">${nf(r.count)}</td><td>${r.count ? `${esc(r.newCode)}01${r.count > 1 ? "–" + String(r.count).padStart(2, "0") : ""}` : "—"}</td></tr>`).join("");
      out.innerHTML = `<div class="card" style="padding:10px;margin-top:10px">
    <h3>เรียงตามตัวอักษรแล้วรันรหัสใหม่</h3>
    <p class="m sm">เรียงกลุ่มสินค้า ก–ฮ / A–Z (เลขในชื่อเรียงตามค่า) แล้วให้รหัสกลุ่ม G0001, G0002… รหัสสินค้าในกลุ่ม = รหัสกลุ่ม + ลำดับ 2 หลักเรียงขนาดเล็กไปใหญ่ UUID, บาร์โค้ด, สต็อก, บิล และรูปสินค้าไม่เปลี่ยน แต่ป้ายราคาหรือเอกสารที่พิมพ์ด้วยรหัสเดิมต้องพิมพ์ใหม่</p>
    <p><b>${nf(plan.rows.length)} กลุ่ม</b> · รหัสกลุ่มที่เปลี่ยน ${nf(plan.changed)}</p>
    <div style="overflow:auto;max-height:280px"><table class="lt"><thead><tr><th>ชื่อกลุ่ม</th><th>รหัสกลุ่ม</th><th>ขนาด</th><th>รหัสสินค้า</th></tr></thead><tbody>${rows}</tbody></table></div>
    ${plan.rows.length > 40 ? `<p class="m sm">แสดง 40 จาก ${nf(plan.rows.length)} กลุ่ม</p>` : ""}
    <button class="bad" id="alpha-apply" ${getState().canEdit && plan.rows.length ? "" : "disabled"}>ยืนยันเรียงและรันรหัสใหม่ ${nf(plan.rows.length)} กลุ่ม</button>
  </div>`;
      $("#alpha-apply")?.addEventListener("click", applyAlpha);
    }
    async function applyAlpha() {
      const plan = window.POSAlphaPlan; if (!plan || !getState().canEdit || !plan.order.length) return toast("ไม่มีสิทธิ์หรือไม่มีแผน");
      if (!confirm(`เรียงกลุ่มตามตัวอักษรและสร้างรหัสใหม่ ${nf(plan.order.length)} กลุ่ม?\nรหัสสินค้าเดิมจะเปลี่ยนทั้งหมด (ป้ายราคาที่พิมพ์ไว้ต้องพิมพ์ใหม่)\nบิล สต็อก บาร์โค้ด และรูปไม่เปลี่ยน ระบบดาวน์โหลด CSV สำรองก่อน`)) return;
      if (!confirm("ยืนยันอีกครั้ง: ต้องการเปลี่ยนรหัสสินค้าทั้งหมดจริงหรือไม่?")) return;
      const b = $("#alpha-apply"); if (b) b.disabled = true;
      exportProductsCsv("products_backup_before_alpha_recode_"); await new Promise(r => setTimeout(r, 800));
      try {
        const { data, error } = await POSApi.rpc("recode_alphabetical", { p_order: plan.order, p_confirm: "ยืนยันเรียงตามตัวอักษรและสร้างรหัสใหม่" });
        if (error) throw error;
        toast(`รันรหัสใหม่แล้ว ${nf(data.groups)} กลุ่ม · ${nf(data.skus)} สินค้า`);
        window.POSAlphaPlan = null; await load(); alphaPanel();
      } catch (e) { toast("รันรหัสไม่สำเร็จ (ต้องรัน db/migrations/health-fix-recode-1.2.2.sql): " + (e.message || e)); if (b) b.disabled = false; }
    }
    function regroupPanel() {
      const out = $("#audit-out"), plan = POSProductRegroup.plan(getState().S, getState().G), st = plan.stats;
      window.POSRegroupPlan = plan;
      const rows = plan.items.slice(0, 40).map(i => `<tr><td><b>${esc(i.name)}</b>${i.rename ? ' <span class="tag">เปลี่ยนชื่อ</span>' : ""}</td><td class="r">${nf(i.count)}</td><td class="m">${i.sample.map(esc).join("<br>")}</td></tr>`).join("");
      out.innerHTML = `<div class="card" style="padding:10px;margin-top:10px">
    <h3>จัดกลุ่มสินค้าตามชื่อ</h3>
    <p class="m sm">ชื่อกลุ่มใช้ชื่อสินค้าที่ตัดขนาด/ยี่ห้อ (ตามช่องขนาด) ออกจากท้ายชื่อ เช่น "ท่อ PVC 4 หุน" ช่องขนาด "4 หุน" → กลุ่ม "ท่อ PVC" ขนาด 4 หุน สินค้าที่ได้ชื่อกลุ่มเดียวกันจะรวมเป็นกลุ่มเดียว รหัสของสินค้าที่ย้ายจะต่อท้ายรหัสกลุ่มใหม่ (เรียงตามขนาดได้ด้วย "จัดรหัสสินค้าใหม่") บิล สต็อก และบาร์โค้ดไม่เปลี่ยน</p>
    ${plan.items.length ? `<p><b>รวม/เปลี่ยนชื่อ ${nf(st.items)} กลุ่ม</b> · ย้ายสินค้า ${nf(st.moved)} รายการ · เปลี่ยนชื่อกลุ่ม ${nf(st.renamed)} · ลบกลุ่มว่าง ${nf(st.groupsRemoved)}</p>
    <div style="overflow:auto;max-height:280px"><table class="lt"><thead><tr><th>ชื่อกลุ่มใหม่</th><th>จำนวนขนาด</th><th>ชื่อเดิม | ขนาด</th></tr></thead><tbody>${rows}</tbody></table></div>
    ${plan.items.length > 40 ? `<p class="m sm">แสดง 40 จาก ${nf(plan.items.length)} กลุ่ม</p>` : ""}` : '<p class="m">ไม่มีกลุ่มที่ต้องจัดใหม่ ✓</p>'}
    ${st.conflicts ? `<p class="low sm"><b>ข้าม ${nf(st.conflicts)} กลุ่มที่ต้องตรวจเอง:</b><br>${plan.conflicts.slice(0, 15).map(c => `${esc(c.name)} — ${esc(c.reason)}`).join("<br>")}</p>` : ""}
    <button class="bad" id="regroup-apply" ${getState().canEdit && plan.items.length ? "" : "disabled"}>ยืนยันจัดกลุ่ม ${nf(st.items)} รายการ</button>
  </div>`;
      $("#regroup-apply")?.addEventListener("click", applyRegroup);
    }
    async function applyRegroup() {
      const plan = window.POSRegroupPlan; if (!plan || !getState().canEdit || !plan.items.length) return toast("ไม่มีสิทธิ์หรือไม่มีแผนจัดกลุ่ม");
      if (!confirm(`จัดกลุ่มสินค้า ${nf(plan.stats.items)} กลุ่ม?\nย้ายสินค้า ${nf(plan.stats.moved)} รายการ เปลี่ยนชื่อกลุ่ม ${nf(plan.stats.renamed)} และลบกลุ่มว่าง ${nf(plan.stats.groupsRemoved)}\n\nระบบจะดาวน์โหลด CSV สำรองสินค้าก่อน บิล สต็อก และบาร์โค้ดไม่เปลี่ยน แต่รหัสของสินค้าที่ย้ายจะเปลี่ยนเป็นรหัสกลุ่มใหม่`)) return;
      const b = $("#regroup-apply"); if (b) b.disabled = true;
      exportProductsCsv("products_backup_before_regroup_");
      await new Promise(r => setTimeout(r, 800));
      const total = { items: 0, moved: 0, renamed: 0, groups_removed: 0 }; let failed = "";
      for (let i = 0; i < plan.items.length; i += 100) {
        toast(`กำลังจัดกลุ่ม ${nf(Math.min(i + 100, plan.items.length))}/${nf(plan.items.length)}`);
        const { data, error } = await POSApi.rpc("regroup_skus", { p_plan: plan.items.slice(i, i + 100).map(x => ({ target: x.target, name: x.name, ids: x.ids })) });
        if (error) { failed = error.message; break; }
        Object.keys(total).forEach(k => { total[k] += Number(data[k] || 0); });
      }
      window.POSRegroupPlan = null; await load(); regroupPanel();
      if (failed) toast("จัดกลุ่มไม่สำเร็จ (ต้องรัน db/migrations/regroup-by-name-1.2.1.sql): " + failed);
      else toast(`จัดกลุ่มแล้ว ${nf(total.items)} กลุ่ม · ย้าย ${nf(total.moved)} รายการ · ลบกลุ่มว่าง ${nf(total.groups_removed)}`);
    }
    function recodePanel() {
      const out = $("#audit-out");
      out.innerHTML = `<div class="card" style="padding:10px;margin-top:10px">
    <h3>จัดรหัสสินค้าใหม่</h3>
    <p class="m sm">ระบบจะเรียงตามชื่อสินค้า ก–ฮ และเรียงขนาดในกลุ่มจากเล็กไปใหญ่ (1/2 → 3/4 → 1 → 1-1/4, 4 หุน = 1/2 นิ้ว) แล้วแสดงตัวอย่าง 30 รายการให้ตรวจสอบ รหัสภายใน (UUID), บาร์โค้ด, สต็อก และประวัติเอกสารจะไม่เปลี่ยน</p>
    <div class="row"><select id="recode-mode" aria-label="รูปแบบรหัสใหม่">
      <option value="GLOBAL">เลขลำดับรวมทั้งร้าน — P000001</option>
      <option value="GROUP">แยกตามกลุ่ม เรียงตามขนาด — G000101, G000102 (รหัสกลุ่ม + ลำดับ 2 หลัก)</option>
      <option value="CATEGORY">แยกตามหมวดหมู่ — PVC-0001</option>
    </select><button class="pri" id="recode-preview">แสดงตัวอย่าง</button></div>
    <div id="recode-result" class="sm" style="margin-top:8px"></div>
  </div>`;
      $("#recode-preview").onclick = previewRecode;
    }
    async function previewRecode() {
      const out = $("#recode-result"), mode = $("#recode-mode").value, btn = $("#recode-preview");
      btn.disabled = true; out.textContent = "กำลังสร้างตัวอย่าง...";
      try {
        const { data, error } = await POSApi.rpc("preview_sku_recode", { p_mode: mode });
        if (error) throw error;
        const samples = Array.isArray(data?.samples) ? data.samples : [];
        window.POSRecodePreview = { mode, total: Number(data?.total || 0), samples };
        out.innerHTML = `<p><b>พบ ${nf(data.total)} รายการ</b> · ตัวอย่าง ${nf(samples.length)} รายการ</p>
      <div style="overflow:auto;max-height:260px"><table class="lt"><thead><tr><th>ชื่อสินค้า</th><th>รหัสเดิม</th><th>รหัสใหม่</th></tr></thead><tbody>${samples.map(x => `<tr><td>${esc(x.name)} ${esc(x.variant || "")}</td><td>${esc(x.old_code || "—")}</td><td><b>${esc(x.new_code)}</b></td></tr>`).join("")}</tbody></table></div>
      <p class="m sm">ตัวอย่างนี้ยังไม่เปลี่ยนข้อมูลจริง ${data.total > samples.length ? `แสดงเพียง 30 จาก ${nf(data.total)} รายการ` : ""}</p>
      <button class="bad" id="recode-apply" ${getState().canEdit && data.total ? "" : "disabled"}>ยืนยันใช้รหัสใหม่นี้กับ ${nf(data.total)} รายการ</button>`;
        $("#recode-apply")?.addEventListener("click", applyRecode);
      } catch (e) { out.textContent = "สร้างตัวอย่างไม่ได้: " + (e.message || e); }
      finally { btn.disabled = false; }
    }
    async function applyRecode() {
      const preview = window.POSRecodePreview;
      if (!preview || !getState().canEdit) return toast("ไม่มีสิทธิ์หรือไม่มีตัวอย่างรหัส");
      if (!confirm(`ยืนยันสร้างรหัสสินค้าใหม่ ${nf(preview.total)} รายการ?\n\nระบบจะเปลี่ยนเฉพาะรหัสที่แสดงในตารางสินค้า ไม่เปลี่ยน UUID, บาร์โค้ด, ยอดสต็อก, บิลเก่า, ใบรับสินค้า หรือประวัติการเคลื่อนไหว\n\nควรส่งออก CSV สำรองก่อนดำเนินการ`)) return;
      if (!confirm("ยืนยันอีกครั้ง: ต้องการบันทึกรหัสสินค้าใหม่จริงหรือไม่?")) return;
      const b = $("#recode-apply"); if (b) b.disabled = true;
      try {
        const { data, error } = await POSApi.rpc("recode_skus", { p_mode: preview.mode, p_confirm: "ยืนยันสร้างรหัสสินค้าใหม่" });
        if (error) throw error;
        toast(`สร้างรหัสใหม่สำเร็จ ${nf(data?.updated || 0)} รายการ`);
        window.POSRecodePreview = null; await load(); recodePanel();
      } catch (e) { toast("สร้างรหัสใหม่ไม่สำเร็จ: " + (e.message || e)); if (b) b.disabled = false; }
    }
    async function auditLedger() {
      const out = $("#audit-out"); out.textContent = "กำลังตรวจ...";
      const { data, error } = await POSApi.from("stock_check").select("id,code,stock,ledger").limit(200);
      if (error) { out.textContent = "ตรวจไม่ได้: " + error.message; return; }
      if (!data.length) { out.innerHTML = '<span class="m">สต็อกตรงกับบัญชีเคลื่อนไหวทุกรายการ ✓</span>'; return; }
      const by = new Map(getState().S.map(x => [x.id, x]));
      out.innerHTML = `<p class="m sm">พบ ${nf(data.length)}${data.length === 200 ? "+" : ""} รายการที่สต็อกไม่ตรงกับบัญชีเคลื่อนไหว แตะแถวเพื่อเปิดหน้าแก้ไข แล้วใช้ "ปรับสต็อก"</p>` +
        data.map(r => `<div class="row" data-edit="${r.id}" style="gap:10px;padding:6px 0;border-top:1px solid var(--line);cursor:pointer"><span>${esc(r.code)}</span><span style="flex:1">${esc((by.get(r.id) || {}).name || "")}</span><span>สต็อก ${nf(r.stock)} / บัญชี ${nf(r.ledger)}</span></div>`).join("");
    }
    async function auditFixSpaces() {
      if (!getState().canEdit) return toast("ไม่มีสิทธิ์แก้ไข");
      const fx = POSProductAudit.spaceFixes(getState().S), total = fx.groups.length + fx.variants.length;
      if (!total) return toast("ไม่พบช่องว่างที่ต้องแก้");
      if (!confirm(`แก้ช่องว่างเกิน/อักขระซ่อนอัตโนมัติ\n• ชื่อกลุ่ม ${nf(fx.groups.length)} กลุ่ม\n• ยี่ห้อ/สี/ขนาด ${nf(fx.variants.length)} รายการ\nแก้เฉพาะช่องว่าง ตัวอักษรอื่นไม่เปลี่ยน ดำเนินการต่อหรือไม่?`)) return;
      const jobs = [...fx.groups.map(g => () => POSApi.from("products").update({ name: g.name }).eq("id", g.id)),
        ...fx.variants.map(v => () => POSApi.from("skus").update({ variant: v.variant }).eq("id", v.id))];
      let done = 0, fail = 0;
      for (let i = 0; i < jobs.length; i += 10) {
        (await Promise.all(jobs.slice(i, i + 10).map(job => job()))).forEach(r => { if (r.error) fail++; else done++; });
      }
      toast(fail ? `แก้แล้ว ${nf(done)} รายการ ไม่สำเร็จ ${nf(fail)}` : `แก้ช่องว่างแล้ว ${nf(done)} รายการ`);
      await load();
    }
    function auditCsv() {
      const T = POSProductAudit.TYPES, lines = [["รหัสสินค้า", "ชื่อสินค้า", "ยี่ห้อ/สี/ขนาด", "บาร์โค้ด", "ต้นทุน", "ราคาขาย", "คงเหลือ", "ปัญหาที่พบ"].join(",")];
      getState().S.filter(x => x.audit && x.audit.length).forEach(x => lines.push([x.code, x.name, x.v, x.bc, x.cost, x.units[0]?.p || 0, x.stock, x.audit.map(t => T[t].label).join(" | ")].map(csvCell).join(",")));
      if (lines.length === 1) return toast("ไม่พบปัญหาให้ส่งออก");
      downloadCsv(`product_audit_${dstr(new Date())}.csv`, lines);
    }

    // Click wiring; call once after the DOM is ready.
    function init() {
      $("#paudit").onclick = () => {
        const box = $("#auditp"); if (!getState().AUDIT) return toast("ยังไม่มีข้อมูลสินค้า");
        if (box.style.display === "none") { auditPanel(); box.style.display = ""; box.scrollIntoView({ behavior: "smooth", block: "nearest" }); } else box.style.display = "none";
      };
      $("#auditp").addEventListener("click", e => {
        const ed = e.target.closest("[data-edit]"); if (ed) { edit(ed.dataset.edit); return; }
        const b = e.target.closest("button[data-act]"); if (!b) return;
        ({ view: () => auditView("audit:" + b.dataset.t), viewfix: () => auditView("audit:fix"), ledger: auditLedger,
          fixspace: auditFixSpaces, regroup: regroupPanel, health: healthPanel, fill: fillPanel, alpha: alphaPanel, csv: auditCsv, close: () => { $("#auditp").style.display = "none"; } })[b.dataset.act]?.();
      });
    }

    return Object.freeze({ init, auditTags, auditUi });
  }
  root.POSProductAuditPanel = Object.freeze({ create });
})(window);
