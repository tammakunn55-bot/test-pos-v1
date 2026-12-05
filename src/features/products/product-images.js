/* Product images: match picture files to products by NAME and store them under an ASCII key.
   Supabase Storage rejects Thai characters in object names, so the object is always `p/<group id>.jpg`
   (stable even if the product is renamed or its code is renumbered); the Thai product name stays in the database (products.name)
   and is what files are matched against. Pure logic (no DOM, no network). */
(function (root) {
  "use strict";
  const PS = () => root.POSProductSearch;
  // letters + Thai vowel/tone marks + digits only: "ท่อ PVC (4 หุน)" -> "ท่อpvc4หุน"
  const key = value => PS().norm(String(value == null ? "" : value).normalize("NFKC")).replace(/[^\p{L}\p{M}\p{N}]/gu, "");
  // "ท่อ PVC 4 หุน (1).JPG" -> "ท่อ PVC 4 หุน" (browser duplicate suffix and extension removed)
  const stem = fileName => String(fileName == null ? "" : fileName).replace(/\.[^.]+$/, "").replace(/\s*\(\d+\)\s*$/, "").trim();
  const safe = value => String(value == null ? "" : value).replace(/[^A-Za-z0-9_-]/g, "_");

  // the only object name ever used for a group's picture: the group's internal id (ASCII, never changes).
  // The visible group code is NOT used because "re-run codes" renumbers it, which would make pictures swap owners.
  function storageKey(group) {
    return `p/${safe(group.id) || "unknown"}.jpg`;
  }
  // object path inside bucket from a public URL (query string removed, %xx decoded)
  function pathFromUrl(url, bucket = "product-images") {
    const text = String(url || ""), mark = `/${bucket}/`, at = text.indexOf(mark);
    if (at < 0) return "";
    try { return decodeURIComponent(text.slice(at + mark.length).split("?")[0]); } catch (_) { return text.slice(at + mark.length).split("?")[0]; }
  }
  const isUrl = value => /^https?:\/\//i.test(value || "");

  function buildIndex(groups, skus) {
    const add = (map, k, g) => { if (!k) return; if (!map.has(k)) map.set(k, new Map()); map.get(k).set(g.id, g); };
    const byGroupName = new Map(), byNameVariant = new Map(), byRef = new Map(), byCode = new Map(), list = [];
    const groupOf = new Map();
    (groups || []).forEach(g => {
      groupOf.set(g.id, g); list.push({ g, k: key(g.name) });
      add(byGroupName, key(g.name), g);
      if (g.code) byCode.set(String(g.code).toLowerCase(), g);
      const ref = g.image_url ? String(g.image_url).split("/").pop().split("?")[0].replace(/\.[^.]+$/, "") : "";
      if (ref && !isUrl(g.image_url)) add(byRef, key(ref), g);   // legacy: original file name saved before the picture was uploaded
    });
    const bySku = new Map();
    (skus || []).forEach(s => {
      const g = groupOf.get(s.g); if (!g) return;
      add(byNameVariant, key(`${s.name} ${s.v}`), g);
      if (s.code) bySku.set(String(s.code).toLowerCase(), g);
      if (s.bc) bySku.set(String(s.bc).toLowerCase(), g);
    });
    return { byGroupName, byNameVariant, byRef, byCode, bySku, list };
  }

  // -> { status: "ok" | "ambiguous" | "none", groups: [...], how }
  function match(fileName, index) {
    const raw = stem(fileName), k = key(raw), lower = raw.toLowerCase();
    if (!k) return { status: "none", groups: [], how: "" };
    const pick = (map, how) => { const hit = map.get(k); return hit && hit.size ? { status: "ok", groups: [...hit.values()], how } : null; };
    let r = pick(index.byNameVariant, "ชื่อ+ขนาด") || pick(index.byGroupName, "ชื่อสินค้า");
    if (r) return r;
    const direct = index.bySku.get(lower) || index.byCode.get(lower);
    if (direct) return { status: "ok", groups: [direct], how: "รหัส/บาร์โค้ด" };
    r = pick(index.byRef, "ชื่อรูปเดิมที่บันทึกไว้");
    if (r) return r;
    // the file name contains a product name ("ท่อ PVC สีฟ้า 4 หุน.jpg"): longest unique name wins
    const inside = index.list.filter(x => x.k.length >= 4 && k.includes(x.k));
    if (!inside.length) return { status: "none", groups: [], how: "" };
    const longest = Math.max(...inside.map(x => x.k.length)), best = inside.filter(x => x.k.length === longest);
    const names = new Set(best.map(x => x.k));
    if (names.size === 1) return { status: "ok", groups: best.map(x => x.g), how: "ชื่อสินค้าอยู่ในชื่อไฟล์" };
    return { status: "ambiguous", groups: best.map(x => x.g), how: "" };
  }

  // groups whose stored picture is not yet at its ASCII key -> [{ group, from, to }]
  function planRename(groups) {
    return (groups || []).filter(g => isUrl(g.image_url)).map(g => ({ group: g, from: pathFromUrl(g.image_url), to: storageKey(g) }))
      .filter(x => x.from !== x.to);
  }

  root.POSProductImages = Object.freeze({ key, stem, storageKey, pathFromUrl, buildIndex, match, planRename, isUrl });
})(window);
