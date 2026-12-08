(function (global) {
  "use strict";
  function create(deps) {
    const { $, POSApi, toast, load, getCategories, canEdit } = deps;
    let initialized = false;
    const esc = value => String(value ?? "").replace(/[&<>\"]/g, char => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[char]));
    const roots = () => getCategories().filter(c => !c.parent_id);
    const children = id => getCategories().filter(c => c.parent_id === id);
    function render() {
      const categories = getCategories(), disabled = canEdit() ? "" : "disabled";
      const rows = categories.slice().sort((a,b) => (a.sort-b.sort) || a.name.localeCompare(b.name,"th"));
      const html = [];
      rows.filter(c => !c.parent_id).forEach(parent => {
        const canMove = children(parent.id).length === 0;
        html.push(`<li class="cat-parent"><span><b>${esc(parent.code || "")}</b> ${esc(parent.name)} <small class="m">หมวดหลัก</small></span><span><button data-a="e" data-id="${parent.id}" ${disabled}>แก้ชื่อ</button> <button data-a="s" data-id="${parent.id}" ${disabled}>เพิ่มหมวดย่อย</button> <button data-a="m" data-id="${parent.id}" ${disabled || !canMove ? "disabled title=\"หมวดหลักที่มีหมวดย่อยย้ายไม่ได้\"" : ""}>ย้าย</button> <button data-a="x" data-id="${parent.id}" ${disabled}>ลบ</button></span></li>`);
        children(parent.id).forEach(child => html.push(`<li class="cat-child"><span>↳ <b>${esc(child.code || "")}</b> ${esc(child.name)} <small class="m">หมวดย่อยของ ${esc(parent.name)}</small></span><span><button data-a="e" data-id="${child.id}" ${disabled}>แก้ชื่อ</button> <button data-a="m" data-id="${child.id}" ${disabled}>ย้าย</button> <button data-a="x" data-id="${child.id}" ${disabled}>ลบ</button></span></li>`));
      });
      rows.filter(c => c.parent_id && !getCategories().some(x => x.id === c.parent_id)).forEach(c => html.push(`<li><span>${esc(c.name)}</span></li>`));
      if (!rows.length) html.push('<li class="m">ยังไม่มีหมวดหมู่</li>');
      $("#cat-list").innerHTML = html.join("");
    }
    async function finish(operation) {
      try {
        const result = await operation;
        if (result && result.error) { toast(result.error.message || "บันทึกหมวดหมู่ไม่สำเร็จ"); return false; }
        const ok = await load();
        if (!ok) toast("บันทึกแล้ว แต่โหลดข้อมูลล่าสุดไม่สำเร็จ กรุณากดรีเฟรชข้อมูล");
        return ok;
      } catch (error) {
        toast(error && error.message ? error.message : "บันทึกหมวดหมู่ไม่สำเร็จ");
        return false;
      }
    }
    function init() {
      if (initialized) return; initialized = true;
      $("#cat-add").onclick = async () => {
        if (!canEdit()) return toast("ไม่มีสิทธิ์แก้ไขหมวดหมู่");
        const name = prompt("ชื่อหมวดหมู่หลักใหม่");
        if (name && name.trim()) await finish(POSApi.from("categories").insert({ name: name.trim(), sort: getCategories().length }));
      };
      $("#cat-list").addEventListener("click", async event => {
        const button = event.target.closest("button[data-a]"); if (!button) return;
        if (!canEdit()) return toast("ไม่มีสิทธิ์แก้ไขหมวดหมู่");
        const cats = getCategories(), category = cats.find(c => c.id === button.dataset.id); if (!category) return;
        const action = button.dataset.a;
        if (action === "e") {
          const name = prompt("ชื่อหมวดหมู่", category.name);
          if (name && name.trim() && name.trim() !== category.name) await finish(POSApi.from("categories").update({ name: name.trim() }).eq("id", category.id));
        } else if (action === "s") {
          if (category.parent_id) return toast("หมวดย่อยไม่สามารถมีหมวดย่อยซ้อนอีกชั้นได้");
          const name = prompt(`เพิ่มหมวดย่อยใน “${category.name}”`);
          if (name && name.trim()) await finish(POSApi.from("categories").insert({ name: name.trim(), parent_id: category.id, sort: children(category.id).length }));
        } else if (action === "m") {
          const hasChildren = children(category.id).length > 0;
          const choices = (hasChildren ? [] : roots()).filter(c => c.id !== category.id && (!category.parent_id || c.id !== category.parent_id));
          const lines = ["0 = ย้ายเป็นหมวดหลัก", ...choices.map((c,i) => `${i+1} = ${c.name}`)];
          const answer = prompt(`ย้าย “${category.name}” ไปไว้ที่ใด?\n${lines.join("\n")}`, category.parent_id ? String(Math.max(0, choices.findIndex(c => c.id === category.parent_id)+1)) : "0");
          if (answer === null) return;
          const n = Number(answer); if (!Number.isInteger(n) || n < 0 || n > choices.length) return toast("เลือกปลายทางไม่ถูกต้อง");
          const parent_id = n === 0 ? null : choices[n-1].id;
          await finish(POSApi.from("categories").update({ parent_id }).eq("id", category.id));
        } else if (action === "x" && confirm(`ลบหมวดหมู่ “${category.name}”? สินค้าไม่ถูกลบ และจะถูกนำออกจากหมวดนี้`)) {
          await finish(POSApi.from("categories").delete().eq("id", category.id));
        }
      });
    }
    return Object.freeze({ init, render });
  }
  global.POSCategoriesFeature = Object.freeze({ create });
})(window);
