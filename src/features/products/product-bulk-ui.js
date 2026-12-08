/* Bulk product editing screens: quick-edit grid, set-many, add sub-units, add sizes to a group.
   Planning/validation is in product-bulk.js; this file renders, previews, and writes through the existing
   tables and RPCs (so database permissions and audit rules stay the single authority). */
(function (root) {
  "use strict";
  function create(deps) {
    const { $, POSApi, toast, esc, nf, uid, load, getAll, canEdit, onDone } = deps;
    const B = root.POSProductBulk, A = root.POSProductAudit;
    const MAX_GRID = 300, MAX_BULK = 2000;
    let current = null, busy = false;

    const box = () => $("#bk");
    const say = text => { const el = $("#bk-msg"); if (el) el.textContent = text || ""; };
    const val = id => { const el = $("#" + id); return el ? el.value : ""; };
    const num = id => { const text = String(val(id)).trim(); return text === "" ? NaN : Number(text.replace(/,/g, "")); };

    function show(title, body, footer, handlers) {
      current = handlers || null;
      box().innerHTML = `<div class="bk-h"><h2>${esc(title)}</h2><button type="button" data-bk="close">✕ ปิด</button></div><div class="bk-b">${body}</div><div class="bk-f">${footer}</div>`;
      box().classList.add("on");
    }
    function close() { if (busy) return; box().classList.remove("on"); box().innerHTML = ""; current = null; }
    async function pool(items, worker, size, progress) {
      const results = new Array(items.length); let next = 0, done = 0;
      const run = async () => {
        for (;;) {
          const i = next++; if (i >= items.length) return;
          try { results[i] = await worker(items[i], i); } catch (error) { results[i] = [error.message || String(error)]; }
          done += 1; if (progress) progress(done, items.length);
        }
      };
      await Promise.all(Array.from({ length: Math.min(size, items.length) }, run));
      return results;
    }
    const chunk = (list, size) => { const out = []; for (let i = 0; i < list.length; i += size) out.push(list.slice(i, i + size)); return out; };
    const errList = result => (result && result.error ? [result.error.message] : []);
    // PostgREST reports success when an UPDATE matches 0 rows (wrong filter or blocked by RLS), so ask for the rows back and count them
    const touched = (result, want) => (result && result.error ? [result.error.message]
      : Array.isArray(result && result.data) && result.data.length < want ? [`ไม่ได้บันทึก (แก้ได้ ${result.data.length}/${want} แถว: ไม่มีสิทธิ์หรือไม่พบข้อมูล)`] : []);
    const IN_CHUNK = 100;   // .in() puts the ids in the URL: 100 uuids stay well below common 8 KB URL limits
    function summary(label, total, failures) {
      const ok = total - failures.length;
      return failures.length ? `${label}: สำเร็จ ${nf(ok)} ไม่สำเร็จ ${nf(failures.length)}\n${failures.slice(0, 5).map(f => `• ${f.code}: ${f.message}`).join("\n")}` : `${label}: สำเร็จ ${nf(ok)} รายการ`;
    }
    async function finish(message, focus) { busy = false; box().classList.remove("on"); box().innerHTML = ""; current = null; toast(message.split("\n")[0]); await load(); if (onDone) onDone(focus); }
    const guard = skus => {
      if (!canEdit()) { toast("ไม่มีสิทธิ์แก้ไข"); return false; }
      if (!skus.length) { toast("เลือกสินค้าในตารางก่อน"); return false; }
      return true;
    };
    const chips = s => (s.audit || []).filter(t => A.TYPES[t].level !== "info").map(t => `<span class="tag low">${esc(A.TYPES[t].label)}</span>`).join(" ");

    // ---------- quick-edit grid ----------
    function openGrid(skus) {
      if (!guard(skus)) return;
      const rows = skus.slice(0, MAX_GRID), byId = new Map(rows.map(s => [s.id, s]));
      const note = skus.length > MAX_GRID ? `<p class="m sm">เลือก ${nf(skus.length)} รายการ แสดง ${MAX_GRID} รายการแรก (แก้ชุดนี้ให้เสร็จแล้วเลือกต่อ)</p>` : "";
      const body = `${note}<p class="m sm">แก้ในช่องได้เลย (แถวที่แก้จะเป็นสีเหลือง) · "นับจริง" เว้นว่าง = ไม่ปรับสต็อก · บันทึกครั้งเดียวทุกแถว</p>
      <div style="overflow:auto"><table><thead><tr><th>รหัส</th><th>ชื่อกลุ่ม</th><th>ยี่ห้อ/สี/ขนาด</th><th>บาร์โค้ด</th><th>ต้นทุน</th><th>ราคาขาย</th><th>ขั้นต่ำ</th><th>คงเหลือ</th><th>นับจริง</th><th>ตรวจพบ</th></tr></thead><tbody id="bk-rows">
      ${rows.map(s => { const base = B.baseUnit(s); return `<tr data-id="${s.id}"><td>${esc(s.code)}</td><td class="nm" title="${esc(s.name)}">${esc(s.name)}</td>
        <td><input data-k="variant" value="${esc(s.v)}"></td><td><input data-k="barcode" value="${esc(s.bc)}" inputmode="numeric"></td>
        <td><input class="n" data-k="cost" type="number" step="any" inputmode="decimal" value="${s.cost}"></td>
        <td><input class="n" data-k="price" type="number" step="any" inputmode="decimal" value="${base ? base.p : ""}" ${base ? "" : "disabled placeholder=\"ไม่มีหน่วย\""}></td>
        <td><input class="n" data-k="min" type="number" step="any" inputmode="decimal" value="${s.min}"></td>
        <td class="r">${nf(s.stock)}</td><td><input class="n" data-k="counted" type="number" step="any" inputmode="decimal" placeholder="—"></td><td>${chips(s)}</td></tr>`; }).join("")}
      </tbody></table></div>`;
      const footer = `<span class="sp" id="bk-msg"></span><button type="button" data-bk="close">ยกเลิก</button><button type="button" class="pri" id="bk-save" data-bk="save" disabled>บันทึก</button>`;
      const collect = tr => { const edit = {}; tr.querySelectorAll("input[data-k]").forEach(input => { edit[input.dataset.k] = input.value; }); return edit; };
      const refresh = () => {
        let changed = 0, bad = 0;
        document.querySelectorAll("#bk-rows tr").forEach(tr => {
          const diff = B.rowDiff(byId.get(tr.dataset.id), collect(tr));
          tr.classList.toggle("chg", diff.changed && !diff.errors.length); tr.classList.toggle("err", diff.errors.length > 0);
          tr.title = diff.errors.join(" · ");
          if (diff.errors.length) bad += 1; else if (diff.changed) changed += 1;
        });
        say(bad ? `⚠ ${nf(bad)} แถวมีค่าไม่ถูกต้อง (สีแดง)` : changed ? `แก้ไข ${nf(changed)} แถว` : "ยังไม่มีการแก้ไข");
        $("#bk-save").disabled = !changed || !!bad;
      };
      show("แก้ไขหลายรายการ (" + nf(rows.length) + ")", body, footer, {
        input: refresh,
        click: async t => {
          if (t.dataset.bk !== "save") return;
          const todo = [];
          document.querySelectorAll("#bk-rows tr").forEach(tr => { const s = byId.get(tr.dataset.id), diff = B.rowDiff(s, collect(tr)); if (diff.changed && !diff.errors.length) todo.push({ s, diff }); });
          if (!todo.length) return;
          busy = true; t.disabled = true;
          const results = await pool(todo, async ({ s, diff }) => {
            const errors = [];
            if (Object.keys(diff.sku).length) errors.push(...touched(await POSApi.from("skus").update(diff.sku).eq("id", s.id).select("id"), 1));
            if (diff.price !== null) errors.push(...touched(await POSApi.from("units").update({ price: diff.price }).eq("id", diff.priceUnitId).select("id"), 1));
            if (diff.counted !== null) errors.push(...errList(await POSApi.rpc("adjust_stock", { p_client_id: uid(), p_sku: s.id, p_counted: diff.counted, p_note: "ปรับในตารางแก้ไขหลายรายการ" })));
            return errors;
          }, 6, (done, total) => say(`กำลังบันทึก ${nf(done)}/${nf(total)}`));
          const failures = []; results.forEach((errors, i) => { if (errors.length) failures.push({ code: todo[i].s.code, id: todo[i].s.id, message: errors[0] }); });
          if (!failures.length) return finish(summary("บันทึกแล้ว", todo.length, failures));
          busy = false; await load(); alert(summary("บันทึกแล้วบางส่วน", todo.length, failures));
          const failedIds = new Set(failures.map(f => f.id)); openGrid(getAll().filter(s => failedIds.has(s.id)));
        }
      });
      refresh();
    }

    // ---------- set many ----------
    function openSet(skus) {
      if (!guard(skus)) return;
      if (skus.length > MAX_BULK) return toast(`เลือกเกิน ${nf(MAX_BULK)} รายการ แบ่งทำเป็นชุด`);
      const byId = new Map(skus.map(s => [s.id, s]));
      const body = `<p class="m sm">ใช้กับสินค้าที่เลือก ${nf(skus.length)} รายการ · ดูตัวอย่างก่อนยืนยันทุกครั้ง</p>
      <div class="form"><div><label for="bk-field">แก้ช่อง</label><select id="bk-field"><option value="stock">ยอดคงเหลือ (นับจริง)</option><option value="min">สต็อกขั้นต่ำ</option><option value="cost">ต้นทุน</option><option value="price">ราคาขาย (หน่วยฐาน)</option></select></div>
      <div><label for="bk-mode">วิธี</label><select id="bk-mode"><option value="set">ตั้งเป็นค่านี้</option><option value="add">บวกเพิ่ม</option><option value="sub">ลดออก</option><option value="pct">เปลี่ยนเป็น % (+/-)</option></select></div>
      <div><label for="bk-val">ค่า</label><input id="bk-val" type="number" step="any" inputmode="decimal" placeholder="เช่น 10"></div></div><div id="bk-prev" style="margin-top:10px"></div>`;
      const footer = `<span class="sp" id="bk-msg"></span><button type="button" data-bk="close">ยกเลิก</button><button type="button" class="pri" id="bk-go" data-bk="go" disabled>ใช้กับ 0 รายการ</button>`;
      let plan = null;
      const refresh = () => {
        const field = val("bk-field"), mode = val("bk-mode");
        plan = B.planSet(skus, { field, mode, value: val("bk-val") });
        const prev = $("#bk-prev");
        if (plan.error) { prev.innerHTML = `<p class="m sm">${esc(plan.error === "ใส่ตัวเลข" ? "ใส่ตัวเลขในช่อง “ค่า” เพื่อดูตัวอย่าง" : plan.error)}</p>`; $("#bk-go").disabled = true; $("#bk-go").textContent = "ใช้กับ 0 รายการ"; return; }
        const warn = [];
        if (field === "price") { const loss = plan.changes.filter(c => byId.get(c.id).cost > 0 && c.after < byId.get(c.id).cost).length; if (loss) warn.push(`⚠ ราคาใหม่ต่ำกว่าต้นทุน ${nf(loss)} รายการ`); }
        if (field === "cost") { const loss = plan.changes.filter(c => { const b = B.baseUnit(byId.get(c.id)); return b && b.p > 0 && c.after > b.p; }).length; if (loss) warn.push(`⚠ ต้นทุนใหม่สูงกว่าราคาขาย ${nf(loss)} รายการ`); }
        prev.innerHTML = `<p><b>จะเปลี่ยน ${nf(plan.changes.length)} รายการ</b> · ค่าเท่าเดิม ${nf(plan.same)} · ข้าม ${nf(plan.invalid.length)}${warn.length ? `<br><span class="low">${warn.join(" · ")}</span>` : ""}</p>
        <table><thead><tr><th>รหัส</th><th>ชื่อ</th><th>ก่อน</th><th>หลัง</th></tr></thead><tbody>${plan.changes.slice(0, 12).map(c => `<tr><td>${esc(c.code)}</td><td class="nm">${esc(byId.get(c.id).name)} ${esc(byId.get(c.id).v)}</td><td class="r">${nf(c.before)}</td><td class="r"><b>${nf(c.after)}</b></td></tr>`).join("")}</tbody></table>
        ${plan.changes.length > 12 ? `<p class="m sm">… และอีก ${nf(plan.changes.length - 12)} รายการ</p>` : ""}
        ${plan.invalid.length ? `<p class="m sm">ข้าม: ${plan.invalid.slice(0, 5).map(i => `${esc(i.code)} (${esc(i.reason)})`).join(", ")}${plan.invalid.length > 5 ? " …" : ""}</p>` : ""}`;
        const go = $("#bk-go"); go.disabled = !plan.changes.length; go.textContent = `ใช้กับ ${nf(plan.changes.length)} รายการ`;
      };
      show("ตั้งค่าสินค้าที่เลือกพร้อมกัน", body, footer, {
        input: refresh,
        click: async t => {
          if (t.dataset.bk !== "go" || !plan || !plan.changes.length) return;
          const field = val("bk-field"), mode = val("bk-mode"), label = B.FIELDS[field].label;
          if (!confirm(`เปลี่ยน “${label}” ของ ${nf(plan.changes.length)} รายการ ใช่หรือไม่?${field === "stock" ? "\n(ทุกการปรับจะบันทึกเป็นรายการปรับสต็อกในบัญชี)" : ""}`)) return;
          busy = true; t.disabled = true; const failures = [];
          const progress = (done, total) => say(`กำลังบันทึก ${nf(done)}/${nf(total)}`);
          const same = mode === "set" && field !== "stock";
          if (same) {                                   // every row gets the same value: one request per 200 rows
            const value = plan.changes[0].after, groups = chunk(plan.changes, IN_CHUNK);
            const results = await pool(groups, async group => {
              const ids = group.map(c => c.id);
              if (field === "price") return touched(await POSApi.from("units").update({ price: value }).in("id", group.map(c => c.unitId)).select("id"), ids.length);
              return touched(await POSApi.from("skus").update(field === "min" ? { min_stock: value } : { cost: value }).in("id", ids).select("id"), ids.length);
            }, 3, (done, total) => say(`กำลังบันทึก ${nf(done)}/${nf(total)} ชุด`));
            results.forEach((errors, i) => { if (errors.length) groups[i].forEach(c => failures.push({ code: c.code, message: errors[0] })); });
          } else {
            const results = await pool(plan.changes, async c => {
              if (field === "stock") {
                // เพิ่ม/ลด/เปอร์เซ็นต์: ส่งเป็นส่วนต่าง (delta) เพื่อไม่ทับยอดขายที่เกิดระหว่างพรีวิวกับกดยืนยัน; "ตั้งค่า" คือยอดนับจริง
                if (mode === "set") return errList(await POSApi.rpc("adjust_stock", { p_client_id: uid(), p_sku: c.id, p_counted: c.after, p_note: "ปรับหลายรายการ" }));
                return errList(await POSApi.rpc("adjust_stock_delta", { p_client_id: uid(), p_sku: c.id, p_delta: Math.round((c.after - c.before) * 10000) / 10000, p_note: "ปรับหลายรายการ" }));
              }
              if (field === "price") return touched(await POSApi.from("units").update({ price: c.after }).eq("id", c.unitId).select("id"), 1);
              return touched(await POSApi.from("skus").update(field === "min" ? { min_stock: c.after } : { cost: c.after }).eq("id", c.id).select("id"), 1);
            }, 6, progress);
            results.forEach((errors, i) => { if (errors.length) failures.push({ code: plan.changes[i].code, message: errors[0] }); });
          }
          if (failures.length) alert(summary("เสร็จบางส่วน", plan.changes.length, failures));
          return finish(summary(`แก้ “${label}” แล้ว`, plan.changes.length, failures));
        }
      });
      refresh();
    }

    // ---------- add sub-units / pack units ----------
    function openUnits(skus) {
      if (!guard(skus)) return;
      if (skus.length > MAX_BULK) return toast(`เลือกเกิน ${nf(MAX_BULK)} รายการ แบ่งทำเป็นชุด`);
      const byId = new Map(skus.map(s => [s.id, s]));
      const body = `<p class="m sm">เพิ่มหน่วยขายให้สินค้าที่เลือก ${nf(skus.length)} รายการ · ราคาคำนวณจากราคาหน่วยฐานของแต่ละรายการ</p>
      <div class="form"><div><label for="bk-name">ชื่อหน่วยใหม่</label><input id="bk-name" list="bk-units" placeholder="เช่น เมตร / กก. / แพ็ก / ลัง"><datalist id="bk-units"><option value="กก."><option value="กรัม"><option value="เมตร"><option value="ฟุต"><option value="แพ็ก"><option value="ลัง"><option value="กล่อง"><option value="โหล"></datalist></div>
      <div><label for="bk-kind">ชนิด</label><select id="bk-kind"><option value="split">แบ่งขาย: 1 หน่วยฐาน = N หน่วยย่อย</option><option value="pack">แพ็ก/ลัง: 1 หน่วยใหม่ = N หน่วยฐาน</option></select></div>
      <div><label for="bk-n">N = </label><input id="bk-n" type="number" step="any" inputmode="decimal" placeholder="เช่น 50 หรือ 12"></div>
      <div><label for="bk-mk">บวกกำไร % จากราคาฐาน</label><input id="bk-mk" type="number" step="any" inputmode="decimal" value="10"></div>
      <div><label for="bk-step">ปัดราคาขึ้นเป็น</label><select id="bk-step"><option value="0">ไม่ปัด (ทศนิยม 2 ตำแหน่ง)</option><option value="0.5">0.50 บาท</option><option value="1" selected>1 บาท</option><option value="5">5 บาท</option><option value="10">10 บาท</option></select></div>
      <div><label for="bk-fix">หรือตั้งราคาเท่ากันทุกรายการ (ว่าง = คำนวณ)</label><input id="bk-fix" type="number" step="any" inputmode="decimal"></div></div>
      <p class="m sm" id="bk-ratio"></p><div id="bk-prev"></div>`;
      const footer = `<span class="sp" id="bk-msg"></span><button type="button" data-bk="close">ยกเลิก</button><button type="button" class="pri" id="bk-go" data-bk="go" disabled>เพิ่มหน่วย</button>`;
      let plan = null;
      const refresh = () => {
        const ratio = B.ratioFromInput(val("bk-kind"), val("bk-n")), prev = $("#bk-prev"), go = $("#bk-go");
        plan = null; go.disabled = true; go.textContent = "เพิ่มหน่วย";
        if (ratio.error) { $("#bk-ratio").textContent = "ใส่ N เพื่อคำนวณอัตราส่วน"; prev.innerHTML = ""; return; }
        $("#bk-ratio").innerHTML = `อัตราส่วน = <b>${ratio.ratio}</b> (หน่วยฐานต่อ 1 หน่วยใหม่)${ratio.exact ? "" : ' <span class="low">⚠ หารไม่ลงตัว สต็อกอาจคลาดเคลื่อนเล็กน้อย</span>'}`;
        const fixed = val("bk-fix").trim() === "" ? NaN : num("bk-fix");
        plan = B.planUnits(skus, { name: val("bk-name"), ratio: ratio.ratio, markupPct: num("bk-mk"), step: Number(val("bk-step")), fixed });
        if (plan.error) { prev.innerHTML = `<p class="m sm">${esc(plan.error)}</p>`; plan = null; return; }
        prev.innerHTML = `<p><b>จะเพิ่ม ${nf(plan.adds.length)} รายการ</b> · ข้าม ${nf(plan.skipped.length)}</p>
        <table><thead><tr><th>รหัส</th><th>ชื่อ</th><th>ราคาฐาน</th><th>ราคา ${esc(plan.adds[0] ? plan.adds[0].name : "หน่วยใหม่")}</th></tr></thead><tbody>${plan.adds.slice(0, 12).map(a => `<tr><td>${esc(a.code)}</td><td class="nm">${esc(byId.get(a.id).name)} ${esc(byId.get(a.id).v)}</td><td class="r">${nf(a.basePrice)}</td><td class="r"><b>${nf(a.price)}</b></td></tr>`).join("")}</tbody></table>
        ${plan.adds.length > 12 ? `<p class="m sm">… และอีก ${nf(plan.adds.length - 12)} รายการ</p>` : ""}
        ${plan.skipped.length ? `<p class="m sm">ข้าม: ${plan.skipped.slice(0, 5).map(s => `${esc(s.code)} (${esc(s.reason)})`).join(", ")}${plan.skipped.length > 5 ? " …" : ""}</p>` : ""}`;
        go.disabled = !plan.adds.length; go.textContent = `เพิ่มหน่วยให้ ${nf(plan.adds.length)} รายการ`;
      };
      show("เพิ่มหน่วยแบ่งขาย / แพ็ก", body, footer, {
        input: refresh,
        click: async t => {
          if (t.dataset.bk !== "go" || !plan || !plan.adds.length) return;
          if (!confirm(`เพิ่มหน่วย “${plan.adds[0].name}” ให้ ${nf(plan.adds.length)} รายการ ใช่หรือไม่?`)) return;
          busy = true; t.disabled = true;
          const groups = chunk(plan.adds, 200), failures = [];
          const results = await pool(groups, async group => errList(await POSApi.from("units").insert(group.map(a => ({ sku_id: a.id, name: a.name, ratio: a.ratio, price: a.price })))), 3,
            (done, total) => say(`กำลังบันทึก ${nf(done)}/${nf(total)} ชุด`));
          results.forEach((errors, i) => { if (errors.length) groups[i].forEach(a => failures.push({ code: a.code, message: errors[0] })); });
          if (failures.length) alert(summary("เสร็จบางส่วน", plan.adds.length, failures));
          return finish(summary("เพิ่มหน่วยแล้ว", plan.adds.length, failures));
        }
      });
      refresh();
    }

    // ---------- add sizes / variants to a group ----------
    function openVariants(sku) {
      if (!canEdit()) return toast("ไม่มีสิทธิ์แก้ไข");
      if (!sku) return toast("เลือกสินค้าในกลุ่มที่จะเพิ่มขนาด");
      const members = getAll().filter(s => s.g === sku.g), base = B.baseUnit(sku);
      let rows = [];
      const body = `<p class="m sm">เพิ่มรายการใหม่ในกลุ่ม <b>${esc(sku.name)}</b> (มี ${nf(members.length)} รายการแล้ว: ${esc(members.slice(0, 12).map(s => s.v || "(ไม่มีขนาด)").join(", "))}${members.length > 12 ? " …" : ""})</p>
      <label for="bk-sizes">พิมพ์ขนาด/แบบ ทีละบรรทัด หรือคั่นด้วยจุลภาค</label><textarea id="bk-sizes" rows="4" style="width:100%" placeholder="เช่น&#10;4 หุน, 6 หุน&#10;1 นิ้ว&#10;1-1/4 นิ้ว"></textarea>
      <div class="form"><div><label for="bk-d-unit">หน่วยนับสต็อก</label><input id="bk-d-unit" value="${esc(sku.unit || "ชิ้น")}"></div>
      <div><label for="bk-d-cost">ต้นทุนเริ่มต้น</label><input id="bk-d-cost" type="number" step="any" inputmode="decimal" value="${sku.cost || 0}"></div>
      <div><label for="bk-d-price">ราคาขายเริ่มต้น</label><input id="bk-d-price" type="number" step="any" inputmode="decimal" value="${base ? base.p : 0}"></div>
      <div><label for="bk-d-min">ขั้นต่ำ</label><input id="bk-d-min" type="number" step="any" inputmode="decimal" value="${sku.min || 0}"></div>
      <div><label for="bk-d-stock">สต็อกเริ่มต้น</label><input id="bk-d-stock" type="number" step="any" inputmode="decimal" value="0"></div></div>
      <div class="row" style="margin-top:8px"><button type="button" data-bk="make">สร้างแถวจากรายการที่พิมพ์</button><button type="button" data-bk="blank">+ เพิ่มแถวเปล่า</button></div>
      <div id="bk-tbl" style="margin-top:10px"></div>`;
      const footer = `<span class="sp" id="bk-msg"></span><button type="button" data-bk="close">ยกเลิก</button><button type="button" class="pri" id="bk-go" data-bk="go" disabled>บันทึก</button>`;
      const defaults = () => ({ cost: val("bk-d-cost"), price: val("bk-d-price"), min: val("bk-d-min"), stock: val("bk-d-stock") });
      const dupFlags = () => { const flags = B.planVariants(members.map(s => s.v), rows.map(r => r.variant)); const seen = new Set(); return flags.map((f, i) => { const key = f.variant.replace(/\s+/g, " ").trim().toLowerCase(); const again = seen.has(key); seen.add(key); return f.duplicate || again || !key; }); };
      const paint = () => {
        const flags = dupFlags(), ok = rows.filter((r, i) => !flags[i]).length;
        $("#bk-tbl").innerHTML = rows.length ? `<table><thead><tr><th>ขนาด/แบบ</th><th>ต้นทุน</th><th>ราคาขาย</th><th>ขั้นต่ำ</th><th>สต็อกเริ่มต้น</th><th></th></tr></thead><tbody>${rows.map((r, i) =>
          `<tr data-i="${i}" class="${flags[i] ? "err" : ""}"><td><input data-f="variant" value="${esc(r.variant)}" placeholder="ขนาด/แบบ"></td>${["cost", "price", "min", "stock"].map(k => `<td><input class="n" data-f="${k}" type="number" step="any" inputmode="decimal" value="${esc(r[k])}"></td>`).join("")}<td><button type="button" data-bk="del" data-i="${i}">✕</button></td></tr>${flags[i] ? `<tr class="err"><td colspan="6" class="m sm">${r.variant.trim() ? "มีขนาดนี้ในกลุ่มแล้ว/ซ้ำในตาราง จะไม่ถูกบันทึก" : "ยังไม่ได้ใส่ชื่อขนาด"}</td></tr>` : ""}`).join("")}</tbody></table>` : '<p class="m sm">ยังไม่มีแถว</p>';
        const go = $("#bk-go"); go.disabled = !ok; go.textContent = `บันทึก ${nf(ok)} รายการ`;
      };
      const addRows = sizes => { const d = defaults(); sizes.forEach(variant => rows.push({ variant, ...d })); paint(); };
      show("เพิ่มขนาด/แบบในกลุ่ม", body, footer, {
        input: e => { const tr = e.target.closest("tr[data-i]"); if (!tr || !e.target.dataset.f) return; rows[+tr.dataset.i][e.target.dataset.f] = e.target.value; if (e.target.dataset.f === "variant" && e.type === "change") paint(); },
        click: async t => {
          if (t.dataset.bk === "make") { const sizes = B.parseSizes(val("bk-sizes")); if (!sizes.length) return toast("พิมพ์ขนาดก่อน"); $("#bk-sizes").value = ""; return addRows(sizes); }
          if (t.dataset.bk === "blank") return addRows([""]);
          if (t.dataset.bk === "del") { rows.splice(+t.dataset.i, 1); return paint(); }
          if (t.dataset.bk !== "go") return;
          const flags = dupFlags(), todo = rows.filter((r, i) => !flags[i]);
          if (!todo.length) return;
          const bad = todo.find(r => ["cost", "price", "min", "stock"].some(k => String(r[k]).trim() !== "" && !(Number(r[k]) >= 0)));
          if (bad) return toast(`ตัวเลขไม่ถูกต้องในแถว “${bad.variant}”`);
          busy = true; t.disabled = true; const unit = val("bk-d-unit").trim() || "ชิ้น";
          const results = await pool(todo, async r => errList(await POSApi.rpc("upsert_product_item", {
            p_group_code: sku.gcode || null, p_name: sku.name, p_variant: r.variant.trim(), p_base_unit: unit,
            p_cost: Number(r.cost) || 0, p_price: Number(r.price) || 0, p_stock: Number(r.stock) > 0 ? Number(r.stock) : null, p_min_stock: Number(r.min) || 0 })),
          4, (done, total) => say(`กำลังสร้าง ${nf(done)}/${nf(total)}`));
          const failures = []; results.forEach((errors, i) => { if (errors.length) failures.push({ code: todo[i].variant, message: errors[0] }); });
          if (failures.length) alert(summary("เสร็จบางส่วน", todo.length, failures));
          return finish(summary("เพิ่มขนาดแล้ว", todo.length, failures), sku.name);
        }
      });
      paint();
    }

    function init() {
      const el = box(); if (!el) return;
      el.addEventListener("click", e => { const t = e.target.closest("[data-bk]"); if (!t) return; if (t.dataset.bk === "close") return close(); if (current && current.click) current.click(t, e); });
      el.addEventListener("input", e => { if (current && current.input) current.input(e); });
      el.addEventListener("change", e => { if (current && current.input) current.input(e); });
      document.addEventListener("keydown", e => { if (e.key === "Escape" && el.classList.contains("on")) close(); });
    }
    return Object.freeze({ init, openGrid, openSet, openUnits, openVariants, close });
  }
  root.POSProductBulkUI = Object.freeze({ create });
})(window);
