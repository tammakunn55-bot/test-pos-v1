/* Pure sales-domain calculations. No DOM, storage, or network dependencies. */
(function (root) {
  "use strict";
  const round2 = value => Math.round((Number(value || 0) + Number.EPSILON) * 100) / 100;
  // ปัดรายบรรทัดเป็นสตางค์เหมือน post_doc (round(qty*price,2)) เพื่อให้ยอดในใบเสร็จตรงกับบัญชี
  const subtotal = lines => (lines || []).reduce((sum, line) => sum + Math.round(((+line.q || 0) * (+line.u?.p || 0) + Number.EPSILON) * 100) / 100, 0);
  const discount = value => Math.max(0, parseFloat(value) || 0);
  const total = (lines, discountValue, vatRate) => round2(Math.max(0, subtotal(lines) - discountValue) * (1 + (+vatRate || 0)));
  root.POSSalesCore = Object.freeze({ subtotal, discount, total });
})(window);
