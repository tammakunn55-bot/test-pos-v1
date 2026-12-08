/* Pure inventory filtering/sorting. UI rendering remains in app.js. */
(function (root) {
  "use strict";
  const hasImage = value => /^https?:\/\//i.test(value || "");
  function filterSkus({ skus, words, group, category, imageMode, productCategories, stockMode }) {
    const result = (skus || []).filter(sku => {
      if (group && sku.gcode.toLowerCase() !== group && sku.name.toLowerCase() !== group) return false;
      if (category && !(productCategories.get(sku.g) || new Set()).has(category)) return false;
      if (imageMode === "no" && hasImage(sku.img)) return false;
      if (imageMode === "yes" && !hasImage(sku.img)) return false;
      if (imageMode === "dup" && !sku.isDup) return false;
      if (imageMode === "imp" && !sku.isImp) return false;
      if (typeof imageMode === "string" && imageMode.startsWith("audit:")) {
        const type = imageMode.slice(6), found = sku.audit || [];
        if (type === "fix" ? !sku.auditFix : type === "any" ? !found.length : !found.includes(type)) return false;
      }
      if (stockMode === "out" && !(sku.stock <= 0)) return false;
      if (stockMode === "neg" && !(sku.stock < 0)) return false;
      if (stockMode === "has" && !(sku.stock > 0)) return false;
      if (stockMode === "low" && !(sku.min > 0 && sku.stock > 0 && sku.stock <= sku.min)) return false;
      return (words || []).every(word => sku.t.includes(word) || (sku.tc && sku.tc.includes(word)));
    });
    if (imageMode === "dup") result.sort((a, b) => a.name.localeCompare(b.name, "th") || (a.code < b.code ? -1 : 1));
    else result.sort((a, b) => a.code < b.code ? -1 : 1);
    return result;
  }
  root.POSInventoryCore = Object.freeze({ filterSkus });
})(window);
