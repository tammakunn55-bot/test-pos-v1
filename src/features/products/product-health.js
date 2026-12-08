/* Data-health fixes for the product table (pure logic, no DOM, no network).
   Rules chosen by the shop owner:
     no cost         -> cost  = 80% of the selling price
     no selling price-> price = cost * (1 + configurable markup; default 30%)
   Cost is stored per BASE unit; a unit with ratio r sells r base units, so price = cost * r * 1.30. */
(function (root) {
  "use strict";
  const round2 = v => Math.round(v * 100) / 100;
  const clean = v => root.POSProductRegroup.clean(v);   // shared text normaliser (product-regroup.js loads first)

  // sku: { id, code, name, v, cost, active, units: [{ id, n, r, p }] } -> { items, skipped, stats }
  function planFill(skus, opt = {}) {
    const costRatio = opt.costRatio ?? 0.8;
    const markup = opt.markupPct != null ? Number(opt.markupPct) / 100 : (opt.markup ?? 0.3);
    if (!Number.isFinite(markup) || markup < 0 || markup > 5) throw new RangeError("เปอร์เซ็นต์กำไรต้องอยู่ระหว่าง 0 ถึง 500");
    const items = [], skipped = [];
    (skus || []).forEach(s => {
      if (s.active === false) return;                               // archived items are history only
      const units = s.units || [], costMissing = !(s.cost > 0), zero = units.filter(u => !(u.p > 0));
      if (!costMissing && !zero.length) return;
      const skip = reason => skipped.push({ id: s.id, code: s.code, name: s.name, variant: s.v, reason });
      if (!units.length) return skip("ไม่มีหน่วยขาย ต้องเพิ่มหน่วยและราคาเอง");
      const item = { id: s.id, code: s.code, name: s.name, variant: s.v || "", oldCost: s.cost > 0 ? s.cost : 0, cost: null, units: [] };
      if (costMissing) {
        // reference = the cheapest-ratio unit that has a price (price per base unit = p / r)
        const ref = units.filter(u => u.p > 0).sort((a, b) => (a.r || 1) - (b.r || 1))[0];
        if (!ref) return skip("ไม่มีทั้งต้นทุนและราคาขาย ต้องกรอกเอง");
        item.cost = round2(costRatio * ref.p / (ref.r || 1));
        if (!(item.cost > 0)) return skip("ต้นทุนที่คำนวณได้ปัดเป็น 0 ต้องกรอกเอง");
        // a cost we just estimated is not evidence for pricing other units: leave them for the owner
        if (zero.length) skip(`ตั้งต้นทุนจากราคาขายแล้ว แต่หน่วย ${zero.map(u => u.n).join(", ")} ยังไม่มีราคา ต้องกรอกเอง`);
      } else {
        zero.forEach(u => {
          let price = round2(s.cost * (u.r || 1) * (1 + markup));
          if (opt.roundPrice) price = Math.round(price);
          if (price > 0) item.units.push({ id: u.id, name: u.n, ratio: u.r || 1, oldPrice: u.p > 0 ? u.p : 0, price });
        });
      }
      if (item.cost != null || item.units.length) items.push(item);
    });
    return { items, skipped, stats: { skus: items.length, cost: items.filter(i => i.cost != null).length, price: items.reduce((n, i) => n + i.units.length, 0), skipped: skipped.length } };
  }

  // groups: [{ id, code, name }]; skus: [{ g }] -> group order A-Z / ก-ฮ and the group codes it will get
  function alphaPlan(groups, skus) {
    const col = new Intl.Collator("th", { numeric: true, sensitivity: "base" });
    const count = new Map(); (skus || []).forEach(s => count.set(s.g, (count.get(s.g) || 0) + 1));
    const sorted = (groups || []).slice().sort((a, b) =>
      col.compare(clean(a.name), clean(b.name)) || String(a.code || "").localeCompare(String(b.code || "")) || String(a.id).localeCompare(String(b.id)));
    const width = Math.max(4, String(sorted.length).length);
    const rows = sorted.map((g, i) => ({ id: g.id, name: clean(g.name), oldCode: g.code || "", newCode: "G" + String(i + 1).padStart(width, "0"), count: count.get(g.id) || 0 }));
    return { order: sorted.map(g => g.id), rows, changed: rows.filter(r => r.oldCode !== r.newCode).length };
  }

  root.POSProductHealth = Object.freeze({ planFill, alphaPlan, round2 });
})(window);
