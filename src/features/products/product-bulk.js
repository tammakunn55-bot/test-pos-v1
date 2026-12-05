/* Pure planning logic for bulk product edits (no DOM, no network).
   Every plan is previewed in the UI before anything is written. */
(function (root) {
  "use strict";
  const num = value => { const n = Number(String(value == null ? "" : value).replace(/,/g, "").trim()); return String(value == null ? "" : value).trim() === "" ? NaN : n; };
  const round = (value, places = 2) => { const k = 10 ** places; return Math.round((value + Number.EPSILON) * k) / k; };

  // "4 หุน, 6 หุน\n1 นิ้ว" -> ["4 หุน", "6 หุน", "1 นิ้ว"] (trimmed, de-duplicated, order kept)
  function parseSizes(text) {
    const seen = new Set(), out = [];
    String(text || "").split(/[\n\r,;\t]+/).forEach(part => {
      const value = part.replace(/\s+/g, " ").trim(), key = value.toLowerCase();
      if (value && !seen.has(key)) { seen.add(key); out.push(value); }
    });
    return out;
  }

  // step 0/undefined: plain 2-decimal rounding; otherwise round UP to the next multiple of step (e.g. 0.5, 1, 5, 10 baht)
  function roundPrice(value, step) {
    if (!Number.isFinite(value)) return NaN;
    if (!step) return round(value, 2);
    return round(Math.ceil(value / step - 1e-9) * step, 2);
  }

  // ratio = base units per ONE of the new unit. kind "split": 1 base = n sub-units. kind "pack": 1 new unit = n base units.
  function ratioFromInput(kind, n) {
    const value = num(n);
    if (!(value > 0)) return { error: "ใส่จำนวนที่มากกว่า 0" };
    const ratio = kind === "split" ? round(1 / value, 6) : round(value, 6);
    const exact = kind === "split" ? Math.abs(ratio * value - 1) < 1e-9 : true;
    return { ratio, exact };
  }

  function unitPrice({ basePrice, ratio, markupPct, step, fixed }) {
    if (Number.isFinite(fixed) && fixed >= 0) return roundPrice(fixed, 0);
    if (!(basePrice > 0) || !(ratio > 0)) return NaN;
    return roundPrice(basePrice * ratio * (1 + (Number.isFinite(markupPct) ? markupPct : 0) / 100), step);
  }

  const baseUnit = sku => (sku.units || []).find(unit => unit.r === 1) || (sku.units || [])[0] || null;
  const FIELDS = Object.freeze({
    stock: { label: "ยอดคงเหลือ (นับจริง)", get: sku => sku.stock },
    min: { label: "สต็อกขั้นต่ำ", get: sku => sku.min },
    cost: { label: "ต้นทุน", get: sku => sku.cost },
    price: { label: "ราคาขาย (หน่วยฐาน)", get: sku => (baseUnit(sku) || {}).p }
  });

  function applyOp(current, mode, value) {
    const v = num(value), c = Number.isFinite(current) ? current : 0;
    if (!Number.isFinite(v)) return { error: "ใส่ตัวเลข" };
    let result;
    if (mode === "set") result = v; else if (mode === "add") result = c + v; else if (mode === "sub") result = c - v;
    else if (mode === "pct") result = c * (1 + v / 100); else return { error: "ไม่รู้จักวิธีคำนวณ" };
    return { value: round(result, 2) };
  }

  // -> { changes:[{id, code, before, after}], same, invalid:[{id, code, reason}] }
  function planSet(skus, { field, mode, value }) {
    const def = FIELDS[field], plan = { changes: [], same: 0, invalid: [] };
    if (!def) return { ...plan, error: "ไม่รู้จักช่องที่จะแก้" };
    if (!Number.isFinite(num(value))) return { ...plan, error: "ใส่ตัวเลข" };
    (skus || []).forEach(sku => {
      const before = def.get(sku);
      if (field === "price" && !baseUnit(sku)) return plan.invalid.push({ id: sku.id, code: sku.code, reason: "ไม่มีหน่วยขาย" });
      const result = applyOp(before, mode, value);
      if (result.error) return plan.invalid.push({ id: sku.id, code: sku.code, reason: result.error });
      if (result.value < 0) return plan.invalid.push({ id: sku.id, code: sku.code, reason: "ผลลัพธ์ติดลบ" });
      if (Math.abs(result.value - (Number.isFinite(before) ? before : 0)) < 1e-9) return void (plan.same += 1);
      plan.changes.push({ id: sku.id, code: sku.code, before: Number.isFinite(before) ? before : 0, after: result.value, unitId: field === "price" ? baseUnit(sku).id : undefined });
    });
    return plan;
  }

  // -> { adds:[{id, code, basePrice, price}], skipped:[{id, code, reason}] }
  function planUnits(skus, { name, ratio, markupPct, step, fixed }) {
    const plan = { adds: [], skipped: [] }, clean = String(name || "").replace(/\s+/g, " ").trim();
    if (!clean) return { ...plan, error: "ใส่ชื่อหน่วย" };
    if (!(ratio > 0)) return { ...plan, error: "อัตราส่วนต้องมากกว่า 0" };
    (skus || []).forEach(sku => {
      const units = sku.units || [], base = baseUnit(sku);
      if (units.some(unit => String(unit.n).trim().toLowerCase() === clean.toLowerCase())) return plan.skipped.push({ id: sku.id, code: sku.code, reason: "มีหน่วยชื่อนี้แล้ว" });
      if (units.some(unit => Math.abs(unit.r - ratio) < 1e-9)) return plan.skipped.push({ id: sku.id, code: sku.code, reason: "มีหน่วยอัตราส่วนนี้แล้ว" });
      const basePrice = base ? base.p : NaN, price = unitPrice({ basePrice, ratio, markupPct, step, fixed });
      if (!Number.isFinite(price)) return plan.skipped.push({ id: sku.id, code: sku.code, reason: "ไม่มีราคาหน่วยฐานให้คำนวณ" });
      plan.adds.push({ id: sku.id, code: sku.code, basePrice, price, name: clean, ratio });
    });
    return plan;
  }

  // rows for "add sizes to a group": marks sizes that already exist in the group (compared ignoring case/extra spaces)
  function planVariants(existingVariants, sizes) {
    const have = new Set((existingVariants || []).map(v => String(v || "").replace(/\s+/g, " ").trim().toLowerCase()));
    return (sizes || []).map(variant => ({ variant, duplicate: have.has(variant.replace(/\s+/g, " ").trim().toLowerCase()) }));
  }

  // one edited grid row vs the original SKU -> only what changed (+ validation errors)
  function rowDiff(sku, edit) {
    const out = { sku: {}, price: null, priceUnitId: null, counted: null, errors: [] };
    const variant = String(edit.variant == null ? "" : edit.variant).replace(/\s+/g, " ").trim();
    if (variant !== (sku.v || "")) out.sku.variant = variant;
    const barcode = String(edit.barcode == null ? "" : edit.barcode).trim();
    if (barcode !== (sku.bc || "")) out.sku.barcode = barcode || null;
    const field = (key, label, current, apply) => {
      const raw = edit[key];
      if (raw === undefined || String(raw).trim() === "") return;
      const value = num(raw);
      if (!(value >= 0)) return void out.errors.push(`${label} ต้องเป็นตัวเลขที่ไม่ติดลบ`);
      if (Math.abs(value - (Number.isFinite(current) ? current : 0)) > 1e-9) apply(round(value, 4));
    };
    field("cost", "ต้นทุน", sku.cost, value => { out.sku.cost = value; });
    field("min", "ขั้นต่ำ", sku.min, value => { out.sku.min_stock = value; });
    field("price", "ราคาขาย", (baseUnit(sku) || {}).p, value => { if (baseUnit(sku)) { out.price = value; out.priceUnitId = baseUnit(sku).id; } else out.errors.push("ไม่มีหน่วยขายให้ตั้งราคา"); });
    field("counted", "ยอดนับจริง", sku.stock, value => { out.counted = value; });
    const changed = Object.keys(out.sku).length > 0 || out.price !== null || out.counted !== null;
    return { ...out, changed };
  }

  root.POSProductBulk = Object.freeze({ parseSizes, roundPrice, ratioFromInput, unitPrice, applyOp, planSet, planUnits, planVariants, rowDiff, FIELDS, baseUnit });
})(window);
