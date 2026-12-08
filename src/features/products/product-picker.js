/* Shared product picker: ONE searchable, filterable, virtual-scrolled product table for every screen that
   needs to "choose a product" (receiving, purchase orders, and later sales / returns / transfers).

   Screens never build their own list. They mount this component and pass:
     getData()  -> { skus, categories, productCategories, barcodes }   (read live, so catalog reloads just work)
     onPick(sku, unit)                                                   (what happens when a row is chosen)
     value: "cost" | "price"                                             (which number to show beside stock)
     getAdded(sku) -> number                                             (optional: qty already in the current document)
   Filtering/sorting reuses POSInventoryCore + POSProductSearch, so the rules are identical to the product table. */
(function (root) {
  "use strict";
  const CHIPS = Object.freeze([
    { id: "", label: "ทั้งหมด" },
    { id: "need", label: "หมด / ใกล้หมด", warn: true },
    { id: "out", label: "หมด", warn: true },
    { id: "low", label: "ใกล้หมด", warn: true },
    { id: "neg", label: "ติดลบ", warn: true },
    { id: "has", label: "มีสต็อก" }
  ]);
  const SORTS = Object.freeze({
    relevance: "เรียงตามความเกี่ยวข้อง", name: "ชื่อ ก-ฮ", "stock-asc": "สต็อกน้อย → มาก", "stock-desc": "สต็อกมาก → น้อย",
    "short-desc": "ขาดมากสุดก่อน (ต่ำกว่าขั้นต่ำ)"
  });
  const ROW_H = 52;

  function create(deps) {
    const { $, esc, nf, fmt, thumb, getData, onPick, id, value = "cost", placeholder = "ค้นหาสินค้า (ชื่อ รหัส บาร์โค้ด)", getAdded, height = 320 } = deps;
    const PS = root.POSProductSearch, IC = root.POSInventoryCore;
    const host = $(deps.mount);
    if (!host) throw new Error("product picker: mount point not found " + deps.mount);
    const st = { q: "", cat: "", stock: "", sort: "relevance", rows: [], words: [], timer: null };

    host.classList.add("pk");
    host.innerHTML = `<input class="big pk-q" id="${id}-q" type="search" autocomplete="off" placeholder="${esc(placeholder)}" aria-label="ค้นหาสินค้า" enterkeyhint="search">
      <div class="pk-tools"><select class="pk-cat" aria-label="หมวดหมู่"></select><select class="pk-sort" aria-label="เรียงสินค้า">${Object.entries(SORTS).map(([k, v]) => `<option value="${k}">${v}</option>`).join("")}</select><button type="button" class="pk-clr" style="display:none">ล้างตัวกรอง</button></div>
      <div class="pk-chips" role="group" aria-label="กรองตามสต็อก"></div>
      <div class="pk-wrap" style="height:${height}px"><div class="pk-vp" tabindex="-1"><div class="pk-sp"></div><div class="pk-win" role="listbox" aria-label="รายการสินค้า"></div></div></div>
      <div class="pk-cnt" role="status"></div>`;
    const q = host.querySelector(".pk-q"), cat = host.querySelector(".pk-cat"), sort = host.querySelector(".pk-sort"), clr = host.querySelector(".pk-clr"),
      chips = host.querySelector(".pk-chips"), vp = host.querySelector(".pk-vp"), sp = host.querySelector(".pk-sp"), win = host.querySelector(".pk-win"), cnt = host.querySelector(".pk-cnt");
    vp.style.setProperty("--pk-rh", ROW_H + "px");

    const data = () => getData() || {};
    const live = () => (data().skus || []).filter(s => s.active !== false && s.units && s.units.length);

    function fillCategories() {
      const d = data(), keep = st.cat;
      const cats = d.categories || [];
      cat.innerHTML = '<option value="">ทุกหมวดหมู่</option>' + cats.filter(c => !c.parent_id).map(c => `<option value="${esc(c.id)}">${esc(c.name)}</option>${cats.filter(x => x.parent_id === c.id).map(x => `<option value="${esc(x.id)}">　↳ ${esc(x.name)}</option>`).join("")}`).join("");
      cat.value = [...cat.options].some(o => o.value === keep) ? keep : ""; st.cat = cat.value;
    }
    function paintChips(list) {
      const counts = Object.fromEntries(CHIPS.map(c => [c.id, 0]));
      list.forEach(s => CHIPS.forEach(c => { if (!c.id || IC.stockMatch(c.id, s)) counts[c.id] += 1; }));
      chips.innerHTML = CHIPS.map(c => `<button type="button" data-s="${c.id}" class="${st.stock === c.id ? "on" : ""}${c.warn && counts[c.id] ? " warn" : ""}" aria-pressed="${st.stock === c.id}">${c.label} <b>${nf(counts[c.id])}</b></button>`).join("");
    }
    function apply(keepScroll) {
      const d = data(), list = live();
      st.words = PS.words(q.value);
      const selected = (d.categories || []).find(c => c.id === st.cat);
      const category = selected && !selected.parent_id ? new Set([selected.id, ...(d.categories || []).filter(c => c.parent_id === selected.id).map(c => c.id)]) : st.cat;
      let rows = IC.filterSkus({ skus: list, words: st.words, group: "", category, imageMode: "", productCategories: d.productCategories || new Map(), stockMode: st.stock });
      if (st.words.length && st.sort === "relevance") rows = PS.rank(rows, st.words);
      else if (st.sort === "name") rows = rows.slice().sort((a, b) => PS.compare(a, b));
      else if (st.sort === "stock-asc") rows = rows.slice().sort((a, b) => a.stock - b.stock || PS.compare(a, b));
      else if (st.sort === "stock-desc") rows = rows.slice().sort((a, b) => b.stock - a.stock || PS.compare(a, b));
      else if (st.sort === "short-desc") rows = rows.slice().sort((a, b) => (b.min - b.stock) - (a.min - a.stock) || PS.compare(a, b));
      st.rows = rows;
      const filtered = !!(q.value.trim() || st.cat || st.stock || st.sort !== "relevance");
      clr.style.display = filtered ? "" : "none";
      paintChips(list);
      if (!keepScroll) vp.scrollTop = 0;
      paint(list.length);
    }
    function row(s) {
      const stt = IC.stockState(s), u = s.units[0], added = getAdded ? getAdded(s) : 0;
      const shown = value === "price" ? (u ? u.p : 0) : (s.cost * (u ? u.r : 1));
      const hl = t => PS.highlight(t, st.words, esc);
      return `<div class="pk-row${added ? " in" : ""}" data-id="${esc(s.id)}" role="option" tabindex="-1">
        <span class="pk-th">${thumb ? thumb(s) : ""}</span>
        <span class="pk-nm"><b title="${esc(s.name)}">${hl(s.name)}</b><small>${hl(s.code)}${s.v ? " · " + hl(s.v) : ""}</small></span>
        <span class="pk-st"><b class="${stt && stt.k !== "low" ? "low" : ""}">${nf(s.stock)}</b>${stt ? `<span class="tag st-${stt.k}">${stt.t}</span>` : `<small>${esc(s.unit)}</small>`}</span>
        <span class="pk-v"><b>${fmt(shown)}</b><small>${value === "price" ? "ราคา" : "ทุน"}/${esc(u ? u.n : s.unit)}</small></span>
        <span class="pk-add">${added ? `<span class="pk-in" title="อยู่ในรายการแล้ว">✓ ${nf(added)}</span>` : ""}<button type="button" class="pri" data-add="${esc(s.id)}" aria-label="เพิ่ม ${esc(s.name)}">+</button></span></div>`;
    }
    function paint(total) {
      const rows = st.rows, a = Math.max(0, Math.floor(vp.scrollTop / ROW_H) - 4), b = Math.min(rows.length, Math.ceil((vp.scrollTop + vp.clientHeight) / ROW_H) + 4);
      sp.style.height = rows.length * ROW_H + "px"; win.style.transform = `translateY(${a * ROW_H}px)`;
      win.innerHTML = rows.slice(a, b).map(row).join("") || `<div class="empty">${(total ?? live().length) ? "ไม่พบสินค้า ลองคำสั้นลง หรือกด “ล้างตัวกรอง”" : "ยังไม่มีสินค้า"}</div>`;
      cnt.textContent = `แสดง ${nf(rows.length)} จาก ${nf(total ?? live().length)} รายการ · แตะแถวหรือ + เพื่อเพิ่ม · Enter = เพิ่มรายการแรก / สแกนบาร์โค้ด`;
    }
    function pick(s, u) { if (s) { onPick(s, u || s.units[0]); paint(); } }
    const byId = sid => st.rows.find(s => s.id === sid);

    q.addEventListener("input", () => { clearTimeout(st.timer); st.timer = setTimeout(() => apply(), 120); });
    q.addEventListener("keydown", e => {
      if (e.key !== "Enter") return; e.preventDefault(); clearTimeout(st.timer);
      const code = q.value.trim(), hit = code && (data().barcodes || new Map()).get(code);
      if (hit) { pick(hit.s, hit.u); q.value = ""; apply(); return; }
      apply(); if (st.rows[0]) { pick(st.rows[0]); }   // keep the text: more sizes of the same product are usually next
    });
    cat.addEventListener("change", () => { st.cat = cat.value; apply(); });
    sort.addEventListener("change", () => { st.sort = sort.value; apply(); });
    chips.addEventListener("click", e => { const b = e.target.closest("[data-s]"); if (!b) return; st.stock = st.stock === b.dataset.s ? "" : b.dataset.s; apply(); });
    clr.addEventListener("click", () => { q.value = ""; st.cat = ""; st.stock = ""; st.sort = "relevance"; cat.value = ""; sort.value = "relevance"; apply(); q.focus(); });
    vp.addEventListener("scroll", () => paint(), { passive: true });
    win.addEventListener("click", e => {
      const r = e.target.closest(".pk-row"); if (!r) return;
      pick(byId(r.dataset.id));
    });
    root.addEventListener("resize", () => { if (host.offsetParent) paint(); });

    fillCategories(); apply();
    return Object.freeze({
      refresh() { fillCategories(); apply(true); },   // call after the catalog reloads
      repaint() { paint(); },                         // call after the document's lines changed (✓ badges)
      focus() { q.focus(); },
      clearSearch() { q.value = ""; apply(); },
      get count() { return st.rows.length; }
    });
  }
  root.POSProductPicker = Object.freeze({ create, CHIPS, SORTS, ROW_H });
})(window);
