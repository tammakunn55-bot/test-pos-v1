/* Regroup products by NAME: "ท่อ PVC 4 หุน" (size column "4 หุน") and "ท่อ PVC 6 หุน" (size column "6 หุน")
   become two sizes of ONE group named "ท่อ PVC". The size/brand column is the authority: the group name is the
   product name with that column's text removed from the end. Pure logic (no DOM, no network). */
(function (root) {
  "use strict";
  const clean = v => String(v == null ? "" : v).normalize("NFKC").replace(/[\u00a0\u200b-\u200d\u2060\ufeff]/g, " ").replace(/\s+/g, " ").trim();
  const TAIL = /[\s\-–—_/,:;|(\[]+$/;           // separators left dangling after the cut
  const key = v => clean(v).toLowerCase();

  // name with the variant text removed from its END, or null when the name does not end with the variant
  function stripVariant(name, variant) {
    const n = clean(name), v = clean(variant);
    if (!n || !v) return null;
    const ln = n.toLowerCase(), lv = v.toLowerCase();
    for (const [open, close] of [["", ""], ["(", ")"], ["[", "]"]]) {
      const tail = open + lv + close;
      if (!ln.endsWith(tail)) continue;
      const head = n.slice(0, n.length - tail.length);
      // do not cut inside a word/number: "สกรู M4" must not lose "4"
      if (head && /[A-Za-z0-9]$/.test(head) && /^[A-Za-z0-9]/.test(open ? open : lv)) continue;
      const base = head.replace(TAIL, "").trim();
      return base ? base : null;
    }
    return null;
  }

  // sku: { id, g (group id), name (group name), v (size/brand column), code, active }
  // groups: Map(groupId -> { id, code, name, image_url })
  function plan(skus, groups) {
    const list = skus || [], byGroup = new Map();
    list.forEach(s => { if (!byGroup.has(s.g)) byGroup.set(s.g, []); byGroup.get(s.g).push(s); });
    const baseOf = new Map();                                    // sku id -> base name
    list.forEach(s => baseOf.set(s.id, stripVariant(s.name, s.v) || clean(s.name)));

    const conflicts = [], skip = new Set();                      // groups whose SKUs disagree about the base name
    byGroup.forEach((members, gid) => {
      const bases = new Set(members.map(s => key(baseOf.get(s.id))));
      if (bases.size > 1) {
        skip.add(gid);
        conflicts.push({ groupId: gid, name: clean(members[0].name), reason: `ในกลุ่มเดียวกันมีขนาดที่ชื่อลงท้ายไม่ตรงกัน (${[...bases].slice(0, 3).join(" / ")}) ตรวจเอง` });
      }
    });

    const buckets = new Map();                                   // base key -> { name, skus }
    list.forEach(s => {
      if (skip.has(s.g) || !clean(s.name)) return;
      const k = key(baseOf.get(s.id)); if (!k) return;
      if (!buckets.has(k)) buckets.set(k, { name: baseOf.get(s.id), skus: [] });
      buckets.get(k).skus.push(s);
    });

    const items = [];
    buckets.forEach(b => {
      const gids = [...new Set(b.skus.map(s => s.g))];
      const exact = b.skus.find(s => clean(s.name) === b.name);   // someone already carries the clean name: keep its casing
      const name = exact ? clean(exact.name) : b.name;
      if (gids.length === 1 && clean((groups.get(gids[0]) || {}).name || b.skus[0].name) === name) return;   // already correct
      const size = gid => (byGroup.get(gid) || []).length, has = gid => !!((groups.get(gid) || {}).image_url);
      const rank = gid => [clean((groups.get(gid) || {}).name) === name ? 1 : 0, size(gid), has(gid) ? 1 : 0];
      const target = gids.slice().sort((a, c) => { const x = rank(a), y = rank(c); for (let i = 0; i < 3; i++) if (x[i] !== y[i]) return y[i] - x[i]; return String((groups.get(a) || {}).code).localeCompare(String((groups.get(c) || {}).code)); })[0];
      items.push({
        target, name, from: gids.filter(g => g !== target),
        ids: b.skus.filter(s => s.g !== target).map(s => s.id),
        rename: clean((groups.get(target) || {}).name) !== name,
        count: b.skus.length, sample: b.skus.slice(0, 4).map(s => `${clean(s.name)}${s.v ? " | " + clean(s.v) : ""}`)
      });
    });
    items.sort((a, b) => a.name.localeCompare(b.name, "th"));
    const stats = { items: items.length, renamed: items.filter(i => i.rename).length, moved: items.reduce((n, i) => n + i.ids.length, 0), groupsRemoved: items.reduce((n, i) => n + i.from.length, 0), conflicts: conflicts.length };
    return { items, conflicts, stats };
  }

  root.POSProductRegroup = Object.freeze({ stripVariant, plan, clean });
})(window);
