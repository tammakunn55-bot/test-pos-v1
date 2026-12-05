/* Product search: normalization, ranking, Thai plumbing-size aliases and natural size sorting.
   Pure functions (no DOM). Used by the sales screen and the product table so both find things the same way. */
(function (root) {
  "use strict";
  const THAI_DIGITS = "๐๑๒๓๔๕๖๗๘๙";
  // lower-case, Thai digits -> 0-9, unify sara-am / double-เ typing variants, drop quotes and invisible characters
  function norm(value) {
    return String(value == null ? "" : value).toLowerCase()
      .replace(/[๐-๙]/g, d => String(THAI_DIGITS.indexOf(d)))
      .replace(/\u0e4d\u0e32/g, "\u0e33").replace(/\u0e40\u0e40/g, "\u0e41")
      .replace(/[\u200b-\u200d\u2060\ufeff]/g, "").replace(/[\u00a0\t\r\n]+/g, " ")
      .replace(/["'“”‘’″′`]/g, "").replace(/\s+/g, " ").trim();
  }
  const words = query => norm(query).replace(/(\d)\s+(หุน|นิ้ว)/g, "$1$2").split(" ").filter(Boolean);   // "4 หุน" is one size, not "4" + "หุน"

  // "5*ท่อ" / "5×8850001" -> quantity 5 and text "ท่อ" (only * and ×: "2x4" is a lumber size, not a quantity)
  function parseQuery(raw) {
    const text = String(raw == null ? "" : raw), m = /^\s*(\d+(?:\.\d+)?)\s*[*×]\s*(.*)$/.exec(text);
    const qty = m ? Number(m[1]) : 1, rest = m ? m[2] : text;
    return { qty: qty > 0 ? qty : 1, text: rest.trim(), words: words(rest) };
  }

  // Thai hardware sizes: 1 หุน = 1/8 inch, so "4 หุน" = 1/2", "6 หุน" = 3/4", "8 หุน" = 1"
  function sizeAliases(rawText) {
    const text = norm(String(rawText == null ? "" : rawText).toLowerCase().replace(/["″”“]/g, "นิ้ว")), out = new Set();
    let m; const hun = /(\d+)\s*หุน/g;
    while ((m = hun.exec(text))) {
      const n = Number(m[1]); if (n < 1 || n > 8) continue;
      const frac = n === 8 ? "1" : n % 4 === 0 ? `${n / 4}/2` : n % 2 === 0 ? `${n / 2}/4` : `${n}/8`;
      out.add(frac); out.add(frac + "นิ้ว");
    }
    const frac = /(^|[^\d\/\-.])(\d)\/(\d)(?![\d\/])/g;
    while ((m = frac.exec(text))) {
      const k = (8 * Number(m[2])) / Number(m[3]);
      if (Number.isInteger(k) && k >= 1 && k <= 7) { out.add(`${k} หุน`); out.add(`${k}หุน`); }
    }
    if (/(^|[^\d\/\-.])1\s*นิ้ว/.test(text)) { out.add("8 หุน"); out.add("8หุน"); }
    return [...out];
  }

  // numeric size used for natural ordering: 1/2 < 3/4 < 1 < 1-1/4 < 2 ; "6 หุน" = 0.75
  function sizeKey(variant) {
    const text = norm(String(variant == null ? "" : variant)); let m;
    if ((m = /(\d+)\s*-\s*(\d+)\/(\d+)/.exec(text))) return Number(m[1]) + Number(m[2]) / Number(m[3]);
    if ((m = /(\d+(?:\.\d+)?)\s*หุน/.exec(text))) return Number(m[1]) / 8;
    if ((m = /(\d+)\/(\d+)/.exec(text))) return Number(m[1]) / Number(m[2]);
    if ((m = /(\d+(?:\.\d+)?)/.exec(text))) return Number(m[1]);
    return Infinity;
  }
  const cmp = (a, b) => (a < b ? -1 : a > b ? 1 : 0);
  function sizeCompare(a, b) {
    const ka = sizeKey(a), kb = sizeKey(b);
    if (ka !== kb) return ka === Infinity ? 1 : kb === Infinity ? -1 : ka - kb;
    return String(a || "").localeCompare(String(b || ""), "th");
  }
  const compare = (a, b) => String(a.name || "").localeCompare(String(b.name || ""), "th") || sizeCompare(a.v, b.v) || cmp(a.code, b.code);

  // search text for one SKU: code, group code, name, size, barcodes (incl. unit barcodes), unit names, image key, size aliases
  function haystack(sku) {
    const name = norm(sku.name), variant = norm(sku.v), code = norm(sku.code), gcode = norm(sku.gcode);
    const bcs = [sku.bc, ...(sku.units || []).map(unit => unit.bc)].map(x => String(x || "").trim().toLowerCase()).filter(Boolean);
    const units = (sku.units || []).map(unit => norm(unit.n)).join(" ");
    const t = [code, gcode, name, variant, bcs.join(" "), norm(sku.imgKey), units, sizeAliases(`${sku.name} ${sku.v}`).join(" ")].filter(Boolean).join(" ");
    const aliases = sizeAliases(`${sku.name} ${sku.v}`), sizes = new Set([...aliases, ...aliases.map(a => a.replace(/\s+/g, "")), variant.replace(/\s+/g, "")].filter(Boolean));
    return { t, tc: t.replace(/\s+/g, ""), ix: { code, gcode, name, variant, bcs, sizes, nameTokens: name.split(" "), variantTokens: variant.split(" ") } };
  }
  const matches = (sku, ws) => ws.every(w => sku.t.includes(w) || (sku.tc && sku.tc.includes(w)));

  function score(sku, ws) {
    const ix = sku.ix; if (!ix) return 0;
    let total = 0, inName = 0;
    for (const w of ws) {
      let best = 0;
      if (w === ix.code || w === ix.gcode || ix.bcs.includes(w)) best = 1000;
      else if (ix.code.startsWith(w)) best = 400;
      else if (w.length >= 4 && ix.bcs.some(b => b.endsWith(w) || b.startsWith(w))) best = 350;
      else if (ix.sizes.has(w)) best = 280;                                   // exact size: "4หุน" / "1/2" / "3/4นิ้ว"
      else if (ix.nameTokens.some(t => t.startsWith(w))) best = ix.name.startsWith(w) ? 300 : 260;
      else if (ix.variantTokens.some(t => t.startsWith(w))) best = 240;
      else if (ix.name.includes(w)) best = 150;
      else if (ix.variant.includes(w)) best = 140;
      else if (ix.code.includes(w)) best = 100;
      else if (sku.t.includes(w)) best = 60;
      else if (sku.tc && sku.tc.includes(w)) best = 30;
      if (best >= 140 && best < 1000) inName += 1;
      total += best;
    }
    if (ws.length > 1 && inName === ws.length) total += 40;
    return total - ix.name.length * 0.05;
  }
  // filter + rank (best first, natural size order on ties)
  function search(list, ws) {
    if (!ws.length) return list;
    return list.filter(sku => matches(sku, ws)).map(sku => ({ sku, s: score(sku, ws) }))
      .sort((a, b) => b.s - a.s || compare(a.sku, b.sku)).map(item => item.sku);
  }
  const rank = (list, ws) => (ws.length ? list.map(sku => ({ sku, s: score(sku, ws) })).sort((a, b) => b.s - a.s || compare(a.sku, b.sku)).map(i => i.sku) : list);

  // wrap matched words in <mark>; `esc` escapes the surrounding text (HTML-safe)
  function highlight(text, ws, esc) {
    const source = String(text == null ? "" : text);
    const parts = [...new Set((ws || []).filter(Boolean))].sort((a, b) => b.length - a.length).map(w => w.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"));
    if (!parts.length) return esc(source);
    const re = new RegExp(`(${parts.join("|")})`, "gi");
    return source.split(re).map((piece, i) => (i % 2 ? `<mark>${esc(piece)}</mark>` : esc(piece))).join("");
  }

  // cards for the sales screen: one card per product group, its sizes in natural order, groups in order of best hit
  function groupHits(list) {
    const byId = new Map(), order = [];
    (list || []).forEach(sku => {
      let group = byId.get(sku.g);
      if (!group) { group = { id: sku.g, name: sku.name, img: sku.img, items: [] }; byId.set(sku.g, group); order.push(group); }
      group.items.push(sku);
    });
    order.forEach(group => group.items.sort((a, b) => sizeCompare(a.v, b.v) || cmp(a.code, b.code)));
    return order;
  }

  root.POSProductSearch = Object.freeze({ groupHits, norm, words, parseQuery, sizeAliases, sizeKey, sizeCompare, compare, haystack, matches, score, search, rank, highlight });
})(window);
