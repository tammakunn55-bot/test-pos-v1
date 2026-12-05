/* Product data audit: finds records that need checking (pure logic, no DOM or network).
   UI wiring lives in app.js; every finding is fixed through the normal product editor. */
(function (root) {
  "use strict";
  // level: error = sales/stock may go wrong, warn = probably wrong, info = worth a look
  const TYPES = Object.freeze({
    NO_NAME: { label: "ไม่มีชื่อสินค้า", level: "error", hint: "ชื่อกลุ่มว่าง ค้นหาและออกบิลไม่ได้ชัดเจน" },
    NO_UNIT: { label: "ไม่มีหน่วยขาย", level: "error", hint: "ไม่ขึ้นในหน้าขาย ต้องเพิ่มหน่วยขายและราคา" },
    NO_PRICE: { label: "ราคาขายเป็น 0", level: "error", hint: "มีหน่วยขายที่ราคา 0 หรือไม่ได้ตั้งราคา" },
    NEG_STOCK: { label: "สต็อกติดลบ", level: "error", hint: "ตรวจการนับสต็อกหรือการรับสินค้า แล้วปรับสต็อก" },
    DUP_BARCODE: { label: "บาร์โค้ดซ้ำกัน", level: "error", hint: "บาร์โค้ดเดียวกันอยู่ในหลายสินค้า สแกนแล้วได้ตัวที่ไม่ถูกต้อง" },
    LOSS_PRICE: { label: "ราคาขายต่ำกว่าต้นทุน", level: "warn", hint: "ขายแล้วขาดทุน ตรวจต้นทุนหรือราคา" },
    BAD_BARCODE: { label: "บาร์โค้ดผิดรูปแบบ", level: "warn", hint: "เลข EAN-13/EAN-8 ไม่ผ่านการตรวจเลขตรวจสอบ หรือมีช่องว่าง/อักขระแปลก" },
    DUP_NAME: { label: "ชื่อ + ยี่ห้อ/ขนาด ซ้ำ", level: "warn", hint: "อาจเป็นสินค้าซ้ำ ตรวจแล้วลบหรือรวมกลุ่ม" },
    NAME_HAS_VARIANT: { label: "ชื่อกลุ่มมีขนาด/ยี่ห้อต่อท้าย", level: "warn", hint: "ชื่อลงท้ายด้วยขนาด/ยี่ห้อที่อยู่ในช่องขนาดแล้ว ควรตัดออกจากชื่อกลุ่มและรวมเป็นกลุ่มเดียว (ปุ่มจัดกลุ่มตามชื่อ)" },
    IMP_JUNK: { label: "รายการนำเข้าขยะ (IMP)", level: "warn", hint: "สินค้า IMPxxxx จากการนำเข้า ลบด้วยปุ่มล้างสินค้าซ้ำ" },
    NAME_SPACE: { label: "ช่องว่างเกิน/อักขระซ่อน", level: "warn", hint: "ช่องว่างหน้า-หลัง ซ้อนกัน หรืออักขระมองไม่เห็นในชื่อ/ยี่ห้อ แก้อัตโนมัติได้" },
    NO_COST: { label: "ไม่มีต้นทุน", level: "info", hint: "ต้นทุน 0 รายงานกำไรจะไม่ถูกต้อง" },
    NO_CATEGORY: { label: "ไม่มีหมวดหมู่", level: "info", hint: "กลุ่มนี้ยังไม่อยู่ในหมวดหมู่ใด" }
  });
  const ORDER = Object.freeze(Object.keys(TYPES));

  // Collapse every kind of whitespace (incl. NBSP and zero-width characters) and trim.
  const normalizeText = value => String(value == null ? "" : value).replace(/[\u00a0\u200b-\u200d\u2060\ufeff]/g, " ").replace(/\s+/g, " ").trim();
  const hasOddSpace = value => { const text = String(value == null ? "" : value); return text !== "" && text !== normalizeText(text); };

  // true / false for checkable EAN-13 / EAN-8, null when the format has no check digit to verify
  function eanValid(code) {
    const digits = String(code || "");
    if (!/^\d+$/.test(digits) || (digits.length !== 13 && digits.length !== 8)) return null;
    const body = digits.slice(0, -1).split("").map(Number);
    const sum = body.reduce((total, digit, index) => total + digit * (((body.length - index) % 2) ? 3 : 1), 0);
    return (10 - (sum % 10)) % 10 === Number(digits.slice(-1));
  }

  function analyze({ skus, productCategories, categoryCount }) {
    const all = skus || [], isLive = sku => sku.active !== false, list = all.filter(isLive);   // archived items are kept for history only
    const barcodeOwners = new Map();
    const barcodesOf = sku => [sku.bc, ...(sku.units || []).map(unit => unit.bc)].map(value => String(value || "").trim()).filter(Boolean);
    list.forEach(sku => new Set(barcodesOf(sku)).forEach(code => {
      if (!barcodeOwners.has(code)) barcodeOwners.set(code, new Set());
      barcodeOwners.get(code).add(sku.id);
    }));
    const byId = new Map(), counts = Object.fromEntries(ORDER.map(type => [type, 0]));
    let flagged = 0;
    list.forEach(sku => {
      const found = [], units = sku.units || [];
      if (!normalizeText(sku.name)) found.push("NO_NAME");
      if (!units.length) found.push("NO_UNIT");
      else if (units.some(unit => !(unit.p > 0))) found.push("NO_PRICE");
      if (sku.stock < 0) found.push("NEG_STOCK");
      const codes = barcodesOf(sku);
      if (codes.some(code => barcodeOwners.get(code).size > 1)) found.push("DUP_BARCODE");
      if (sku.cost > 0 && units.some(unit => unit.p > 0 && unit.p + 1e-9 < sku.cost * (unit.r || 1))) found.push("LOSS_PRICE");
      if (codes.some(code => eanValid(code) === false || /\s/.test(code))) found.push("BAD_BARCODE");
      if (sku.isDup) found.push("DUP_NAME");
      if (root.POSProductRegroup && root.POSProductRegroup.stripVariant(sku.name, sku.v)) found.push("NAME_HAS_VARIANT");
      if (sku.isImp) found.push("IMP_JUNK");
      if (hasOddSpace(sku.name) || hasOddSpace(sku.v)) found.push("NAME_SPACE");
      if (!(sku.cost > 0)) found.push("NO_COST");
      if (categoryCount > 0 && !((productCategories && productCategories.get(sku.g)) || { size: 0 }).size) found.push("NO_CATEGORY");
      found.sort((a, b) => ORDER.indexOf(a) - ORDER.indexOf(b));
      byId.set(sku.id, found);
      found.forEach(type => { counts[type] += 1; });
      if (found.some(type => TYPES[type].level !== "info")) flagged += 1;
    });
    const errors = ORDER.filter(type => TYPES[type].level === "error").reduce((total, type) => total + counts[type], 0);
    all.forEach(sku => { if (!byId.has(sku.id)) byId.set(sku.id, []); });
    return { byId, counts, flagged, errors, total: all.length };
  }

  // Safe automatic fix: only whitespace. Group names are changed once per group; empty results are skipped.
  function spaceFixes(skus) {
    const groups = new Map(), variants = [];
    (skus || []).forEach(sku => {
      const name = normalizeText(sku.name);
      if (name && name !== sku.name && !groups.has(sku.g)) groups.set(sku.g, name);
      const variant = normalizeText(sku.v);
      if (variant !== (sku.v || "") && (sku.v || "") !== "") variants.push({ id: sku.id, variant });
    });
    return { groups: [...groups].map(([id, name]) => ({ id, name })), variants };
  }

  root.POSProductAudit = Object.freeze({ TYPES, ORDER, analyze, spaceFixes, normalizeText, eanValid });
})(window);
