(function (global) {
  "use strict";
  function create(deps) {
    const { $, POSApi, toast, load, getCategories, canEdit } = deps;
    let initialized = false;

    function render() {
      const categories = getCategories();
      const disabled = canEdit() ? "" : "disabled";
      $("#cat-list").innerHTML = categories.length
        ? categories.map((category, index) => `<li><span><b>${escapeHtml(category.code || "")}</b> ${escapeHtml(category.name)}</span><span><button data-a="e" data-i="${index}" ${disabled}>แก้ชื่อ</button> <button data-a="x" data-i="${index}" ${disabled}>ลบ</button></span></li>`).join("")
        : '<li class="m">ยังไม่มีหมวดหมู่</li>';
    }

    function escapeHtml(value) {
      return String(value ?? "").replace(/[&<>\"]/g, char => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[char]));
    }

    async function finish(result) {
      if (result.error) return toast(result.error.message);
      await load();
    }

    function init() {
      if (initialized) return;
      initialized = true;
      $("#cat-add").onclick = async () => {
        if (!canEdit()) return toast("ไม่มีสิทธิ์แก้ไขหมวดหมู่");
        const name = prompt("ชื่อหมวดหมู่ใหม่ (รหัสจะสร้างให้อัตโนมัติ)");
        if (name && name.trim()) await finish(await POSApi.from("categories").insert({ name: name.trim(), sort: getCategories().length }));
      };
      $("#cat-list").addEventListener("click", async event => {
        const button = event.target.closest("button[data-a]");
        if (!button) return;
        if (!canEdit()) return toast("ไม่มีสิทธิ์แก้ไขหมวดหมู่");
        const category = getCategories()[Number(button.dataset.i)];
        if (!category) return;
        if (button.dataset.a === "e") {
          const name = prompt("ชื่อหมวดหมู่", category.name);
          if (name && name.trim() && name.trim() !== category.name) {
            await finish(await POSApi.from("categories").update({ name: name.trim() }).eq("id", category.id));
          }
        } else if (button.dataset.a === "x" && confirm(`ลบหมวดหมู่ "${category.name}"? (สินค้าจะไม่ถูกลบ แต่หลุดจากหมวดนี้)`)) {
          await finish(await POSApi.from("categories").delete().eq("id", category.id));
        }
      });
    }

    return Object.freeze({ init, render });
  }
  global.POSCategoriesFeature = Object.freeze({ create });
})(window);
