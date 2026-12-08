/* Import by file: bulk product-photo upload and the Excel/CSV product import (the "นำเข้า" drawer).
   Matching and parsing rules live in pure modules (product-images.js, product-bulk.js); this file is the drawer UI
   and the database writes. app.js owns the catalogue (reassigned on every load), so it is read through
   getState() at call time and never captured. */
(function (root) {
  "use strict";
  function create({ $, POSApi, sb, toast, esc, nf, fmt, load, putGroupImage, shrink, resetDrawer, getState }) {
    let impRows = [];

    // Click wiring; call once after the DOM is ready.
    function init() {
      $("#pimp").onclick = () => {
        impRows = [];
        $("#dr").innerHTML = `<h2>นำเข้าสินค้าและรูปภาพด้วยไฟล์</h2>
  <div class="seg" id="imp-seg">
    <button class="on" data-m="img">1. อัปโหลดรูปภาพจำนวนมาก (แนะนำ)</button>
    <button data-m="file">2. นำเข้าข้อมูลสินค้า (Excel / CSV)</button>
  </div>
  <div id="imp-img-box">
    <p class="m sm">ตั้งชื่อไฟล์รูปเป็น <b>ชื่อสินค้า</b> (เช่น <b>ท่อ PVC.jpg</b> หรือ <b>ท่อ PVC 4 หุน.jpg</b>) ระบบจับคู่กับชื่อสินค้าในฐานข้อมูล (ไม่สนตัวพิมพ์/ช่องว่าง) แล้วเก็บรูปใน Storage ด้วยรหัสภายในภาษาอังกฤษ <b>p/&lt;รหัสภายในของกลุ่ม&gt;.jpg</b> (ไม่ใช้รหัสกลุ่ม G0001 เพราะรหัสเปลี่ยนได้เมื่อรันรหัสใหม่) เพราะ Supabase ไม่รับชื่อไฟล์ภาษาไทย อัปโหลดซ้ำจะทับรูปเดิม ไม่เหลือไฟล์ค้าง</p>
    <div class="dropzone" id="img-dz">แตกไฟล์ ZIP ก่อน แล้วเลือกไฟล์รูปภาพได้พร้อมกันหลายไฟล์ (แนะนำครั้งละ 200-300 รูป)</div>
    <input type="file" id="img-f" accept="image/*" multiple style="display:none">
    <div class="row" style="margin-top:8px"><button id="img-fix" type="button">จัดชื่อรูปเดิมในฐานข้อมูลเป็นรหัสภาษาอังกฤษ</button></div>
    <div id="img-log" class="sm" style="margin-top:8px"></div>
  </div>
  <div id="imp-file-box" style="display:none">
    <p class="m sm">รองรับไฟล์ <b>.xlsx, .xls, .csv</b> (หากใส่คอลัมน์ <b>รหัสสินค้า</b> เดิม เช่น P0001-01 ระบบจะอัปเดตทับรายการเดิมโดยไม่สร้างซ้ำ)</p>
    <div class="row" style="margin-bottom:8px">
      <button id="imp-tpl">ดาวน์โหลดไฟล์ตัวอย่าง (.csv)</button>
    </div>
    <div class="dropzone" id="imp-dz">คลิกเลือกไฟล์ Excel หรือ CSV ที่นี่</div>
    <input type="file" id="imp-f" accept=".csv,.xlsx,.xls" style="display:none">
    <div id="imp-prev"></div>
    <button class="pri" id="imp-go" style="width:100%;margin-top:10px;display:none">เริ่มนำเข้าข้อมูล</button>
    <div id="imp-log" class="sm" style="margin-top:8px"></div>
  </div>
  <div class="row" style="margin-top:14px"><button id="imp-cx">ปิด</button></div>`;
        resetDrawer();
        $("#dr").classList.add("on");
        $("#imp-cx").onclick = () => $("#dr").classList.remove("on");

        $("#imp-seg").onclick = e => {
          const b = e.target.closest("button[data-m]"); if (!b) return;
          document.querySelectorAll("#imp-seg button").forEach(x => x.classList.toggle("on", x === b));
          $("#imp-file-box").style.display = b.dataset.m === "file" ? "" : "none";
          $("#imp-img-box").style.display = b.dataset.m === "img" ? "" : "none";
        };

        $("#imp-tpl").onclick = () => {
          const sample = "\uFEFFรหัสสินค้า,ชื่อสินค้า,ยี่ห้อ/สี/ขนาด,บาร์โค้ด,หน่วยนับ,ต้นทุน,ราคาขาย,สต็อกเริ่มต้น,ขั้นต่ำ,หมวดหมู่,รหัสกลุ่ม\n" +
            ",กาแฟกระป๋อง เบอร์ดี้,โรบัสต้า 180 มล.,,กระป๋อง,11,15,24,6,เครื่องดื่ม,\n" +
            ",ปากกาลูกลื่น แลนเซอร์,น้ำเงิน 0.5 มม.,8851234567890,ด้าม,4.5,7,100,20,เครื่องเขียน,";
          const blob = new Blob([sample], { type: "text/csv;charset=utf-8;" });
          const a = document.createElement("a"); a.href = URL.createObjectURL(blob); a.download = "smartpos_template.csv"; a.click();
        };

        $("#imp-dz").onclick = () => $("#imp-f").click();
        $("#imp-f").onchange = async e => {
          const file = e.target.files[0]; if (!file) return;
          const buf = await file.arrayBuffer();
          const wb = XLSX.read(buf, { type: "array" });
          const ws = wb.Sheets[wb.SheetNames[0]];
          const json = XLSX.utils.sheet_to_json(ws, { defval: "" });
          impRows = json.map(r => {
            const get = (...keys) => {
              for (const k of Object.keys(r)) {
                const ck = k.trim().toLowerCase();
                if (keys.some(x => ck.includes(x))) return r[k];
              }
              return "";
            };
            return {
              sku_code: String(get("รหัสสินค้า", "sku", "code")).trim(),
              name: String(get("ชื่อสินค้า", "name", "product")).trim(),
              variant: String(get("ยี่ห้อ", "สี", "ขนาด", "variant", "รุ่น")).trim(),
              barcode: String(get("บาร์โค้ด", "barcode")).trim(),
              unit: String(get("หน่วย", "unit")).trim() || "ชิ้น",
              cost: parseFloat(get("ต้นทุน", "cost")) || 0,
              price: parseFloat(get("ราคา", "price")) || 0,
              stock: get("สต็อก", "คงเหลือ", "stock", "qty") === "" ? null : parseFloat(get("สต็อก", "คงเหลือ", "stock", "qty")),
              min: parseFloat(get("ขั้นต่ำ", "min")) || 0,
              category: String(get("หมวด", "category", "cat")).trim(),
              group_code: String(get("รหัสกลุ่ม", "group")).trim(),
              image_url: String(get("รูป", "image")).trim()
            };
          }).filter(r => r.name);

          if (!impRows.length) {
            $("#imp-prev").innerHTML = '<p class="low">ไม่พบข้อมูลสินค้าในไฟล์ (ตรวจสอบหัวคอลัมน์ "ชื่อสินค้า")</p>';
            $("#imp-go").style.display = "none";
            return;
          }
          $("#imp-prev").innerHTML = `<div class="sm" style="margin-top:8px">พบข้อมูล <b>${impRows.length}</b> รายการ (แสดงตัวอย่าง 5 รายการแรก):</div>
    <table class="imp-tbl"><tr><th>รหัสสินค้า</th><th>ชื่อสินค้า</th><th>รุ่น/ขนาด</th><th>ราคา</th><th>สต็อก</th></tr>
    ${impRows.slice(0, 5).map(r => `<tr><td>${esc(r.sku_code || "(อัตโนมัติ)")}</td><td>${esc(r.name)}</td><td>${esc(r.variant)}</td><td>${fmt(r.price)}</td><td>${r.stock ?? "-"}</td></tr>`).join("")}</table>`;
          $("#imp-go").style.display = "";
        };

        $("#imp-go").onclick = async () => {
          const b = $("#imp-go"), log = $("#imp-log");
          b.disabled = true;
          let ok = 0, fail = 0, errs = [];
          for (let i = 0; i < impRows.length; i++) {
            const r = impRows[i];
            log.innerHTML = `กำลังนำเข้า ${i + 1} / ${impRows.length} รายการ...`;
            const args = {
              p_group_code: r.group_code || null,
              p_name: r.name,
              p_variant: r.variant,
              p_barcode: r.barcode || null,
              p_base_unit: r.unit,
              p_cost: r.cost,
              p_price: r.price,
              p_stock: r.stock,
              p_min_stock: r.min,
              p_category: r.category || null,
              p_image_url: r.image_url || null
            };
            const existingSku = r.sku_code
              ? getState().S.find(s => s.code.toLowerCase() === r.sku_code.toLowerCase())
              : null;
            if (existingSku) args.p_sku_id = existingSku.id;
            const { data, error } = await POSApi.rpc("upsert_product_item", args);
            if (error) { fail++; errs.push(`แถว ${i + 2} (${r.name}): ${error.message}`); }
            else if (r.sku_code && !existingSku) {
              const codeResult = await POSApi.rpc("set_sku_code", { p_sku_id: data.id, p_sku_code: r.sku_code });
              if (codeResult.error) { fail++; errs.push(`แถว ${i + 2} (${r.name}): ${codeResult.error.message}`); }
              else ok++;
            } else ok++;
          }
          log.innerHTML = `<b style="color:var(--ok)">นำเข้าสำเร็จ ${ok} รายการ</b>` +
            (fail ? `<br><b class="low">ไม่สำเร็จ ${fail} รายการ:</b><br><small class="low">${errs.slice(0, 10).map(esc).join("<br>")}</small>` : "");
          b.disabled = false;
          await load();
        };

        $("#img-dz").onclick = () => $("#img-f").click();
        $("#img-f").onchange = async e => {
          const files = [...e.target.files]; if (!files.length) return;
          if (!getState().canEdit) return toast("ไม่มีสิทธิ์แก้ไข");
          const log = $("#img-log"), index = POSProductImages.buildIndex([...getState().G.values()], getState().S);
          let ok = 0, skip = 0; const logs = [], done = new Map();   // group id -> file that already gave it a picture in this run
          for (let i = 0; i < files.length; i++) {
            const f = files[i], m = POSProductImages.match(f.name, index);
            log.textContent = `กำลังประมวลผลรูป ${i + 1} / ${files.length} (${f.name})...`;
            if (m.status !== "ok") {
              skip++; logs.push(m.status === "ambiguous" ? `! ${esc(f.name)} — ชื่อตรงกับหลายกลุ่ม: ${esc(m.groups.map(g => `${g.name} (${g.code})`).join(", "))}` : `✗ ${esc(f.name)} — ไม่พบสินค้าชื่อนี้`);
              continue;
            }
            const dup = m.groups.find(g => done.has(g.id));
            if (dup) { skip++; logs.push(`! ${esc(f.name)} — ข้าม: ${esc(dup.name)} ได้รูปจากไฟล์ ${esc(done.get(dup.id))} ไปแล้วในรอบนี้`); continue; }
            try {
              const blob = await shrink(f), url = await putGroupImage(m.groups[0], blob);
              const r = await POSApi.from("products").update({ image_url: url }).in("id", m.groups.map(g => g.id)).select("id");
              if (r.error) throw r.error;
              if ((r.data || []).length < m.groups.length) throw new Error("บันทึกลิงก์รูปไม่ครบ (ไม่มีสิทธิ์หรือไม่พบกลุ่ม)");
              m.groups.forEach(g => done.set(g.id, f.name)); ok++;
              logs.push(`✓ ${esc(f.name)} → ${esc(m.groups.map(g => g.name).join(", "))} (${esc(m.how)}) · ${esc(POSProductImages.storageKey(m.groups[0]))}`);
            } catch (err) { skip++; logs.push(`✗ ${esc(f.name)} — อัปโหลดล้มเหลว: ${esc(err.message || err)}`); }
          }
          log.innerHTML = `<b style="color:var(--ok)">อัปโหลดและจับคู่สำเร็จ ${ok} รูป</b> · ข้าม/ไม่พบ ${skip} รูป<div style="max-height:240px;overflow:auto;margin-top:6px">${logs.join("<br>")}</div>`;
          e.target.value = "";
          await load();
        };
        $("#img-fix").onclick = async () => {
          if (!getState().canEdit) return toast("ไม่มีสิทธิ์แก้ไข");
          const todo = POSProductImages.planRename([...getState().G.values()]);
          if (!todo.length) return toast("รูปทุกกลุ่มใช้ชื่อรหัสภาษาอังกฤษแล้ว");
          if (!confirm(`จัดชื่อไฟล์รูป ${nf(todo.length)} กลุ่มใหม่เป็น p/<รหัสภายในของกลุ่ม>.jpg ?\nระบบจะคัดลอกรูปเดิมไปชื่อใหม่ แก้ลิงก์ในฐานข้อมูล แล้วลบไฟล์เก่าที่ไม่มีกลุ่มใดใช้แล้ว\n(ชื่อสินค้าภาษาไทยยังอยู่ในฐานข้อมูลตามเดิม)`)) return;
          const log = $("#img-log"), failed = [], oldPaths = new Set(); let n = 0, next = 0;
          const worker = async () => {
            for (;;) {
              const t = todo[next++]; if (!t) return;
              try {
                const res = await fetch(t.group.image_url); if (!res.ok) throw new Error(`โหลดรูปเดิมไม่ได้ (${res.status})`);
                const url = await putGroupImage(t.group, await res.blob());
                const r = await POSApi.from("products").update({ image_url: url }).eq("id", t.group.id).select("id");
                if (r.error) throw r.error; if (!(r.data || []).length) throw new Error("บันทึกลิงก์ไม่ได้ (ไม่มีสิทธิ์)");
                if (t.from) oldPaths.add(t.from);
              } catch (err) { failed.push(`${t.group.code} ${t.group.name}: ${err.message || err}`); }
              n++; log.textContent = `กำลังจัดชื่อรูป ${nf(n)} / ${nf(todo.length)}`;
            }
          };
          await Promise.all(Array.from({ length: 3 }, worker));
          await load();
          const stillUsed = new Set([...getState().G.values()].map(g => POSProductImages.pathFromUrl(g.image_url)));
          const removable = [...oldPaths].filter(p => p && !stillUsed.has(p)); let removed = 0, removeErr = "";
          for (let i = 0; i < removable.length; i += 100) {
            const r = await sb.storage.from("product-images").remove(removable.slice(i, i + 100));
            if (r.error) removeErr = r.error.message; else removed += (r.data || []).length;
          }
          log.innerHTML = `<b style="color:var(--ok)">จัดชื่อรูปแล้ว ${nf(todo.length - failed.length)} กลุ่ม</b> · ลบไฟล์เก่า ${nf(removed)} ไฟล์${removeErr ? ` <span class="low">(ลบไฟล์เก่าไม่ครบ: ${esc(removeErr)})</span>` : ""}${failed.length ? `<br><b class="low">ไม่สำเร็จ ${nf(failed.length)}:</b><div class="low" style="max-height:200px;overflow:auto">${failed.slice(0, 30).map(esc).join("<br>")}</div>` : ""}`;
        };
      };
    }

    return Object.freeze({ init });
  }
  root.POSProductImport = Object.freeze({ create });
})(window);
