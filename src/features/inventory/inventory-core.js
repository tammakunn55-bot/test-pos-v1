/* Pure inventory filtering/sorting. UI rendering remains in app.js. */
(function (root) {
  "use strict";
  const hasImage = value => /^https?:\/\//i.test(value || "");
  // One definition of "out / low / negative" for every screen (product table, receiving picker, sale filters).
  // neg: stock < 0 · out: stock = 0 · low: 0 < stock <= min (min > 0). "need" = anything worth re-ordering.
  function stockState(sku) {
    if (sku.stock < 0) return { k: "neg", t: "ติดลบ" };
    if (sku.stock === 0) return { k: "out", t: "หมด" };
    if (sku.min > 0 && sku.stock <= sku.min) return { k: "low", t: "ใกล้หมด" };
    return null;
  }
  function stockMatch(mode, sku) {
    if (mode === "out") return sku.stock <= 0;
    if (mode === "neg") return sku.stock < 0;
    if (mode === "has") return sku.stock > 0;
    if (mode === "low") return sku.min > 0 && sku.stock > 0 && sku.stock <= sku.min;
    if (mode === "need") return sku.stock <= 0 || (sku.min > 0 && sku.stock <= sku.min);
    return true;
  }
  function filterSkus({ skus, words, group, category, imageMode, productCategories, stockMode }) {
    const result = (skus || []).filter(sku => {
      if (group && sku.gcode.toLowerCase() !== group && sku.name.toLowerCase() !== group) return false;
      if (category && !(category instanceof Set ? [...category].some(id => (productCategories.get(sku.g) || new Set()).has(id)) : (productCategories.get(sku.g) || new Set()).has(category))) return false;
      if (imageMode === "no" && hasImage(sku.img)) return false;
      if (imageMode === "yes" && !hasImage(sku.img)) return false;
      if (imageMode === "dup" && !sku.isDup) return false;
      if (typeof imageMode === "string" && imageMode.startsWith("audit:")) {
        const type = imageMode.slice(6), found = sku.audit || [];
        if (type === "fix" ? !sku.auditFix : type === "any" ? !found.length : !found.includes(type)) return false;
      }
      if (stockMode && !stockMatch(stockMode, sku)) return false;
      return (words || []).every(word => sku.t.includes(word) || (sku.tc && sku.tc.includes(word)));
    });
    if (imageMode === "dup") result.sort((a, b) => a.name.localeCompare(b.name, "th") || (a.code < b.code ? -1 : 1));
    else result.sort((a, b) => a.code < b.code ? -1 : 1);
    return result;
  }
  root.POSInventoryCore = Object.freeze({ filterSkus, stockState, stockMatch });
})(window);
