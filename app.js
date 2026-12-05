"use strict";
const APP_VER = window.POS_VERSION.app, DB_MAJOR = window.POS_VERSION.dbMajor;
const POSClientInstance = POSClient.create({ supabaseLibrary: supabase, api: POSApi });
const CFG = POSClientInstance.config;
const sb = POSClientInstance.client, REF = POSClientInstance.projectRef, NS = POSClientInstance.namespace;
const POSAuth = POSAuthService.create({ client: sb });
const initCfgErr = POSClientInstance.configError;
const { $, r2, nf, fmt, esc, uid, ls, clearLocal, isUrl, imgBase, th } = POSRuntime.create({ namespace: NS });
const ShopContext = POSShopContext.create({ POSApi });
// sync-queue.js exports a factory only; app code needs the instance bound to this database's local storage.
const POSSyncQueue = window.POSSyncQueue.create(ls);
const Sound = window.POSSound.create({ $, storage: ls });
const POSOfflineCatalog = window.POSOfflineCatalog.create({ namespace: NS });
const toast = m => { const t = $("#toast"); t.textContent = m; t.style.display = "block"; clearTimeout(toast.k); toast.k = setTimeout(() => t.style.display = "none", 3800); };
const banner = (h, c) => {
  const b = $("#bn");
  if (!h) { b.innerHTML = ""; b.className = ""; return; }
  b.innerHTML = `<span style="flex:1">${h}</span><button type="button" onclick="forceShowLogin(true)" style="padding:4px 10px;font-size:13px">หน้าล็อกอิน / เปลี่ยนฐานข้อมูล</button>`;
  b.className = c || "w";
};
async function forceShowLogin(openDbCfg = false) {
  try { await POSAuth.signOut(); } catch (e) {}
  POSAuth.clearLocalSession();
  $("#dr").classList.remove("on");
  $("#app").style.display = "none";
  $("#lg").style.display = "block";
  if (openDbCfg) {
    $("#cfg").open = true;
    $("#cu").value = CFG.url || "";
    $("#ck").value = CFG.key || "";
    setTimeout(() => $("#cu").focus(), 50);
  } else {
    setTimeout(() => ($("#em").value ? $("#pw") : $("#em")).focus(), 50);
  }
}

// ===== ข้อมูลหลัก =====
let G = new Map(), S = [], SK = [], BC = new Map(), CATS = [], PC = new Map(), PL = new Map(), ME = null, canEdit = false, canMgr = false, DBV = null, AUDIT = null, SKM = new Map(), PW = [];
let lastSharedRefreshAt = 0, sharedRefreshInFlight = false, deviceHeartbeatTimer = null, devicePresenceBusy = false;
const SHARED_REFRESH_MIN_MS = 60000, DEVICE_HEARTBEAT_MIN_MS = 60000, DEVICE_STATUS_MIN_MS = 300000;
// Device identity and timestamps are local to this browser/device. They are not
// presented as a central list of other family devices.
const DEVICE_ID = ls.get("deviceId", null) || (() => { const id = uid(); ls.set("deviceId", id); return id; })();
const dateLabel = value => value ? new Date(value).toLocaleString("th-TH", { dateStyle: "short", timeStyle: "short" }) : "ยังไม่มี";
const deviceLabel = () => /iPad/i.test(navigator.userAgent) ? "iPad" : /iPhone/i.test(navigator.userAgent) ? "iPhone" : /Android/i.test(navigator.userAgent) ? "Android" : /Macintosh|Mac OS/i.test(navigator.userAgent) ? "Mac" : /Windows/i.test(navigator.userAgent) ? "Windows" : "อุปกรณ์เว็บ";
async function updateFamilyDevicePresence(forceStatus = false) {
  const target = document.getElementById("sync-family");
  if (!ME || !navigator.onLine || devicePresenceBusy) return;
  const now = Date.now();
  const lastHeartbeat = Number(ls.get("deviceHeartbeatAt", 0)) || 0;
  const lastStatus = Number(ls.get("deviceStatusAt", 0)) || 0;
  const needHeartbeat = now - lastHeartbeat >= DEVICE_HEARTBEAT_MIN_MS;
  const needStatus = forceStatus || now - lastStatus >= DEVICE_STATUS_MIN_MS;
  if (!needHeartbeat && !needStatus) return;
  devicePresenceBusy = true;
  try {
    if (needHeartbeat) {
      const lastRefresh = ls.get("deviceLastRefresh", null), lastUpload = ls.get("deviceLastUpload", null);
      const heartbeat = await POSApi.rpc("device_heartbeat", {
        p_device_id: DEVICE_ID, p_device_label: deviceLabel(), p_app_version: APP_VER,
        p_last_refresh_at: lastRefresh ? new Date(lastRefresh).toISOString() : null,
        p_last_upload_at: lastUpload ? new Date(lastUpload).toISOString() : null
      });
      if (heartbeat.error) throw heartbeat.error;
      ls.set("deviceHeartbeatAt", now);
    }
    if (needStatus) {
      const status = await POSApi.rpc("family_device_status");
      if (status.error) throw status.error;
      ls.set("deviceStatusAt", now);
      const devices = Array.isArray(status.data) ? status.data : [];
      const online = devices.filter(x => x.online).length;
      if (target) {
        target.textContent = `อุปกรณ์ครอบครัว ${online} ออนไลน์ / ${devices.length} เครื่องที่ใช้งานใน 30 วัน`;
        target.title = devices.slice(0, 8).map(x => `${x.user_name} · ${x.device_label} · ${x.online ? "ออนไลน์" : "ไม่ได้ติดต่อเกิน 90 วินาที"} · ${dateLabel(x.last_seen_at)}`).join("\n");
        target.className = online ? "good" : "warn";
      }
    }
  } catch (error) {
    if (target) { target.textContent = "สถานะอุปกรณ์ส่วนกลาง: ยังตรวจสอบไม่ได้"; target.className = "warn"; target.title = error.message || ""; }
  } finally { devicePresenceBusy = false; }
}
function startDevicePresence() {
  if (deviceHeartbeatTimer) clearInterval(deviceHeartbeatTimer);
  updateFamilyDevicePresence(true);
  deviceHeartbeatTimer = setInterval(updateFamilyDevicePresence, DEVICE_HEARTBEAT_MIN_MS);
}
function updateSyncStatus() {
  const el = id => document.getElementById(id);
  if (!el("sync-device")) return;
  const pending = POSSyncQueue.pendingCount(), failed = POSSyncQueue.failed().length;
  const lastRefresh = ls.get("deviceLastRefresh", null), lastUpload = ls.get("deviceLastUpload", null);
  el("sync-device").textContent = `เครื่องนี้: ${DEVICE_ID.slice(0, 8)}`;
  el("sync-network").textContent = navigator.onLine ? "ออนไลน์" : "ออฟไลน์";
  el("sync-network").className = navigator.onLine ? "good" : "warn";
  el("sync-queue").textContent = `รอส่ง ${pending} · ไม่สำเร็จ ${failed}`;
  el("sync-queue").className = failed ? "warn" : pending ? "" : "good";
  el("sync-refresh").textContent = `อ่านข้อมูลล่าสุด: ${dateLabel(lastRefresh)}`;
  el("sync-upload").textContent = `ส่งบิลสำเร็จล่าสุด: ${dateLabel(lastUpload)}`;
  el("sync-refresh-btn").disabled = !ME || !navigator.onLine || sharedRefreshInFlight;
}
async function pg(t, cols, ord) {
  let all = [], from = 0;
  for (;;) {
    let q = POSApi.from(t).select(cols); (ord || ["id"]).forEach(o => q = q.order(o));
    const { data, error } = await q.range(from, from + 999);
    if (error) throw error;
    all = all.concat(data); if (data.length < 1000) break; from += 1000;
  }
  return all;
}
function build(c) {
  G = new Map(c.p.map(r => [r.id, r]));
  CATS = [...c.c].sort((a, b) => (a.sort - b.sort) || a.name.localeCompare(b.name, "th"));
  PC = new Map(); c.pc.forEach(r => { if (!PC.has(r.product_id)) PC.set(r.product_id, new Set()); PC.get(r.product_id).add(r.category_id); });
  const U = new Map(); c.u.forEach(r => { if (!U.has(r.sku_id)) U.set(r.sku_id, []); U.get(r.sku_id).push({ id: r.id, n: r.name, r: +r.ratio, p: +r.price, bc: r.barcode }); });
  BC = new Map();
  const nameCount = new Map();
  S = c.s.map(r => {
    const g = G.get(r.product_id) || {}, us = (U.get(r.id) || []).sort((a, b) => (a.r !== 1) - (b.r !== 1) || b.r - a.r);
    const s = { id: r.id, g: r.product_id, seq: r.seq, code: r.code, v: r.variant || "", bc: r.barcode || "", unit: r.base_unit, cost: +r.cost,
      stock: +r.stock, min: +r.min_stock, active: r.active !== false, name: g.name || "", gcode: g.code || "", img: g.image_url || "", imgKey: imgBase(g.image_url), units: us };
    Object.assign(s, POSProductSearch.haystack(s));   // s.t / s.tc / s.ix: search text, no-space text, ranking fields
    s.isImp = /^สินค้า\s*imp\d+/i.test(s.name) || /^imp\d+/i.test(s.code);
    const nk = (s.name + "|" + s.v).trim().toLowerCase();
    if (s.active) nameCount.set(nk, (nameCount.get(nk) || 0) + 1);   // archived items must not make an active item look duplicated
    if (us.length && s.active) { if (s.bc) BC.set(s.bc, { s, u: us[0] }); us.forEach(u => { if (u.bc) BC.set(u.bc, { s, u }); }); }
    return s;
  });
  S.forEach(s => {
    const nk = (s.name + "|" + s.v).trim().toLowerCase();
    s.isDup = s.active && (nameCount.get(nk) || 0) > 1;
  });
  SK = S.filter(s => s.units.length && s.active);
  SKM = new Map(SK.map(s => [s.id, s]));
  AUDIT = POSProductAudit.analyze({ skus: S, productCategories: PC, categoryCount: CATS.length });
  S.forEach(s => { s.audit = AUDIT.byId.get(s.id) || []; s.auditFix = s.audit.some(t => POSProductAudit.TYPES[t].level !== "info"); });
  const actPt = c.pt.filter(p => p.active !== false);
  PL = new Map(actPt.filter(p => p.kind === "CUSTOMER").map(p => [`${p.name} (#${p.id.slice(0, 4)})`, p.id]));
  SUPS = actPt.filter(p => p.kind === "SUPPLIER"); PN = new Map(c.pt.map(p => [p.id, p.name]));
  $("#cl").innerHTML = [...PL.keys()].map(k => `<option value="${esc(k)}">`).join("");
  $("#gl").innerHTML = [...G.values()].map(g => `<option value="${esc(g.code)}">${esc(g.name)}</option>`).join("");
  const pc = $("#pcat").value;
  $("#pcat").innerHTML = '<option value="">ทุกหมวดหมู่</option>' + CATS.map(x => `<option value="${x.id}">${esc(x.name)}</option>`).join("");
  $("#pcat").value = pc;
  const sc = $("#scat").value || ls.get("scat", "");
  $("#scat").innerHTML = '<option value="">สินค้าทั้งหมด</option>' + CATS.map(x => `<option value="${x.id}">${esc(x.name)}</option>`).join("") + '<option value="__none__">ยังไม่มีหมวดหมู่</option>';
  $("#scat").value = [...$("#scat").options].some(o => o.value === sc) ? sc : "";
  auditUi();
}
let catalogLoadInFlight = null;
async function load() {
  // Coalesce overlapping requests from startup, sync completion and UI actions.
  // The server returns only the catalog fields required by build().
  if (catalogLoadInFlight) return catalogLoadInFlight;
  catalogLoadInFlight = (async () => {
    try {
      const { data, error } = await POSApi.rpc("catalog_snapshot");
      if (error) throw error;
      if (!data || !["p", "s", "u", "c", "pc", "pt"].every(k => Array.isArray(data[k]))) {
        throw new Error("รูปแบบข้อมูล catalog_snapshot ไม่ถูกต้อง");
      }
      const raw = { p: data.p, s: data.s, u: data.u, c: data.c, pc: data.pc, pt: data.pt };
      // Prefer IndexedDB: it has a separate quota from localStorage and stores the
      // catalog independently from settings and pending transaction queues.
      let durable = false;
      try { await POSOfflineCatalog.set(raw); durable = true; } catch (cacheError) {
        console.warn("IndexedDB catalog cache failed", cacheError);
      }
      // Keep a small/legacy-compatible fallback for browsers where IndexedDB is unavailable.
      if (!durable) durable = ls.set("cat", raw) === true;
      if (!durable) banner("บันทึกสำเนาสินค้าในเครื่องไม่ได้ จึงไม่สามารถเปิดรายการสินค้าแบบออฟไลน์ได้ กรุณาตรวจพื้นที่จัดเก็บ/การตั้งค่าเบราว์เซอร์", "w");
      else if (navigator.onLine) banner("");
      build(raw); refresh();
      lastSharedRefreshAt = Date.now();
      ls.set("deviceLastRefresh", lastSharedRefreshAt);
      updateSyncStatus();
      return true;
    } catch (e) { load.err = e.message; return false; }
    finally { catalogLoadInFlight = null; }
  })();
  return catalogLoadInFlight;
}
function refresh() { sSearch(); cRender(); pApply(); info(); catRender(); }

// Multi-device freshness: when this device becomes active again, refresh shared
// catalog/stock only if there is no in-progress cart or unsent local bill.
async function refreshSharedData(reason = "focus", force = false) {
  if (!ME || !navigator.onLine || cart.length || POSSyncQueue.pendingCount() || sharedRefreshInFlight) return false;
  if (!force && Date.now() - lastSharedRefreshAt < SHARED_REFRESH_MIN_MS) return false;
  sharedRefreshInFlight = true;
  try {
    const ok = await load();
    if (ok && reason !== "startup") toast("อัปเดตข้อมูลร้านและสต็อกจากฐานข้อมูลกลางแล้ว");
    return ok;
  } finally { sharedRefreshInFlight = false; updateSyncStatus(); }
}

// ===== หน้าขาย =====
let hits = [], GV = false, GROUPS = [], HG = [], GX = new Set(), QTY = 1, QW = [], sel = 0, lim = Number(ls.get("saleLimit", 60)) || 60, cart = [], method = "CASH", last = ls.get("last", null), busy = false, tab = "sale", saleSearchTimer = null;
const custId = () => PL.get($("#cust").value.trim()) || null;
function sSearch() {
  const q = POSProductSearch.parseQuery($("#q").value); QTY = q.qty; QW = q.words;
  const sc = $("#scat").value, stockMode = $("#sale-stock")?.value || "all", sortMode = $("#sale-sort")?.value || "relevance";
  const pool = (!sc ? SK : SK.filter(s => sc === "__none__" ? !(PC.get(s.g) || { size: 0 }).size : (PC.get(s.g) || new Set()).has(sc)))
    .filter(s => stockMode === "available" ? s.stock > 0 : stockMode === "low" ? s.stock > 0 && s.min > 0 && s.stock <= s.min : stockMode === "out" ? s.stock <= 0 : true);
  let ranked = q.words.length ? POSProductSearch.search(pool, q.words) : [...pool];
  if (sortMode === "name") ranked.sort((a,b) => POSProductSearch.compare(a,b));
  else if (sortMode === "price-asc") ranked.sort((a,b) => (a.units[0]?.p || 0) - (b.units[0]?.p || 0));
  else if (sortMode === "price-desc") ranked.sort((a,b) => (b.units[0]?.p || 0) - (a.units[0]?.p || 0));
  else if (sortMode === "stock-desc") ranked.sort((a,b) => b.stock - a.stock);
  lim = Number($("#sale-limit")?.value || ls.get("saleLimit", 60)) || 60;
  if (GV) {   // grouped cards: keyboard order = visual order; start on the best-ranked size so Enter adds it
    GROUPS = POSProductSearch.groupHits(ranked); GX = new Set(); HG = [];
    hits = GROUPS.flatMap(g => g.items); GROUPS.forEach((g, gi) => g.items.forEach(() => HG.push(gi)));
    sel = Math.max(0, hits.indexOf(ranked[0]));
  } else { hits = ranked; sel = 0; }
  $("#cnt").textContent = (q.words.length ? `พบ ${hits.length}/${pool.length}` : `ทั้งหมด ${hits.length} รายการ`) + (QTY !== 1 ? ` · จำนวน ×${nf(QTY)}` : "");
  renderQuick(!q.words.length); sRes();
}
const CHIP_MAX = 24;
function sResGroups() {
  const hl = text => POSProductSearch.highlight(text, QW, esc);
  if (!GROUPS.length) { $("#res").innerHTML = '<li class="empty">ไม่พบสินค้า ลองพิมพ์คำสั้นลง หรือค้นด้วยขนาด เช่น 4 หุน / 1/2</li>'; return; }
  let n = 0;
  $("#res").innerHTML = GROUPS.slice(0, lim).map(g => {
    const open = GX.has(g.id) || g.items.length <= CHIP_MAX, shown = open ? g.items : g.items.slice(0, CHIP_MAX), base = n; n += g.items.length;
    const chips = shown.map((s, k) => {
      const i = base + k, note = s.stock <= 0 ? " · หมด" : s.stock <= s.min ? " · ใกล้หมด" : "";
      return `<button type="button" data-s="${s.id}" data-i="${i}" class="${i === sel ? "on" : ""}${s.stock <= 0 ? " out" : ""}" title="${esc(s.code)} · เหลือ ${nf(s.stock)}"><b>${hl(s.v || s.code)}</b><small>${fmt(s.units[0].p)}${note}</small></button>`;
    }).join("");
    const more = open ? "" : `<button type="button" class="mini" data-x="${g.id}">+ อีก ${g.items.length - CHIP_MAX} ขนาด</button>`;
    return `<li class="gc" data-g="${g.id}"><div class="gh">${isUrl(g.img) ? th(g.items[0]) : '<span class="th ph" aria-hidden="true">📦</span>'}<b>${hl(g.name)}</b><small>${g.items.length} ขนาด</small></div><div class="gs">${chips}${more}</div></li>`;
  }).join("") + (GROUPS.length > lim ? `<li class="more" data-more="1">แสดงเพิ่ม (อีก ${GROUPS.length - lim} กลุ่ม) หรือพิมพ์ค้นหาให้แคบลง</li>` : "");
}
function sRes() {
  if (GV) return sResGroups();
  const hl = text => POSProductSearch.highlight(text, QW, esc);
  $("#res").innerHTML = hits.length
    ? hits.slice(0, lim).map((s, i) => `<li role="option" data-i="${i}" class="${i === sel ? "on" : ""}">${th(s)}<div class="pi"><b>${hl(s.name)}</b><small>${hl(s.v)} ${hl(s.code)}</small></div><div class="pr">${fmt(s.units[0].p)}<small class="${s.stock <= 0 ? "low" : ""}">เหลือ ${nf(s.stock)}</small></div></li>`).join("")
      + (hits.length > lim ? `<li class="more" data-more="1">แสดงเพิ่ม (อีก ${hits.length - lim} รายการ) หรือพิมพ์ค้นหาให้แคบลง</li>` : "")
    : '<li class="empty">ไม่พบสินค้า ลองพิมพ์คำสั้นลง หรือค้นด้วยขนาด เช่น 4 หุน / 1/2</li>';
}
// recent + frequent items for one-tap selling (kept on this device, per database)
function touch(id) {
  const recent = ls.get("recent", []).filter(x => x !== id); recent.unshift(id); ls.set("recent", recent.slice(0, 30));
  const freq = ls.get("freq", {}); freq[id] = (freq[id] || 0) + 1;
  const keys = Object.keys(freq); if (keys.length > 400) keys.sort((a, b) => freq[a] - freq[b]).slice(0, keys.length - 300).forEach(k => { delete freq[k]; });
  ls.set("freq", freq);
}
function renderQuick(show) {
  const box = $("#quick"); if (!box) return;
  const recent = show ? ls.get("recent", []).map(id => SKM.get(id)).filter(Boolean).slice(0, 8) : [];
  const freqMap = ls.get("freq", {});
  const freq = show ? Object.keys(freqMap).sort((a, b) => freqMap[b] - freqMap[a]).map(id => SKM.get(id)).filter(s => s && !recent.includes(s)).slice(0, 8) : [];
  const chip = s => `<button type="button" data-q="${s.id}" title="${esc(s.code)} · เหลือ ${nf(s.stock)}">${esc(s.name)}${s.v ? ` <small>${esc(s.v)}</small>` : ""}</button>`;
  box.innerHTML = (recent.length ? `<div class="m sm">ขายล่าสุด</div><div class="qr">${recent.map(chip).join("")}</div>` : "")
    + (freq.length ? `<div class="m sm">ขายบ่อย</div><div class="qr">${freq.map(chip).join("")}</div>` : "");
}
function add(s, u, qty) {
  if (saleSearchTimer) { clearTimeout(saleSearchTimer); saleSearchTimer = null; }
  u = u || s.units[0]; qty = qty > 0 ? qty : 1; touch(s.id);
  const L = cart.find(l => l.s === s && l.u === u);
  if (L) L.q += qty; else cart.push({ s, u, q: qty });
  $("#q").value = ""; sSearch(); cRender(); $("#q").focus();
}
const sub = () => POSSalesCore.subtotal(cart), disc = () => POSSalesCore.discount($("#disc").value);
const total = () => POSSalesCore.total(cart, disc(), VAT);
function cRender() {
  $("#cart").innerHTML = cart.length ? cart.map((l, i) => {
    const over = l.q * l.u.r > l.s.stock;
    return `<tr><td class="n">${th(l.s)}<div class="cart-product"><b>${esc(l.s.name)}</b> <small>${esc(l.s.v)}</small>${over ? `<br><small class="low">สต็อกไม่พอ (เหลือ ${nf(l.s.stock)})</small>` : ""}</div></td>
    <td class="cart-qty"><span class="qty"><button type="button" data-a="dec" data-i="${i}" aria-label="ลดจำนวน ${esc(l.s.name)}">−</button><input value="${l.q}" data-a="set" data-i="${i}" inputmode="decimal" aria-label="จำนวน ${esc(l.s.name)}"><button type="button" data-a="inc" data-i="${i}" aria-label="เพิ่มจำนวน ${esc(l.s.name)}">+</button></span></td>
    <td class="cart-unit"><select data-a="unit" data-i="${i}" aria-label="หน่วย ${esc(l.s.name)}">${l.s.units.map((u, j) => `<option value="${j}" ${u === l.u ? "selected" : ""}>${esc(u.n)}</option>`).join("")}</select></td>
    <td class="cart-price r">${fmt(l.q * l.u.p)}</td><td class="cart-remove"><button type="button" class="x" data-a="del" data-i="${i}" aria-label="ลบ ${esc(l.s.name)} ออกจากตะกร้า">×</button></td></tr>`;
  }).join("") : '<tr><td class="empty">ยังไม่มีสินค้าในบิล</td></tr>';
  $("#total").textContent = fmt(total()); calc();
}
function calc() {
  const t = total(), r = parseFloat($("#recv").value) || 0;
  $("#cashrow").style.display = method === "CASH" ? "flex" : "none"; $("#credrow").style.display = method === "CREDIT" ? "flex" : "none";
  $("#chg").textContent = fmt(Math.max(0, r - t));
  $("#pay").disabled = !cart.length || (method === "CASH" && $("#recv").value !== "" && r < t) || (method === "CREDIT" && !custId());
  const n = ls.get("out", []).length; $("#sync").textContent = n ? n + " บิลรอส่ง" : "ซิงก์แล้ว"; $("#prl").disabled = !last; updateSyncStatus();
}
function msg(t, err) { $("#msg").className = err ? "err" : ""; $("#msg").textContent = t; }
function clearCart(ask) {
  if (ask && cart.length && !confirm("ล้างบิลนี้ทั้งหมด?")) return;
  cart = []; ["recv", "disc", "cust"].forEach(i => $("#" + i).value = ""); cRender(); $("#q").value = ""; sSearch(); $("#q").focus();
}
async function pay() {
  if ($("#pay").disabled) return;
  // Revalidate the exact cart against the central database before accepting a sale.
  // The server-side post_doc RPC remains the final authority and locks SKU rows.
  if (navigator.onLine) {
    const ids = [...new Set(cart.map(line => line.s.id))];
    try {
      const { data, error } = await POSApi.from("skus")
        .select("id,stock,active").in("id", ids);
      if (error) throw error;
      const current = new Map((data || []).map(row => [row.id, row]));
      const shortages = [];
      for (const line of cart) {
        const row = current.get(line.s.id);
        if (!row || row.active === false) {
          shortages.push(`${line.s.name}: สินค้าถูกปิดใช้งานหรือไม่พบในฐานข้อมูล`);
          continue;
        }
        line.s.stock = Number(row.stock);
        const required = line.q * line.u.r;
        if (required > Number(row.stock)) {
          shortages.push(`${line.s.name} ${line.s.v}: ต้องการ ${nf(required)} แต่เหลือ ${nf(row.stock)}`);
        }
      }
      cRender();
      updateSyncStatus();
      if (shortages.length) {
        msg("สต็อกเปลี่ยนแปลง กรุณาปรับจำนวนก่อนบันทึกบิล: " + shortages.join(" · "), 1);
        return;
      }
      const ageMs = Date.now() - (Number(ls.get("deviceLastRefresh", 0)) || 0);
      if (ageMs > 120000) {
        const warning = "ข้อมูลสินค้าในเครื่องเก่ากว่า 2 นาที แต่ตรวจสอบสต็อกของรายการในบิลกับฐานข้อมูลล่าสุดแล้ว ต้องการบันทึกต่อหรือไม่?";
        if (!confirm(warning)) return;
      }
    } catch (e) {
      msg("ตรวจสอบสต็อกกับฐานข้อมูลไม่ได้ จึงยังไม่รับบิลนี้ กรุณาตรวจอินเทอร์เน็ตแล้วลองใหม่: " + (e.message || e), 1);
      return;
    }
  } else {
    msg("ออฟไลน์: บิลจะถูกเก็บรอซิงก์ และสต็อกจะถูกตรวจอีกครั้งเมื่อเชื่อมต่อฐานข้อมูล", 1);
  }
  const t0 = performance.now(), t = total(), pid = method === "CREDIT" ? custId() : null, rv = method === "CASH" ? (parseFloat($("#recv").value) || t) : t;
  const doc = { cid: uid(), pm: method, party: pid, cn: pid ? $("#cust").value : "", disc: disc(), paid: method === "CREDIT" ? 0 : null,
    sub: r2(sub()), tax: r2(Math.max(0, sub() - disc()) * VAT), tot: t, recv: rv, chg: method === "CASH" ? r2(Math.max(0, rv - t)) : 0, at: new Date().toLocaleString("th-TH"),
    items: cart.map(l => ({ name: l.s.name, v: l.s.v, u: l.u.n, q: l.q, p: l.u.p, a: r2(l.q * l.u.p) })),
    lines: cart.map(l => ({ sku_id: l.s.id, unit_id: l.u.id, qty: l.q })) };
  // Do not mutate/clear the cart until the complete bill is durably stored.
  try {
    POSSyncQueue.enqueue(doc);
  } catch (e) {
    msg(e.message || "บันทึกบิลลงเครื่องไม่สำเร็จ จึงยังไม่ล้างตะกร้า", 1);
    return;
  }
  cart.forEach(l => l.s.stock = r2(l.s.stock - l.q * l.u.r));
  last = doc; ls.set("last", doc);
  cart = []; ["recv", "disc", "cust"].forEach(i => $("#" + i).value = ""); sSearch(); cRender(); pApply();
  msg(`บันทึกบิล ${fmt(t)} บาท ใน ${Math.round(performance.now() - t0)} มิลลิวินาที`); $("#q").focus(); flush();
}
async function flush() {
  if (busy) return; busy = true;
  let committed = false;
  try {
    for (;;) {
      const d = POSSyncQueue.peek(); if (!d) break;
      const { data, error } = await POSApi.rpc("post_doc", { p_client_id: d.cid, p_type: "SALE", p_party: d.party, p_discount: d.disc, p_pay_method: d.pm, p_paid: d.paid, p_lines: d.lines });
      if (error) {
        const m = error.message || "";
        if (/JWT|expired|not authenticated|PGRST30\d/i.test(m) || /^PGRST30\d$/.test(error.code || "")) { msg("เซสชันหมดอายุ ออกจากระบบแล้วเข้าใหม่ (บิลยังอยู่ในเครื่อง ไม่หาย)", 1); break; }
        if (!error.code && /fetch|network|Failed/i.test(m)) break;
        POSSyncQueue.reject(d, m);
        Sound.error();
        msg("เซิร์ฟเวอร์ปฏิเสธบิล: " + m + " (เก็บข้อมูลไว้ให้ส่งซ้ำได้)", 1);
        await load();
        continue;
      }
      POSSyncQueue.ack(d.cid);
      ls.set("deviceLastUpload", Date.now());
      committed = true;
      Sound.success();
      if (last && last.cid === d.cid) { last.no = data.doc_no; ls.set("last", last); }
    }
  } finally {
    busy = false;
    if (committed && POSSyncQueue.pendingCount() === 0) await load();
    calc(); showFail(); info(); updateSyncStatus();
  }
}
function showFail() {
  const f = POSSyncQueue.failed(); $("#fail").style.display = f.length ? "block" : "none";
  $("#failn").textContent = f.length + " บิลไม่สำเร็จ (ต้องทำรายการใหม่)";
  $("#faill").innerHTML = f.map((x, i) => `<li>${esc(x.at)} · ${fmt(x.tot)} บาท — ${esc(x.err)} ${x.doc ? `<button type="button" data-retry="${i}">ส่งซ้ำ</button>` : '<small class="m">รายการเก่า ไม่มีข้อมูลบิลสำหรับส่งซ้ำ</small>'}</li>`).join("");
}
$("#faill").addEventListener("click", e => {
  const b = e.target.closest("button[data-retry]");
  if (b) retryFail(+b.dataset.retry);
});
function retryFail(i) {
  const moved = POSSyncQueue.retryFailed(i);
  if (!moved) return toast("ไม่พบข้อมูลบิลสำหรับส่งซ้ำ");
  showFail();
  flush();
}
function receipt(d = last) {
  if (!d) return;
  $("#rc").innerHTML = `<h2>${esc(SHOP.name || "ใบเสร็จรับเงิน")}</h2>${SHOP.address ? `<div style="text-align:center">${esc(SHOP.address)}${SHOP.phone ? " โทร " + esc(SHOP.phone) : ""}${SHOP.tax_id ? "<br>เลขประจำตัวผู้เสียภาษี " + esc(SHOP.tax_id) : ""}</div>` : ""}<div>เลขที่: ${esc(d.no || d.cid.slice(0, 8).toUpperCase())}<br>${esc(d.at)}${d.cn ? "<br>ลูกค้า: " + esc(d.cn) : ""}</div><hr>
  <table>${d.items.map(i => `<tr><td>${esc(i.name)} ${esc(i.v)}<br><small>${nf(i.q)} ${esc(i.u)} × ${fmt(i.p)}</small></td><td class="r">${fmt(i.a)}</td></tr>`).join("")}</table><hr>
  <div class="rr"><span>รวม</span><span>${fmt(d.sub)}</span></div>${d.disc ? `<div class="rr"><span>ส่วนลด</span><span>-${fmt(d.disc)}</span></div>` : ""}${d.tax ? `<div class="rr"><span>VAT</span><span>${fmt(d.tax)}</span></div>` : ""}
  <div class="rr"><b>สุทธิ</b><b>${fmt(d.tot)}</b></div><div class="rr"><span>ชำระ (${{ CASH: "เงินสด", TRANSFER: "โอน", CREDIT: "ขายเชื่อ" }[d.pm]})</span><span>${fmt(d.pm === "CASH" ? d.recv : d.pm === "CREDIT" ? 0 : d.tot)}</span></div>
  ${d.pm === "CASH" ? `<div class="rr"><span>เงินทอน</span><span>${fmt(d.chg)}</span></div>` : ""}<p style="text-align:center">ขอบคุณที่ใช้บริการ</p>`;
  window.print();
}
// Avoid sorting the complete local catalog on every virtual-keyboard keystroke.
// Keyboard selection and scanner Enter flush the pending search synchronously.
$("#q").addEventListener("input", () => {
  if (saleSearchTimer) clearTimeout(saleSearchTimer);
  saleSearchTimer = setTimeout(() => { saleSearchTimer = null; sSearch(); }, 70);
});
$("#q").addEventListener("keydown", e => {
  if (saleSearchTimer) { clearTimeout(saleSearchTimer); saleSearchTimer = null; sSearch(); }
  const reveal = () => {   // make sure the selected size is rendered, then scroll it into view
    if (GV) { const gi = HG[sel], g = GROUPS[gi]; if (gi >= lim) lim = gi + Number($("#sale-limit").value || 60); if (g && g.items.length > CHIP_MAX) GX.add(g.id); } else if (sel >= lim) lim += Number($("#sale-limit").value || 60);
    sRes(); const on = $("#res .on"); if (on && on.scrollIntoView) on.scrollIntoView({ block: "nearest" });
  };
  if (e.key === "ArrowDown") { sel = Math.min(sel + 1, hits.length - 1); reveal(); e.preventDefault(); }
  else if (e.key === "ArrowUp") { sel = Math.max(sel - 1, 0); reveal(); e.preventDefault(); }
  else if (e.key === "Enter") {
    const q = POSProductSearch.parseQuery(e.target.value), v = q.text, b = BC.get(v);
    if (b) add(b.s, b.u, q.qty); else { const c = SK.find(s => s.code.toLowerCase() === v.toLowerCase()); if (c) add(c, undefined, q.qty); else if (hits[sel] && v) add(hits[sel], undefined, q.qty); }
  }
});
$("#res").addEventListener("click", e => {
  const chip = e.target.closest("button[data-s]");
  if (chip) { const item = SKM.get(chip.dataset.s); if (item) add(item, undefined, QTY); return; }
  const expand = e.target.closest("button[data-x]"); if (expand) { GX.add(expand.dataset.x); sRes(); return; }
  if (e.target.closest("li[data-more]")) { lim += Number($("#sale-limit").value || 60); sRes(); return; }
  const li = e.target.closest("li[data-i]"); if (li) add(hits[+li.dataset.i], undefined, QTY);
});
$("#quick").addEventListener("click", e => { const b = e.target.closest("button[data-q]"); const item = b && SKM.get(b.dataset.q); if (item) add(item); });
$("#cart").addEventListener("click", e => {
  const b = e.target.closest("button[data-a]"); if (!b) return; const l = cart[+b.dataset.i], a = b.dataset.a;
  if (a === "inc") l.q++; if (a === "dec") l.q = Math.max(1, l.q - 1); if (a === "del") cart.splice(+b.dataset.i, 1); cRender();
});
$("#cart").addEventListener("change", e => {
  const l = cart[+e.target.dataset.i]; if (!l) return;
  if (e.target.dataset.a === "unit") l.u = l.s.units[+e.target.value];
  if (e.target.dataset.a === "set") l.q = Math.max(.01, parseFloat(e.target.value) || 1); cRender();
});
$("#methods").addEventListener("click", e => {
  const b = e.target.closest(".m"); if (!b) return; method = b.dataset.m;
  document.querySelectorAll("#methods .m").forEach(x => x.classList.toggle("on", x === b)); calc();
});
["recv", "disc", "cust"].forEach(i => $("#" + i).addEventListener("input", () => { $("#total").textContent = fmt(total()); calc(); }));
$("#exact").onclick = () => { $("#recv").value = total(); calc(); };
$("#r100").onclick = () => { $("#recv").value = Math.ceil(total() / 100) * 100; calc(); };
$("#pay").onclick = pay; $("#prl").onclick = () => receipt(); $("#clr").onclick = () => clearCart(true);
$("#failx").onclick = () => { ls.set("fail", []); showFail(); info(); };
const setView = v => {
  ls.set("view", v); GV = v === "group";
  $("#res").classList.toggle("grid", v === "grid"); $("#res").classList.toggle("grp", GV);
  [["vk", "group"], ["vg", "grid"], ["vl", "list"]].forEach(([id, mode]) => $("#" + id).classList.toggle("on", v === mode));
  sSearch();
};
$("#scat").onchange = () => { if (saleSearchTimer) { clearTimeout(saleSearchTimer); saleSearchTimer = null; } ls.set("scat", $("#scat").value); sSearch(); };
["sale-stock", "sale-sort"].forEach(id => $("#" + id).addEventListener("change", sSearch));
$("#sale-limit").value = String(lim);
$("#sale-limit").addEventListener("change", () => { lim = Number($("#sale-limit").value) || 60; ls.set("saleLimit", lim); sRes(); });
$("#vk").onclick = () => setView("group"); $("#vg").onclick = () => setView("grid"); $("#vl").onclick = () => setView("list");

// ===== หน้าสินค้า =====
let rows = [], psel = new Set(), curEdit = null, RH = 56;
const mobileMq = window.matchMedia("(max-width:700px)");
// Row height is owned here and pushed to CSS (--rh) so the virtual scroller and the real rows can never drift apart.
function syncRowHeight() { RH = mobileMq.matches ? 72 : 56; $("#vp").style.setProperty("--rh", RH + "px"); }
let psort = { key: "name", dir: 1 }, psortExplicit = false;
const PSORT = {
  code: (a, b) => (a.code < b.code ? -1 : a.code > b.code ? 1 : 0), name: POSProductSearch.compare,
  v: (a, b) => POSProductSearch.sizeCompare(a.v, b.v) || POSProductSearch.compare(a, b),
  price: (a, b) => (a.units[0]?.p || 0) - (b.units[0]?.p || 0), stock: (a, b) => a.stock - b.stock
};
const stockState = POSInventoryCore.stockState;   // shared with the receiving picker (see inventory-core.js)
const hasImg = s => isUrl(s.img);
const PCHIPS = [
  { id: "all", label: "ทั้งหมด", test: () => true, set: () => ["", ""] },
  { id: "out", label: "หมด", warn: 1, test: s => s.stock <= 0, set: () => ["", "out"] },
  { id: "low", label: "ใกล้หมด", warn: 1, test: s => s.min > 0 && s.stock > 0 && s.stock <= s.min, set: () => ["", "low"] },
  { id: "neg", label: "ติดลบ", warn: 1, test: s => s.stock < 0, set: () => ["", "neg"] },
  { id: "noimg", label: "ไม่มีรูป", test: s => !hasImg(s), set: () => ["no", ""] },
  { id: "fix", label: "ควรแก้ไข", warn: 1, test: s => s.auditFix, set: () => ["audit:fix", ""] }
];
function pChips() {
  const box = $("#pstat"); if (!box) return;
  const im = $("#pim").value, st = $("#pst").value, none = !im && !st;
  const n = PCHIPS.map(c => S.reduce((t, s) => t + (c.test(s) ? 1 : 0), 0));
  box.innerHTML = PCHIPS.map((c, i) => {
    const [ci, cs] = c.set(), on = c.id === "all" ? none && !$("#pq").value && !$("#pg").value && !$("#pcat").value : (ci || cs) && ci === im && cs === st;
    return `<button type="button" class="${on ? "on" : ""}${c.warn && n[i] ? " warn" : ""}" data-chip="${c.id}" aria-pressed="${on}">${c.label} <b>${nf(n[i])}</b></button>`;
  }).join("");
}
function pFiltered() { return !!($("#pq").value.trim() || $("#pg").value.trim() || $("#pcat").value || $("#pim").value || $("#pst").value); }
function pApply(prune) {
  const w = POSProductSearch.words($("#pq").value), g = $("#pg").value.trim().toLowerCase(), c = $("#pcat").value, m = $("#pim").value, st = $("#pst").value; PW = w;
  const impCount = S.filter(s => s.isImp).length;
  const cb = $("#pclean");
  if (cb) {
    cb.style.display = impCount > 0 ? "" : "none";
    cb.textContent = `ล้างสินค้าซ้ำ (${impCount})`;
  }
  const ca = $("#pclearall"); if (ca) ca.style.display = isOwner() && S.length ? "" : "none";
  const pinCard = $("#pin-card"); if (pinCard) pinCard.style.display = isOwner() ? "" : "none";
  rows = POSInventoryCore.filterSkus({ skus: S, words: w, group: g, category: c, imageMode: m, productCategories: PC, stockMode: st });
  if (w.length && m !== "dup") rows = POSProductSearch.rank(rows, w);   // best match first while searching
  if (psort.key && (!w.length || psortExplicit)) rows = rows.slice().sort((a, b) => psort.dir * PSORT[psort.key](a, b));
  // A filter change must not leave hidden rows selected: bulk delete / archive would otherwise act on items the user cannot see.
  if (prune && psel.size) { const vis = new Set(rows.map(x => x.id)); [...psel].forEach(id => { if (!vis.has(id)) psel.delete(id); }); }
  const clr = $("#pclr"); if (clr) clr.style.display = pFiltered() ? "" : "none";
  const sm = $("#psortm"), sv = `${psort.key || "name"}:${psort.key ? psort.dir : 1}`; if (sm && [...sm.options].some(o => o.value === sv)) sm.value = sv;
  pChips(); syncRowHeight();
  $("#vp").scrollTop = 0; pPaint();
}
function pRow(s) {
  const stt = stockState(s), isSel = psel.has(s.id), u0 = s.units[0], extra = s.units.length > 1 ? s.units.length - 1 : 0;
  const warnTitle = s.auditFix ? esc(s.audit.filter(t => POSProductAudit.TYPES[t].level !== "info").map(t => POSProductAudit.TYPES[t].label).join(", ")) : "";
  const tags = (s.active === false ? '<span class="tag low">ปิดใช้งาน</span>' : "") + (s.isDup ? '<span class="tag low">ชื่อซ้ำ</span>' : "") + auditTags(s).replace(/^ /, "");
  const meta = `${esc(s.code)}${s.v ? " · " + esc(s.v) : ""}${s.active === false ? " · ปิดใช้งาน" : ""}${s.auditFix ? ` · <span class="low">⚠ ต้องตรวจ</span>` : ""}`;
  const stockTxt = stt && s.active !== false ? `<span class="tag st-${stt.k}">${stt.t}</span>` : "";
  return `<div class="rw ${isSel ? "s" : ""}${curEdit === s.id ? " cur" : ""}${s.active === false ? " inactive" : ""}" data-id="${s.id}" role="row" tabindex="0" aria-selected="${isSel}"><input type="checkbox" data-k="${s.id}" ${isSel ? "checked" : ""} aria-label="เลือก ${esc(s.code)}"><span class="c-th">${rowThumb(s)}</span><span class="c-code">${POSProductSearch.highlight(s.code, PW, esc)}</span><span class="c-name"><b title="${esc(s.name)}">${POSProductSearch.highlight(s.name, PW, esc)}${s.auditFix ? ` <span class="low" title="${warnTitle}">⚠</span>` : ""}</b><span class="tags">${tags}</span></span><span class="c-var">${POSProductSearch.highlight(s.v, PW, esc) || '<span class="m">—</span>'}</span><span class="c-meta">${meta}</span><span class="c-price r"><b>${fmt(u0?.p || 0)}</b>${extra ? `<small>+${extra} หน่วย</small>` : `<small>/${esc(u0?.n || s.unit)}</small>`}</span><span class="c-stock r"><b class="${stt && stt.k !== "low" ? "low" : ""}">${nf(s.stock)}</b>${stockTxt || `<small>${esc(s.unit)}</small>`}</span></div>`;
}
function pPaint() {
  const v = $("#vp"), a = Math.max(0, Math.floor(v.scrollTop / RH) - 6), b = Math.min(rows.length, Math.ceil((v.scrollTop + v.clientHeight) / RH) + 6);
  $("#sp").style.height = rows.length * RH + "px"; $("#win").style.transform = `translateY(${a * RH}px)`;
  $("#win").innerHTML = rows.slice(a, b).map(pRow).join("") || (rows.length ? "" : `<div class="empty">${S.length ? "ไม่พบสินค้าตามตัวกรอง · กด “ล้างตัวกรอง” เพื่อดูทั้งหมด" : "ยังไม่มีสินค้า กด “+ เพิ่มสินค้า” หรือ “นำเข้าไฟล์”"}</div>`);
  let vis = 0; if (psel.size) for (const x of rows) if (psel.has(x.id)) vis++;
  const all = $("#all"); all.checked = rows.length > 0 && vis === rows.length; all.indeterminate = vis > 0 && vis < rows.length;
  const hidden = psel.size - vis;
  $("#pcnt").innerHTML = `<span>แสดง ${nf(rows.length)} จาก ${nf(S.length)} รายการ · ${nf(G.size)} กลุ่ม</span><span>${psel.size ? `เลือกไว้ ${nf(psel.size)}${hidden > 0 ? ` (ซ่อนอยู่ ${nf(hidden)})` : ""}` : "แตะแถวเพื่อแก้ไข · ติ๊กช่องเพื่อเลือกหลายรายการ"}</span>`;
  $("#sel").classList.toggle("on", psel.size > 0); $("#sn").textContent = `เลือก ${psel.size} รายการ`;
  ["padd", "pimp", "pclean", "gadd", "gnew", "grem", "gdel", "gactive", "bgrid", "bset", "bunit", "bvar"].forEach(i => { if ($("#" + i)) $("#" + i).disabled = !canEdit; });
}
async function rpc(fn, args, ok) {
  const { error } = await POSApi.rpc(fn, args); if (error) return toast(error.message);
  psel.clear(); toast(ok); await load();
}
async function deleteSkusWithReport(ids, label = "ลบสินค้า") {
  const { data, error } = await POSApi.rpc("delete_skus", { p_ids: ids });
  if (error) throw error;
  const deleted = Number(data?.deleted || 0);
  const skipped = Array.isArray(data?.skipped) ? data.skipped : [];
  const preview = skipped.slice(0, 5).map(x => `${x.code}: ${x.reason}`).join(" · ");
  const more = skipped.length > 5 ? ` · และอีก ${skipped.length - 5} รายการ` : "";
  toast(`${label}: ลบได้ ${nf(deleted)} รายการ${skipped.length ? ` · ข้าม ${nf(skipped.length)} รายการ (${preview}${more})` : ""}`);
  return { deleted, skipped };
}
$("#pclean").onclick = async () => {
  const targets = S.filter(s => s.isImp);
  if (!targets.length) return toast("ไม่พบรายการสินค้า IMP ที่ซ้ำซ้อน");
  if (!confirm(`พบรายการนำเข้าซ้ำ ("สินค้า IMPxxxx") จำนวน ${targets.length} รายการ\nต้องการลบรายการที่ไม่มีประวัติออกใช่หรือไม่?\nรายการที่มีประวัติจะถูกข้ามและเก็บไว้`)) return;
  const b = $("#pclean"); b.disabled = true; b.textContent = "กำลังล้างข้อมูล...";
  try {
    const { skipped } = await deleteSkusWithReport(targets.map(s => s.id), "ล้างรายการ IMP");
    await load();
    if (skipped.length && isOwner()) await forceDeleteWithPin(skipped.map(x => x.id), `รายการ IMP ${nf(skipped.length)} รายการติดประวัติ จึงยังไม่ถูกลบ`);
  } catch (e) {
    toast("ลบไม่สำเร็จ: " + (e.message || e));
  } finally {
    b.disabled = false;
    b.textContent = "ล้างสินค้าซ้ำ";
  }
};
// ===== ตรวจสอบข้อมูลสินค้า =====
function isOwner() { return !!ME && String(ME.role || "").toUpperCase() === "OWNER"; }
function auditTags(s) {
  if (!String($("#pim").value).startsWith("audit:") || !s.audit) return "";
  return s.audit.map(t => ` <span class="tag ${POSProductAudit.TYPES[t].level === "info" ? "" : "low"}">${esc(POSProductAudit.TYPES[t].label)}</span>`).join("");
}
function auditUi() {
  if (!AUDIT) return;
  const btn = $("#paudit"), sel = $("#pim"), cur = sel.value;
  btn.textContent = AUDIT.flagged ? `ตรวจสอบข้อมูล (${nf(AUDIT.flagged)})` : "ตรวจสอบข้อมูล ✓";
  btn.className = AUDIT.errors ? "bad" : "";
  const old = sel.querySelector("#pim-audit"); if (old) old.remove();
  const og = document.createElement("optgroup"); og.id = "pim-audit"; og.label = "ตรวจสอบข้อมูล";
  const opts = [["audit:fix", `ทุกรายการที่ควรแก้ (${nf(AUDIT.flagged)})`]]
    .concat(POSProductAudit.ORDER.filter(t => AUDIT.counts[t]).map(t => [`audit:${t}`, `${POSProductAudit.TYPES[t].label} (${nf(AUDIT.counts[t])})`]));
  og.innerHTML = opts.map(([v, l]) => `<option value="${v}">${esc(l)}</option>`).join("");
  sel.appendChild(og);
  sel.value = [...sel.options].some(o => o.value === cur) ? cur : "";
  if ($("#auditp").style.display !== "none") auditPanel();
}
function auditPanel() {
  const box = $("#auditp"), T = POSProductAudit.TYPES, A = AUDIT, lvl = { error: "ต้องแก้", warn: "ควรตรวจ", info: "ข้อมูลเสริม" };
  const rows = POSProductAudit.ORDER.filter(t => A.counts[t]).map(t => {
    const extra = t === "NAME_SPACE" ? `<button data-act="fixspace" ${canEdit ? "" : "disabled"}>แก้อัตโนมัติ</button>`
      : t === "IMP_JUNK" ? `<button class="bad" data-act="cleanimp" ${canEdit ? "" : "disabled"}>ล้างสินค้าซ้ำ (IMP)</button>`
      : t === "NO_COST" || t === "NO_PRICE" ? `<button data-act="fill" ${canEdit ? "" : "disabled"}>เติมทุน/ราคาอัตโนมัติ</button>`
      : t === "NAME_HAS_VARIANT" ? `<button data-act="regroup" ${canEdit ? "" : "disabled"}>จัดกลุ่มตามชื่อ</button>` : "";
    return `<div style="padding:8px 0;border-top:1px solid var(--line)"><div class="row" style="align-items:center;gap:8px"><span class="tag ${T[t].level === "info" ? "" : "low"}">${lvl[T[t].level]}</span><b style="flex:1">${esc(T[t].label)} · ${nf(A.counts[t])}</b><button data-act="view" data-t="${t}">ดูรายการ</button>${extra}</div><div class="m sm">${esc(T[t].hint)}</div></div>`;
  }).join("");
  box.innerHTML = `<h2>ตรวจสอบข้อมูลสินค้า</h2>
  <p class="m sm">ตรวจ ${nf(A.total)} รายการ · ควรแก้ ${nf(A.flagged)} รายการ (จุดที่ต้องแก้ ${nf(A.errors)}) · กด "ดูรายการ" แล้วแตะแถวสินค้าเพื่อแก้ไข ตรวจใหม่อัตโนมัติหลังบันทึก</p>
  ${rows || '<p class="m">ไม่พบปัญหาในข้อมูลสินค้า ✓</p>'}
  <div class="row" style="margin-top:10px"><button class="pri" data-act="viewfix" ${A.flagged ? "" : "disabled"}>ดูทุกรายการที่ควรแก้</button><button class="pri" data-act="health">ตรวจสุขภาพและแก้ไขอัตโนมัติ</button><button data-act="regroup" ${canEdit ? "" : "disabled"}>จัดกลุ่มตามชื่อ</button><button data-act="dbcheck">ตรวจฐานข้อมูลจริง</button><button data-act="ledger">ตรวจสต็อกเทียบบัญชีเคลื่อนไหว</button><button data-act="recode" ${canEdit ? "" : "disabled"}>จัดรหัสสินค้าใหม่</button><button data-act="csv">ส่งออกรายงานปัญหา CSV</button><button data-act="close">ปิด</button></div>
  <div id="audit-out" style="margin-top:8px"></div>`;
}
function auditView(type) {
  $("#pim").value = type; if ($("#pim").value !== type) return toast("ไม่พบรายการในหมวดนี้");
  $("#auditp").style.display = "none"; pApply(); $("#vp").scrollIntoView({ behavior: "smooth", block: "start" });
  toast("แตะแถวสินค้าเพื่อแก้ไข");
}
function healthPanel() {
  const out = $("#audit-out"), C = AUDIT.counts, T = POSProductAudit.TYPES;
  const step = (n, title, count, desc, act, btn) => `<div class="card" style="padding:10px;margin:8px 0"><div class="row" style="justify-content:space-between;gap:8px;align-items:center"><div><b>${n}. ${title}</b> ${count ? `<span class="tag">${nf(count)} รายการ</span>` : '<span class="ok">✓ ปกติ</span>'}<div class="m sm">${desc}</div></div><button data-act="${act}" ${canEdit ? "" : "disabled"}>${btn}</button></div></div>`;
  const manual = ["NEG_STOCK", "DUP_BARCODE", "LOSS_PRICE", "BAD_BARCODE", "DUP_NAME", "NO_UNIT", "NO_NAME"].filter(t => C[t])
    .map(t => `<button data-act="view" data-t="${t}">${esc(T[t].label)} (${nf(C[t])})</button>`).join(" ");
  out.innerHTML = `<div class="card" style="padding:10px;margin-top:10px">
    <h3>ตรวจสุขภาพข้อมูลสินค้า</h3>
    <p class="m sm">ทำตามลำดับ 1 → 4 ทุกขั้นมีตัวอย่างให้ตรวจก่อนบันทึก และดาวน์โหลด CSV สำรองก่อนเปลี่ยนข้อมูล ขั้นที่ 4 ควรทำเป็นขั้นสุดท้ายเพราะเปลี่ยนรหัสสินค้า</p>
    ${step(1, "ล้างช่องว่าง/อักขระซ่อนในชื่อ", C.NAME_SPACE, "ตัดช่องว่างซ้อน/หน้า-หลัง และอักขระมองไม่เห็น", "fixspace", "แก้อัตโนมัติ")}
    ${step(2, "จัดกลุ่มตามชื่อ", C.NAME_HAS_VARIANT, "ชื่อกลุ่มไม่มีขนาด/ยี่ห้อต่อท้าย สินค้าชื่อเดียวกันรวมเป็นกลุ่มเดียว", "regroup", "จัดกลุ่มตามชื่อ")}
    ${step(3, "เติมต้นทุน/ราคาขายที่เป็น 0", (C.NO_COST || 0) + (C.NO_PRICE || 0), "ไม่มีทุน → ทุน = 80% ของราคาขาย · ไม่มีราคาขาย → ทุน + 30% (ไม่ทับค่าที่มีอยู่แล้ว)", "fill", "เติมทุน/ราคา")}
    ${step(4, "เรียงตามตัวอักษรแล้วรันรหัสใหม่", 0, "เรียงกลุ่ม ก–ฮ / A–Z รหัสกลุ่ม G0001… และรหัสสินค้า = รหัสกลุ่ม + ลำดับขนาด (เล็กไปใหญ่)", "alpha", "เรียงและรันรหัส")}
    ${manual ? `<p class="m sm">ต้องตรวจเอง (ระบบไม่เดาให้ เพราะแก้ผิดกระทบเงิน/สต็อก): ${manual}</p>` : ""}
    <div class="row" style="margin-top:8px"><button data-act="dbcheck">ตรวจฐานข้อมูลจริง (สต็อกเทียบประวัติ)</button></div>
  </div>`;
}
const money = v => Number(v || 0).toLocaleString("th-TH", { maximumFractionDigits: 2 });
function fillPanel() {
  const out = $("#audit-out"), round = !!($("#fill-round") && $("#fill-round").checked);
  const plan = POSProductHealth.planFill(S, { roundPrice: round }), st = plan.stats;
  window.POSFillPlan = plan;
  const rows = plan.items.slice(0, 40).map(i => `<tr><td>${esc(i.code)}</td><td>${esc(i.name)} ${esc(i.variant)}</td><td class="r">${i.cost != null ? `${money(i.oldCost)} → <b>${money(i.cost)}</b>` : "—"}</td><td class="m">${i.units.map(u => `${esc(u.name)}: ${money(u.oldPrice)} → <b>${money(u.price)}</b>`).join("<br>") || "—"}</td></tr>`).join("");
  out.innerHTML = `<div class="card" style="padding:10px;margin-top:10px">
    <h3>เติมต้นทุน/ราคาขายที่เป็น 0</h3>
    <p class="m sm">ไม่มีต้นทุน → ต้นทุน = 80% ของราคาขาย (ต่อหน่วยฐาน) · ไม่มีราคาขาย → ต้นทุน × ขนาดหน่วย + 30% ระบบเติมเฉพาะช่องที่ยังเป็น 0 ไม่ทับค่าที่กรอกไว้ ต้นทุนที่เติมเป็นค่าประมาณ รายงานกำไรจากสินค้านี้ต่อจากนี้จะอิงค่านั้น ควรไล่แก้เป็นต้นทุนจริงเมื่อรับสินค้าครั้งถัดไป</p>
    <label class="m sm"><input type="checkbox" id="fill-round" ${round ? "checked" : ""}> ปัดราคาขายที่เติมเป็นบาทเต็ม</label>
    ${plan.items.length ? `<p><b>เติมทุน ${nf(st.cost)} รายการ · เติมราคา ${nf(st.price)} หน่วย</b> (${nf(st.skus)} สินค้า)</p>
    <div style="overflow:auto;max-height:280px"><table class="lt"><thead><tr><th>รหัส</th><th>สินค้า</th><th>ต้นทุน</th><th>ราคาขาย</th></tr></thead><tbody>${rows}</tbody></table></div>${plan.items.length > 40 ? `<p class="m sm">แสดง 40 จาก ${nf(plan.items.length)} รายการ</p>` : ""}` : '<p class="m">ไม่มีรายการที่เติมอัตโนมัติได้ ✓</p>'}
    ${plan.skipped.length ? `<p class="low sm"><b>ต้องกรอกเอง ${nf(plan.skipped.length)} รายการ (ข้อมูลไม่พอให้คำนวณ):</b><br>${plan.skipped.slice(0, 15).map(x => `${esc(x.code)} ${esc(x.name)} ${esc(x.variant || "")} — ${esc(x.reason)}`).join("<br>")}</p>` : ""}
    <button class="bad" id="fill-apply" ${canEdit && plan.items.length ? "" : "disabled"}>ยืนยันเติมทุน/ราคา ${nf(st.skus)} สินค้า</button>
  </div>`;
  $("#fill-round").onchange = fillPanel;
  $("#fill-apply")?.addEventListener("click", applyFill);
}
async function applyFill() {
  const plan = window.POSFillPlan; if (!plan || !canEdit || !plan.items.length) return toast("ไม่มีสิทธิ์หรือไม่มีแผน");
  if (!confirm(`เติมต้นทุน ${nf(plan.stats.cost)} รายการ และราคาขาย ${nf(plan.stats.price)} หน่วย?\nระบบเติมเฉพาะช่องที่ยังเป็น 0 และดาวน์โหลด CSV สำรองก่อน`)) return;
  const b = $("#fill-apply"); if (b) b.disabled = true;
  exportProductsCsv("products_backup_before_fill_"); await new Promise(r => setTimeout(r, 800));
  const total = { cost_filled: 0, prices_filled: 0 }; let failed = "";
  for (let i = 0; i < plan.items.length; i += 300) {
    toast(`กำลังเติม ${nf(Math.min(i + 300, plan.items.length))}/${nf(plan.items.length)}`);
    const { data, error } = await POSApi.rpc("fill_missing_cost_price", { p_plan: plan.items.slice(i, i + 300).map(x => ({ sku: x.id, cost: x.cost, units: x.units.map(u => ({ id: u.id, price: u.price })) })) });
    if (error) { failed = error.message; break; }
    total.cost_filled += Number(data.cost_filled || 0); total.prices_filled += Number(data.prices_filled || 0);
  }
  window.POSFillPlan = null; await load(); fillPanel();
  toast(failed ? "เติมไม่สำเร็จ (ต้องรัน db/migrations/health-fix-recode-1.2.2.sql): " + failed : `เติมต้นทุน ${nf(total.cost_filled)} · ราคา ${nf(total.prices_filled)} หน่วย`);
}
function alphaPanel() {
  const out = $("#audit-out"), plan = POSProductHealth.alphaPlan([...G.values()], S);
  window.POSAlphaPlan = plan;
  const rows = plan.rows.slice(0, 40).map(r => `<tr><td><b>${esc(r.name)}</b></td><td>${esc(r.oldCode)} → <b>${esc(r.newCode)}</b></td><td class="r">${nf(r.count)}</td><td>${r.count ? `${esc(r.newCode)}01${r.count > 1 ? "–" + String(r.count).padStart(2, "0") : ""}` : "—"}</td></tr>`).join("");
  out.innerHTML = `<div class="card" style="padding:10px;margin-top:10px">
    <h3>เรียงตามตัวอักษรแล้วรันรหัสใหม่</h3>
    <p class="m sm">เรียงกลุ่มสินค้า ก–ฮ / A–Z (เลขในชื่อเรียงตามค่า) แล้วให้รหัสกลุ่ม G0001, G0002… รหัสสินค้าในกลุ่ม = รหัสกลุ่ม + ลำดับ 2 หลักเรียงขนาดเล็กไปใหญ่ UUID, บาร์โค้ด, สต็อก, บิล และรูปสินค้าไม่เปลี่ยน แต่ป้ายราคาหรือเอกสารที่พิมพ์ด้วยรหัสเดิมต้องพิมพ์ใหม่</p>
    <p><b>${nf(plan.rows.length)} กลุ่ม</b> · รหัสกลุ่มที่เปลี่ยน ${nf(plan.changed)}</p>
    <div style="overflow:auto;max-height:280px"><table class="lt"><thead><tr><th>ชื่อกลุ่ม</th><th>รหัสกลุ่ม</th><th>ขนาด</th><th>รหัสสินค้า</th></tr></thead><tbody>${rows}</tbody></table></div>
    ${plan.rows.length > 40 ? `<p class="m sm">แสดง 40 จาก ${nf(plan.rows.length)} กลุ่ม</p>` : ""}
    <button class="bad" id="alpha-apply" ${canEdit && plan.rows.length ? "" : "disabled"}>ยืนยันเรียงและรันรหัสใหม่ ${nf(plan.rows.length)} กลุ่ม</button>
  </div>`;
  $("#alpha-apply")?.addEventListener("click", applyAlpha);
}
async function applyAlpha() {
  const plan = window.POSAlphaPlan; if (!plan || !canEdit || !plan.order.length) return toast("ไม่มีสิทธิ์หรือไม่มีแผน");
  if (!confirm(`เรียงกลุ่มตามตัวอักษรและสร้างรหัสใหม่ ${nf(plan.order.length)} กลุ่ม?\nรหัสสินค้าเดิมจะเปลี่ยนทั้งหมด (ป้ายราคาที่พิมพ์ไว้ต้องพิมพ์ใหม่)\nบิล สต็อก บาร์โค้ด และรูปไม่เปลี่ยน ระบบดาวน์โหลด CSV สำรองก่อน`)) return;
  if (!confirm("ยืนยันอีกครั้ง: ต้องการเปลี่ยนรหัสสินค้าทั้งหมดจริงหรือไม่?")) return;
  const b = $("#alpha-apply"); if (b) b.disabled = true;
  exportProductsCsv("products_backup_before_alpha_recode_"); await new Promise(r => setTimeout(r, 800));
  try {
    const { data, error } = await POSApi.rpc("recode_alphabetical", { p_order: plan.order, p_confirm: "ยืนยันเรียงตามตัวอักษรและสร้างรหัสใหม่" });
    if (error) throw error;
    toast(`รันรหัสใหม่แล้ว ${nf(data.groups)} กลุ่ม · ${nf(data.skus)} สินค้า`);
    window.POSAlphaPlan = null; await load(); alphaPanel();
  } catch (e) { toast("รันรหัสไม่สำเร็จ (ต้องรัน db/migrations/health-fix-recode-1.2.2.sql): " + (e.message || e)); if (b) b.disabled = false; }
}
function regroupPanel() {
  const out = $("#audit-out"), plan = POSProductRegroup.plan(S, G), st = plan.stats;
  window.POSRegroupPlan = plan;
  const rows = plan.items.slice(0, 40).map(i => `<tr><td><b>${esc(i.name)}</b>${i.rename ? ' <span class="tag">เปลี่ยนชื่อ</span>' : ""}</td><td class="r">${nf(i.count)}</td><td class="m">${i.sample.map(esc).join("<br>")}</td></tr>`).join("");
  out.innerHTML = `<div class="card" style="padding:10px;margin-top:10px">
    <h3>จัดกลุ่มสินค้าตามชื่อ</h3>
    <p class="m sm">ชื่อกลุ่มใช้ชื่อสินค้าที่ตัดขนาด/ยี่ห้อ (ตามช่องขนาด) ออกจากท้ายชื่อ เช่น "ท่อ PVC 4 หุน" ช่องขนาด "4 หุน" → กลุ่ม "ท่อ PVC" ขนาด 4 หุน สินค้าที่ได้ชื่อกลุ่มเดียวกันจะรวมเป็นกลุ่มเดียว รหัสของสินค้าที่ย้ายจะต่อท้ายรหัสกลุ่มใหม่ (เรียงตามขนาดได้ด้วย "จัดรหัสสินค้าใหม่") บิล สต็อก และบาร์โค้ดไม่เปลี่ยน</p>
    ${plan.items.length ? `<p><b>รวม/เปลี่ยนชื่อ ${nf(st.items)} กลุ่ม</b> · ย้ายสินค้า ${nf(st.moved)} รายการ · เปลี่ยนชื่อกลุ่ม ${nf(st.renamed)} · ลบกลุ่มว่าง ${nf(st.groupsRemoved)}</p>
    <div style="overflow:auto;max-height:280px"><table class="lt"><thead><tr><th>ชื่อกลุ่มใหม่</th><th>จำนวนขนาด</th><th>ชื่อเดิม | ขนาด</th></tr></thead><tbody>${rows}</tbody></table></div>
    ${plan.items.length > 40 ? `<p class="m sm">แสดง 40 จาก ${nf(plan.items.length)} กลุ่ม</p>` : ""}` : '<p class="m">ไม่มีกลุ่มที่ต้องจัดใหม่ ✓</p>'}
    ${st.conflicts ? `<p class="low sm"><b>ข้าม ${nf(st.conflicts)} กลุ่มที่ต้องตรวจเอง:</b><br>${plan.conflicts.slice(0, 15).map(c => `${esc(c.name)} — ${esc(c.reason)}`).join("<br>")}</p>` : ""}
    <button class="bad" id="regroup-apply" ${canEdit && plan.items.length ? "" : "disabled"}>ยืนยันจัดกลุ่ม ${nf(st.items)} รายการ</button>
  </div>`;
  $("#regroup-apply")?.addEventListener("click", applyRegroup);
}
async function applyRegroup() {
  const plan = window.POSRegroupPlan; if (!plan || !canEdit || !plan.items.length) return toast("ไม่มีสิทธิ์หรือไม่มีแผนจัดกลุ่ม");
  if (!confirm(`จัดกลุ่มสินค้า ${nf(plan.stats.items)} กลุ่ม?\nย้ายสินค้า ${nf(plan.stats.moved)} รายการ เปลี่ยนชื่อกลุ่ม ${nf(plan.stats.renamed)} และลบกลุ่มว่าง ${nf(plan.stats.groupsRemoved)}\n\nระบบจะดาวน์โหลด CSV สำรองสินค้าก่อน บิล สต็อก และบาร์โค้ดไม่เปลี่ยน แต่รหัสของสินค้าที่ย้ายจะเปลี่ยนเป็นรหัสกลุ่มใหม่`)) return;
  const b = $("#regroup-apply"); if (b) b.disabled = true;
  exportProductsCsv("products_backup_before_regroup_");
  await new Promise(r => setTimeout(r, 800));
  const total = { items: 0, moved: 0, renamed: 0, groups_removed: 0 }; let failed = "";
  for (let i = 0; i < plan.items.length; i += 100) {
    toast(`กำลังจัดกลุ่ม ${nf(Math.min(i + 100, plan.items.length))}/${nf(plan.items.length)}`);
    const { data, error } = await POSApi.rpc("regroup_skus", { p_plan: plan.items.slice(i, i + 100).map(x => ({ target: x.target, name: x.name, ids: x.ids })) });
    if (error) { failed = error.message; break; }
    Object.keys(total).forEach(k => { total[k] += Number(data[k] || 0); });
  }
  window.POSRegroupPlan = null; await load(); regroupPanel();
  if (failed) toast("จัดกลุ่มไม่สำเร็จ (ต้องรัน db/migrations/regroup-by-name-1.2.1.sql): " + failed);
  else toast(`จัดกลุ่มแล้ว ${nf(total.items)} กลุ่ม · ย้าย ${nf(total.moved)} รายการ · ลบกลุ่มว่าง ${nf(total.groups_removed)}`);
}
function recodePanel() {
  const out = $("#audit-out");
  out.innerHTML = `<div class="card" style="padding:10px;margin-top:10px">
    <h3>จัดรหัสสินค้าใหม่</h3>
    <p class="m sm">ระบบจะเรียงตามชื่อสินค้า ก–ฮ และเรียงขนาดในกลุ่มจากเล็กไปใหญ่ (1/2 → 3/4 → 1 → 1-1/4, 4 หุน = 1/2 นิ้ว) แล้วแสดงตัวอย่าง 30 รายการให้ตรวจสอบ รหัสภายใน (UUID), บาร์โค้ด, สต็อก และประวัติเอกสารจะไม่เปลี่ยน</p>
    <div class="row"><select id="recode-mode" aria-label="รูปแบบรหัสใหม่">
      <option value="GLOBAL">เลขลำดับรวมทั้งร้าน — P000001</option>
      <option value="GROUP">แยกตามกลุ่ม เรียงตามขนาด — G000101, G000102 (รหัสกลุ่ม + ลำดับ 2 หลัก)</option>
      <option value="CATEGORY">แยกตามหมวดหมู่ — PVC-0001</option>
    </select><button class="pri" id="recode-preview">แสดงตัวอย่าง</button></div>
    <div id="recode-result" class="sm" style="margin-top:8px"></div>
  </div>`;
  $("#recode-preview").onclick = previewRecode;
}
async function previewRecode() {
  const out = $("#recode-result"), mode = $("#recode-mode").value, btn = $("#recode-preview");
  btn.disabled = true; out.textContent = "กำลังสร้างตัวอย่าง...";
  try {
    const { data, error } = await POSApi.rpc("preview_sku_recode", { p_mode: mode });
    if (error) throw error;
    const samples = Array.isArray(data?.samples) ? data.samples : [];
    window.POSRecodePreview = { mode, total: Number(data?.total || 0), samples };
    out.innerHTML = `<p><b>พบ ${nf(data.total)} รายการ</b> · ตัวอย่าง ${nf(samples.length)} รายการ</p>
      <div style="overflow:auto;max-height:260px"><table class="lt"><thead><tr><th>ชื่อสินค้า</th><th>รหัสเดิม</th><th>รหัสใหม่</th></tr></thead><tbody>${samples.map(x => `<tr><td>${esc(x.name)} ${esc(x.variant || "")}</td><td>${esc(x.old_code || "—")}</td><td><b>${esc(x.new_code)}</b></td></tr>`).join("")}</tbody></table></div>
      <p class="m sm">ตัวอย่างนี้ยังไม่เปลี่ยนข้อมูลจริง ${data.total > samples.length ? `แสดงเพียง 30 จาก ${nf(data.total)} รายการ` : ""}</p>
      <button class="bad" id="recode-apply" ${canEdit && data.total ? "" : "disabled"}>ยืนยันใช้รหัสใหม่นี้กับ ${nf(data.total)} รายการ</button>`;
    $("#recode-apply")?.addEventListener("click", applyRecode);
  } catch (e) { out.textContent = "สร้างตัวอย่างไม่ได้: " + (e.message || e); }
  finally { btn.disabled = false; }
}
async function applyRecode() {
  const preview = window.POSRecodePreview;
  if (!preview || !canEdit) return toast("ไม่มีสิทธิ์หรือไม่มีตัวอย่างรหัส");
  if (!confirm(`ยืนยันสร้างรหัสสินค้าใหม่ ${nf(preview.total)} รายการ?\n\nระบบจะเปลี่ยนเฉพาะรหัสที่แสดงในตารางสินค้า ไม่เปลี่ยน UUID, บาร์โค้ด, ยอดสต็อก, บิลเก่า, ใบรับสินค้า หรือประวัติการเคลื่อนไหว\n\nควรส่งออก CSV สำรองก่อนดำเนินการ`)) return;
  if (!confirm("ยืนยันอีกครั้ง: ต้องการบันทึกรหัสสินค้าใหม่จริงหรือไม่?")) return;
  const b = $("#recode-apply"); if (b) b.disabled = true;
  try {
    const { data, error } = await POSApi.rpc("recode_skus", { p_mode: preview.mode, p_confirm: "ยืนยันสร้างรหัสสินค้าใหม่" });
    if (error) throw error;
    toast(`สร้างรหัสใหม่สำเร็จ ${nf(data?.updated || 0)} รายการ`);
    window.POSRecodePreview = null; await load(); recodePanel();
  } catch (e) { toast("สร้างรหัสใหม่ไม่สำเร็จ: " + (e.message || e)); if (b) b.disabled = false; }
}
async function auditDatabaseIntegrity() {
  const out = $("#audit-out"); out.textContent = "กำลังตรวจข้อมูลจากฐานข้อมูล...";
  try {
    const { data, error } = await POSApi.rpc("product_integrity_check");
    if (error) throw error;
    const checks = [
      ["สินค้าไม่มีหน่วยขาย", Number(data.missing_units || 0), "NO_UNIT", "เพิ่มหน่วยขายและกำหนดราคา"],
      ["หน่วยขายราคาศูนย์/ติดลบ", Number(data.zero_price_units || 0), "NO_PRICE", "ตรวจราคาขายและแก้ในหน้าสินค้า"],
      ["สต็อกติดลบ", Number(data.negative_stock || 0), "NEG_STOCK", "ตรวจนับจริงก่อนปรับสต็อก"],
      ["บาร์โค้ดซ้ำข้ามสินค้า/หน่วย", Number(data.barcode_duplicates || 0), "DUP_BARCODE", "ตรวจบาร์โค้ดแต่ละรายการ แล้วแก้เฉพาะตัวที่ผิด"],
      ["สต็อกไม่ตรงบัญชีเคลื่อนไหว", Number(data.stock_mismatches || 0), "LEDGER", "ตรวจรายการเคลื่อนไหวก่อนปรับยอด"]
    ];
    const rows = checks.map(([label,count,type,fix]) => `<div class="row" style="padding:7px 0;border-top:1px solid var(--line);gap:8px"><b style="flex:1">${esc(label)}</b><b class="${count ? "low" : "good"}">${nf(count)}</b><span class="m sm">${esc(fix)}</span>${type === "LEDGER" ? `<button data-act="ledger">ดูรายการ</button>` : `<button data-act="viewtype" data-type="${type}">ดู/แก้รายการ</button>`}</div>`).join("");
    out.innerHTML = `<h3>ผลตรวจฐานข้อมูล</h3><p class="m sm">ตรวจ ${nf(data.sku_count || 0)} SKU · ${dateLabel(data.checked_at)} · การตรวจนี้ไม่แก้ไขหรือลบข้อมูล</p>${rows}
      ${(data.duplicate_samples || []).length ? `<details><summary>ตัวอย่างบาร์โค้ดซ้ำ</summary><pre>${esc(data.duplicate_samples.map(x => `${x.barcode} (${x.uses} จุด)`).join("\n"))}</pre></details>` : ""}
      ${(data.stock_samples || []).length ? `<details><summary>ตัวอย่างสต็อกไม่ตรง (สูงสุด 20)</summary><pre>${esc(data.stock_samples.map(x => `${x.code}: สต็อก ${x.stock} / บัญชี ${x.ledger}`).join("\n"))}</pre></details>` : ""}`;
  } catch (e) {
    out.textContent = "ตรวจฐานข้อมูลไม่ได้: " + (e.message || e) + " · หากยังไม่ได้ติดตั้ง migration 1.1.7 ให้รันไฟล์ product-catalog-maintenance-1.1.7.sql ก่อน";
  }
}
async function auditLedger() {
  const out = $("#audit-out"); out.textContent = "กำลังตรวจ...";
  const { data, error } = await POSApi.from("stock_check").select("id,code,stock,ledger").limit(200);
  if (error) { out.textContent = "ตรวจไม่ได้: " + error.message; return; }
  if (!data.length) { out.innerHTML = '<span class="m">สต็อกตรงกับบัญชีเคลื่อนไหวทุกรายการ ✓</span>'; return; }
  const by = new Map(S.map(x => [x.id, x]));
  out.innerHTML = `<p class="m sm">พบ ${nf(data.length)}${data.length === 200 ? "+" : ""} รายการที่สต็อกไม่ตรงกับบัญชีเคลื่อนไหว แตะแถวเพื่อเปิดหน้าแก้ไข แล้วใช้ "ปรับสต็อก"</p>` +
    data.map(r => `<div class="row" data-edit="${r.id}" style="gap:10px;padding:6px 0;border-top:1px solid var(--line);cursor:pointer"><span>${esc(r.code)}</span><span style="flex:1">${esc((by.get(r.id) || {}).name || "")}</span><span>สต็อก ${nf(r.stock)} / บัญชี ${nf(r.ledger)}</span></div>`).join("");
}
async function auditFixSpaces() {
  if (!canEdit) return toast("ไม่มีสิทธิ์แก้ไข");
  const fx = POSProductAudit.spaceFixes(S), total = fx.groups.length + fx.variants.length;
  if (!total) return toast("ไม่พบช่องว่างที่ต้องแก้");
  if (!confirm(`แก้ช่องว่างเกิน/อักขระซ่อนอัตโนมัติ\n• ชื่อกลุ่ม ${nf(fx.groups.length)} กลุ่ม\n• ยี่ห้อ/สี/ขนาด ${nf(fx.variants.length)} รายการ\nแก้เฉพาะช่องว่าง ตัวอักษรอื่นไม่เปลี่ยน ดำเนินการต่อหรือไม่?`)) return;
  const jobs = [...fx.groups.map(g => () => POSApi.from("products").update({ name: g.name }).eq("id", g.id)),
    ...fx.variants.map(v => () => POSApi.from("skus").update({ variant: v.variant }).eq("id", v.id))];
  let done = 0, fail = 0;
  for (let i = 0; i < jobs.length; i += 10) {
    (await Promise.all(jobs.slice(i, i + 10).map(job => job()))).forEach(r => { if (r.error) fail++; else done++; });
  }
  toast(fail ? `แก้แล้ว ${nf(done)} รายการ ไม่สำเร็จ ${nf(fail)}` : `แก้ช่องว่างแล้ว ${nf(done)} รายการ`);
  await load();
}
function auditCsv() {
  const T = POSProductAudit.TYPES, lines = [["รหัสสินค้า", "ชื่อสินค้า", "ยี่ห้อ/สี/ขนาด", "บาร์โค้ด", "ต้นทุน", "ราคาขาย", "คงเหลือ", "ปัญหาที่พบ"].join(",")];
  S.filter(x => x.audit && x.audit.length).forEach(x => lines.push([x.code, x.name, x.v, x.bc, x.cost, x.units[0]?.p || 0, x.stock, x.audit.map(t => T[t].label).join(" | ")].map(csvCell).join(",")));
  if (lines.length === 1) return toast("ไม่พบปัญหาให้ส่งออก");
  downloadCsv(`product_audit_${dstr(new Date())}.csv`, lines);
}
$("#paudit").onclick = () => {
  const box = $("#auditp"); if (!AUDIT) return toast("ยังไม่มีข้อมูลสินค้า");
  if (box.style.display === "none") { auditPanel(); box.style.display = ""; box.scrollIntoView({ behavior: "smooth", block: "nearest" }); } else box.style.display = "none";
};
$("#auditp").addEventListener("click", e => {
  const ed = e.target.closest("[data-edit]"); if (ed) { edit(ed.dataset.edit); return; }
  const b = e.target.closest("button[data-act]"); if (!b) return;
  ({ view: () => auditView("audit:" + b.dataset.t), viewfix: () => auditView("audit:fix"), ledger: auditLedger,
    fixspace: auditFixSpaces, regroup: regroupPanel, health: healthPanel, fill: fillPanel, alpha: alphaPanel, csv: auditCsv, cleanimp: () => $("#pclean").click(), close: () => { $("#auditp").style.display = "none"; } })[b.dataset.act]?.();
});

// ===== PIN ลบสินค้ารวมประวัติ (เฉพาะเจ้าของ) =====
function askDialog({ title, note, fields, okText = "ยืนยัน", danger = false }) {
  return new Promise(resolve => {
    const bg = document.createElement("div"); bg.className = "dlg-bg"; bg.setAttribute("role", "dialog"); bg.setAttribute("aria-modal", "true");
    bg.innerHTML = `<form class="card dlg"><h3>${esc(title)}</h3>${note ? `<p class="m sm">${esc(note)}</p>` : ""}${fields.map(f => `<label class="m sm" for="dlg-${f.id}">${esc(f.label)}</label><input id="dlg-${f.id}" type="password" inputmode="numeric" autocomplete="off" maxlength="12" style="width:100%">`).join("")}<div class="row" style="margin-top:12px"><button type="submit" class="${danger ? "bad" : "pri"}">${esc(okText)}</button><button type="button" data-x="1">ยกเลิก</button></div></form>`;
    const done = value => { bg.remove(); resolve(value); };
    bg.addEventListener("click", e => { if (e.target === bg || (e.target.dataset && e.target.dataset.x)) done(null); });
    bg.querySelector("form").addEventListener("submit", e => { e.preventDefault(); done(Object.fromEntries(fields.map(f => [f.id, bg.querySelector("#dlg-" + f.id).value]))); });
    document.body.appendChild(bg); bg.querySelector("input").focus();
  });
}
const pinMessage = r => r.reason === "locked" ? "PIN ถูกล็อกชั่วคราว (ใส่ผิดครบ 5 ครั้ง) ลองใหม่หลัง " + new Date(r.locked_until).toLocaleTimeString("th-TH")
  : r.reason === "no_pin" ? "ยังไม่ได้ตั้ง PIN: ไปที่ ตั้งค่า → PIN ลบสินค้า" : `PIN ไม่ถูกต้อง (เหลืออีก ${r.remaining} ครั้ง)`;
// Deletes SKUs INCLUDING their history after the owner types the PIN (checked by the database, 5 wrong tries = 15 min lock).
async function forceDeleteWithPin(ids, why) {
  if (!isOwner()) { toast("การลบรวมประวัติทำได้เฉพาะเจ้าของ (OWNER)"); return false; }
  ids = [...new Set(ids)]; if (!ids.length) return false;
  const st = await POSApi.rpc("delete_pin_status");
  if (st.error) { toast("ตรวจ PIN ไม่ได้ (ต้องรัน db/migrations/product-order-pin-images-1.2.0.sql): " + st.error.message); return false; }
  if (!st.data || !st.data.has_pin) { toast("ยังไม่ได้ตั้ง PIN ลบสินค้า: ไปที่ ตั้งค่า → PIN ลบสินค้า ก่อน"); return false; }
  if (!confirm(`${why}\n\nลบรวมประวัติ ${nf(ids.length)} รายการ?\n• บิล/ใบรับ/ใบสั่งซื้อเดิมยังอยู่ ยอดรวมไม่เปลี่ยน แต่บรรทัดของสินค้านี้จะหายไปจากเอกสาร\n• รายงานกำไรตามสินค้าจะขาดข้อมูลส่วนนี้\n• ลบแล้วกู้คืนไม่ได้ (นอกจาก Restore ไฟล์สำรอง)\n\nระบบจะดาวน์โหลด CSV สำรองสินค้าก่อน และแนะนำให้ดาวน์โหลด Full Business Backup ไว้ด้วย`)) return false;
  const a = await askDialog({ title: "ใส่ PIN เพื่อลบรวมประวัติ", note: `รายการที่จะลบ ${nf(ids.length)}`, fields: [{ id: "pin", label: "PIN (ตัวเลข 6-12 หลัก)" }], okText: "ลบรวมประวัติ", danger: true });
  if (!a) return false;
  exportProductsCsv("products_backup_before_force_delete_");
  await new Promise(r => setTimeout(r, 800));
  const total = { deleted: 0, doc_lines: 0, po_lines: 0, stock_moves: 0, documents: 0 };
  let stopped = "";
  for (let i = 0; i < ids.length; i += 500) {
    toast(`กำลังลบ ${nf(Math.min(i + 500, ids.length))}/${nf(ids.length)}`);
    const { data, error } = await POSApi.rpc("force_delete_skus", { p_ids: ids.slice(i, i + 500), p_pin: a.pin });
    if (error) { stopped = "ลบไม่สำเร็จ: " + error.message; break; }
    if (!data.ok) { stopped = pinMessage(data); break; }
    Object.keys(total).forEach(k => { total[k] += Number(data[k] || 0); });
  }
  await load();
  if (stopped) toast(stopped);
  if (total.deleted) alert(`ลบรวมประวัติเสร็จ\nลบสินค้า ${nf(total.deleted)} รายการ\nลบบรรทัดบิล/ใบรับ ${nf(total.doc_lines)} · บรรทัดใบสั่งซื้อ ${nf(total.po_lines)} · รายการสต็อก ${nf(total.stock_moves)}\nเอกสารที่ได้รับผลกระทบ ${nf(total.documents)}${stopped ? "\n\n(หยุดกลางทาง: " + stopped + ")" : ""}`);
  return total.deleted > 0;
}
$("#pin-set").onclick = async () => {
  if (!isOwner()) return toast("เฉพาะเจ้าของ (OWNER) เท่านั้น");
  const st = await POSApi.rpc("delete_pin_status");
  if (st.error) return toast("ต้องรัน db/migrations/product-order-pin-images-1.2.0.sql ก่อน: " + st.error.message);
  const has = !!(st.data && st.data.has_pin);
  const a = await askDialog({ title: has ? "เปลี่ยน PIN ลบสินค้า" : "ตั้ง PIN ลบสินค้า", note: "ตัวเลข 6-12 หลัก ใช้ยืนยันการลบสินค้ารวมประวัติ (เก็บแบบแฮชในฐานข้อมูล อ่านกลับไม่ได้)",
    fields: [...(has ? [{ id: "old", label: "PIN เดิม" }] : []), { id: "n1", label: "PIN ใหม่" }, { id: "n2", label: "ยืนยัน PIN ใหม่" }], okText: "บันทึก PIN" });
  if (!a) return;
  if (a.n1 !== a.n2) return toast("PIN ใหม่สองช่องไม่ตรงกัน");
  const { data, error } = await POSApi.rpc("set_delete_pin", { p_new: a.n1, p_old: has ? a.old : null });
  if (error) return toast(error.message);
  toast(data.ok ? "บันทึก PIN แล้ว" : pinMessage(data));
};

// ===== ล้างสินค้าทั้งหมด (เฉพาะเจ้าของ) =====
const CLEAR_PHRASE = "ล้างสินค้าทั้งหมด";
$("#pclearall").onclick = async () => {
  if (!isOwner()) return toast("เฉพาะเจ้าของ (OWNER) เท่านั้น");
  if (!S.length) return toast("ไม่มีสินค้าให้ล้าง");
  if (!confirm(`ล้างสินค้าทั้งหมด ${nf(S.length)} รายการ (${nf(G.size)} กลุ่ม)?\n\n• ระบบจะดาวน์โหลดไฟล์สำรอง CSV ให้ก่อนเริ่มลบ\n• สินค้าที่เคยอยู่ในบิล ใบรับสินค้า ใบสั่งซื้อ หรือมีการปรับสต็อก จะไม่ถูกลบ เพื่อรักษาประวัติ\n• ลบแล้วกู้คืนไม่ได้ นอกจากนำเข้าจากไฟล์สำรอง`)) return;
  const typed = prompt(`พิมพ์คำว่า "${CLEAR_PHRASE}" เพื่อยืนยัน`);
  if (typed === null) return;
  if (typed.trim() !== CLEAR_PHRASE) return toast("ยกเลิก: ข้อความยืนยันไม่ตรง");
  const b = $("#pclearall"); b.disabled = true;
  try {
    b.textContent = "กำลังสำรองไฟล์...";
    exportProductsCsv("products_backup_before_clear_");
    await new Promise(r => setTimeout(r, 800));
    let deleted = 0, kept = 0;
    for (let guard = 0; guard < 500; guard++) {
      b.textContent = `กำลังล้าง... ลบแล้ว ${nf(deleted)}`;
      const { data, error } = await POSApi.rpc("clear_all_products", { p_confirm: CLEAR_PHRASE, p_batch: 1000 });
      if (error) throw error;
      deleted += data.deleted; kept = data.kept;
      if (!data.remaining || !data.deleted) break;
    }
    alert(`ล้างสินค้าเสร็จแล้ว\nลบ ${nf(deleted)} รายการ\nคงไว้เพราะมีประวัติบิล/สต็อก ${nf(kept)} รายการ\n(ไฟล์สำรองอยู่ในโฟลเดอร์ดาวน์โหลด)`);
    if (kept > 0 && isOwner()) { await load(); await forceDeleteWithPin(S.map(s => s.id), `เหลือสินค้า ${nf(kept)} รายการที่ติดประวัติหรือถูกป้องกัน`); }
  } catch (e) {
    const missing = /could not find the function|PGRST202/i.test(e.message || "");
    alert("ล้างสินค้าไม่สำเร็จ: " + (missing ? "ฐานข้อมูลยังไม่มีฟังก์ชัน clear_all_products ให้รัน db/migrations/clear-products-1.1.5.sql (หรือ FULL-INSTALL) ใน Supabase SQL Editor ก่อน" : (e.message || e)));
  } finally {
    b.disabled = false; b.textContent = "ล้างสินค้าทั้งหมด"; await load();
  }
};

$("#gadd").onclick = () => {
  const v = $("#gt").value.trim().toLowerCase(), g = [...G.values()].find(x => x.code.toLowerCase() === v || x.name.toLowerCase() === v);
  if (!g) return toast("ไม่พบกลุ่มนี้ ใช้ปุ่มสร้างกลุ่มใหม่"); rpc("move_skus", { p_ids: [...psel], p_product: g.id }, `ย้ายเข้ากลุ่ม ${g.name} แล้ว`);
};
$("#gnew").onclick = () => { const n = $("#gt").value.trim(); if (!n) return toast("พิมพ์ชื่อกลุ่มใหม่ในช่องก่อน"); rpc("create_group", { p_name: n, p_ids: [...psel] }, `สร้างกลุ่ม ${n} แล้ว`); };
$("#grem").onclick = () => rpc("remove_from_group", { p_ids: [...psel] }, "เอาออกจากกลุ่มแล้ว");
$("#gdel").onclick = async () => {
  if (!psel.size) return;
  if (!confirm(`ลบสินค้าที่เลือก ${psel.size} รายการ?\nรายการที่ไม่มีประวัติจะถูกลบทันที ส่วนรายการที่ติดประวัติ${isOwner() ? "จะถามขอ PIN เพื่อลบรวมประวัติ" : "จะถูกข้าม (ลบรวมประวัติได้เฉพาะเจ้าของ)"}`)) return;
  const ids = [...psel];
  $("#gdel").disabled = true;
  try {
    const { skipped } = await deleteSkusWithReport(ids, "ลบสินค้า");
    psel.clear(); await load();
    if (skipped.length && isOwner()) await forceDeleteWithPin(skipped.map(x => x.id), `มี ${nf(skipped.length)} รายการที่ติดประวัติหรือถูกป้องกัน จึงยังไม่ถูกลบ`);
  } catch (e) {
    toast("ลบไม่สำเร็จ: " + (e.message || e));
  } finally { $("#gdel").disabled = false; }
};
$("#gactive").onclick = async () => {
  const selected = S.filter(s => psel.has(s.id));
  if (!selected.length) return;
  const active = !selected.every(s => s.active === false);
  const action = active ? "ปิดใช้งาน" : "เปิดใช้งาน";
  if (!confirm(`${action}สินค้า ${selected.length} รายการ?\n${active ? "สินค้าจะไม่ปรากฏในหน้าขาย แต่ประวัติและยอดสต็อกจะยังอยู่" : "สินค้าจะกลับมาแสดงในหน้าขาย"}`)) return;
  $("#gactive").disabled = true;
  try {
    const { data, error } = await POSApi.rpc("set_skus_active", { p_ids: selected.map(s => s.id), p_active: !active });
    if (error) throw error;
    toast(`${action}แล้ว ${nf(Number(data?.updated || 0))} รายการ`);
    psel.clear(); await load();
  } catch (e) { toast(`${action}ไม่สำเร็จ: ${e.message || e}`); }
  finally { $("#gactive").disabled = false; }
};
$("#gclr").onclick = () => { psel.clear(); pPaint(); };
// ===== แก้ไขสินค้าหลายรายการ =====
const rowThumb = s => isUrl(s.img) ? th(s) : '<span class="th ph" aria-hidden="true">📦</span>';
const Bulk = POSProductBulkUI.create({
  $, POSApi, toast, esc, nf, uid, load, getAll: () => S, canEdit: () => canEdit,
  onDone: focus => { psel.clear(); if (focus) { $("#pq").value = focus; $("#pim").value = ""; } pApply(); }
});
Bulk.init();
const selSkus = () => S.filter(s => psel.has(s.id));
$("#bgrid").onclick = () => Bulk.openGrid(selSkus());
$("#bset").onclick = () => Bulk.openSet(selSkus());
$("#bunit").onclick = () => Bulk.openUnits(selSkus());
$("#bvar").onclick = () => {
  const sel = selSkus(), groups = new Set(sel.map(s => s.g));
  if (groups.size !== 1) return toast(sel.length ? "เลือกสินค้าจากกลุ่มเดียวกัน หรือเปิดสินค้าแล้วกด “+ เพิ่มขนาด/แบบในกลุ่มนี้”" : "เลือกสินค้าในกลุ่มที่จะเพิ่มขนาดก่อน");
  Bulk.openVariants(sel[0]);
};
$("#bgrp").onclick = () => { const groups = new Set(selSkus().map(s => s.g)); S.forEach(s => { if (groups.has(s.g)) psel.add(s.id); }); pPaint(); };
$("#vp").addEventListener("scroll", pPaint, { passive: true }); window.addEventListener("resize", () => { syncRowHeight(); pPaint(); });
$("#win").addEventListener("click", e => {
  const k = e.target.dataset.k; if (k) { psel.has(k) ? psel.delete(k) : psel.add(k); pPaint(); return; }
  const r = e.target.closest(".rw"); if (r) edit(r.dataset.id);
});
$("#win").addEventListener("keydown", e => {   // keyboard: Enter opens the row, Space toggles its checkbox, arrows move between rows
  const r = e.target.closest && e.target.closest(".rw"); if (!r || e.target.tagName === "INPUT") return;
  if (e.key === "Enter") { e.preventDefault(); edit(r.dataset.id); }
  else if (e.key === " ") { e.preventDefault(); const id = r.dataset.id; psel.has(id) ? psel.delete(id) : psel.add(id); pPaint(); const n = $(`#win .rw[data-id="${id}"]`); if (n) n.focus(); }
  else if (e.key === "ArrowDown" || e.key === "ArrowUp") {
    e.preventDefault(); const i = rows.findIndex(x => x.id === r.dataset.id), t = rows[i + (e.key === "ArrowDown" ? 1 : -1)]; if (!t) return;
    const v = $("#vp"), top = (i + (e.key === "ArrowDown" ? 1 : -1)) * RH; if (top < v.scrollTop) v.scrollTop = top; else if (top + RH > v.scrollTop + v.clientHeight) v.scrollTop = top + RH - v.clientHeight;
    pPaint(); const n = $(`#win .rw[data-id="${t.id}"]`); if (n) n.focus();
  }
});
$("#all").addEventListener("change", e => { e.target.checked ? rows.forEach(s => psel.add(s.id)) : rows.forEach(s => psel.delete(s.id)); pPaint(); });
let tm; ["pq", "pg"].forEach(i => $("#" + i).addEventListener("input", () => { clearTimeout(tm); tm = setTimeout(() => pApply(true), 150); }));
["pcat", "pim", "pst"].forEach(i => $("#" + i).addEventListener("change", () => pApply(true)));
$("#pclr").onclick = () => { ["pq", "pg", "pcat", "pim", "pst"].forEach(i => $("#" + i).value = ""); pApply(true); };
$("#pstat").addEventListener("click", e => {
  const b = e.target.closest("[data-chip]"); if (!b) return;
  const c = PCHIPS.find(x => x.id === b.dataset.chip); if (!c) return;
  if (c.id === "all") ["pq", "pg", "pcat"].forEach(i => $("#" + i).value = "");
  const [im, st] = c.set(); $("#pim").value = im; $("#pst").value = st; pApply(true);
});
$("#psortm").addEventListener("change", e => {
  const [k, d] = e.target.value.split(":"); psort = { key: k, dir: Number(d) }; psortExplicit = true;
  document.querySelectorAll(".hd [data-sort]").forEach(x => { x.textContent = x.dataset.l + (psort.key === x.dataset.sort ? (psort.dir === 1 ? " ▲" : " ▼") : ""); });
  pApply();
});
mobileMq.addEventListener && mobileMq.addEventListener("change", () => { syncRowHeight(); pPaint(); });
document.querySelectorAll(".hd [data-sort]").forEach(h => {
  h.dataset.l = h.textContent; h.style.cursor = "pointer"; h.setAttribute("role", "button"); h.title = "กดเพื่อเรียงลำดับ";
  if (h.dataset.sort === psort.key) h.textContent = h.dataset.l + " ▲";
  h.onclick = () => {
    const k = h.dataset.sort; psortExplicit = true;
    if (psort.key !== k) psort = { key: k, dir: 1 }; else if (psort.dir === 1) psort.dir = -1; else psort = { key: "", dir: 1 };
    document.querySelectorAll(".hd [data-sort]").forEach(x => { x.textContent = x.dataset.l + (psort.key === x.dataset.sort ? (psort.dir === 1 ? " ▲" : " ▼") : ""); });
    pApply();
  };
});
$("#pq").addEventListener("keydown", e => {   // Enter on a barcode / single match opens it for editing
  if (e.key !== "Enter") return;
  const hit = BC.get(e.target.value.trim()); if (hit) return edit(hit.s.id);
  if (rows.length === 1) edit(rows[0].id);
});

// ===== เพิ่มสินค้าใหม่ด้วยตนเอง =====
$("#padd").onclick = () => {
  $("#dr").innerHTML = `<h2>เพิ่มสินค้าใหม่</h2>
  <p class="m sm">ช่องรหัสต่างๆ หากเว้นว่าง ระบบจะสร้างให้อัตโนมัติ</p>
  <label>ชื่อสินค้า *</label><input id="n_name" placeholder="เช่น น้ำดื่มสิงห์ 600 มล.">
  <label>ยี่ห้อ / สี / ขนาด</label><input id="n_var" placeholder="เช่น แพ็ค 12 ขวด">
  <div class="row">
    <div><label>รหัสสินค้า (ว่าง=อัตโนมัติ)</label><input id="n_scode" placeholder="เช่น P4357-01"></div>
    <div><label>บาร์โค้ด (ว่าง=สร้าง EAN-13 อัตโนมัติ)</label><input id="n_bc" placeholder="สแกนหรือเว้นว่าง"></div>
  </div>
  <div class="row">
    <div><label>หน่วยนับสต็อก</label><input id="n_unit" value="ชิ้น"></div>
    <div><label>หมวดหมู่</label><input id="n_cat" list="catdl" placeholder="เลือกหรือพิมพ์ชื่อใหม่"><datalist id="catdl">${CATS.map(c => `<option value="${esc(c.name)}">`).join("")}</datalist></div>
  </div>
  <div class="row">
    <div><label>ต้นทุนต่อหน่วย</label><input id="n_cost" type="number" step="any" value="0"></div>
    <div><label>ราคาขาย</label><input id="n_price" type="number" step="any" value="0"></div>
  </div>
  <div class="row">
    <div><label>สต็อกเริ่มต้น</label><input id="n_stk" type="number" step="any" value="0"></div>
    <div><label>จุดสั่งซื้อขั้นต่ำ</label><input id="n_min" type="number" step="any" value="0"></div>
  </div>
  <label>รูปภาพสินค้า (ไม่บังคับ)</label><input type="file" id="n_img" accept="image/*">
  <div class="row" style="margin-top:14px"><button class="pri" id="nsave">บันทึกสินค้า</button><button id="nclose">ปิด</button></div>`;
  $("#dr").oninput = null; $("#dr").onchange = null; editDirty = false; curEdit = null;
  $("#dr").classList.add("on");
  $("#nclose").onclick = () => $("#dr").classList.remove("on");
  $("#nsave").onclick = async () => {
    const name = $("#n_name").value.trim();
    if (!name) return toast("กรุณากรอกชื่อสินค้า");
    const b = $("#nsave"); b.disabled = true; b.textContent = "กำลังบันทึก...";
    try {
      let imgUrl = null;
      const file = $("#n_img").files[0];
      if (file) {
        const blob = await shrink(file), fname = `new-${Date.now()}.jpg`;
        const up = await sb.storage.from("product-images").upload(fname, blob, { contentType: "image/jpeg", cacheControl: "31536000" });
        if (up.error) throw up.error;
        imgUrl = sb.storage.from("product-images").getPublicUrl(fname).data.publicUrl;
      }
      const args = {
        p_group_code: null,
        p_name: name,
        p_variant: $("#n_var").value.trim(),
        p_barcode: $("#n_bc").value.trim() || null,
        p_base_unit: $("#n_unit").value.trim() || "ชิ้น",
        p_cost: parseFloat($("#n_cost").value) || 0,
        p_price: parseFloat($("#n_price").value) || 0,
        p_stock: parseFloat($("#n_stk").value) || 0,
        p_min_stock: parseFloat($("#n_min").value) || 0,
        p_category: $("#n_cat").value.trim() || null,
        p_image_url: imgUrl
      };
      const scode = $("#n_scode").value.trim() || null;
      if (scode && S.some(x => x.code.toLowerCase() === scode.toLowerCase())) {
        throw new Error("รหัสสินค้านี้มีอยู่แล้ว กรุณาใช้รหัสอื่นหรือแก้ไขสินค้ารายการเดิม");
      }
      const { data, error } = await POSApi.rpc("upsert_product_item", args);
      if (error) throw error;
      if (scode) {
        const codeResult = await POSApi.rpc("set_sku_code", { p_sku_id: data.id, p_sku_code: scode });
        if (codeResult.error) throw codeResult.error;
      }
      $("#dr").classList.remove("on");
      toast(`เพิ่มสินค้าสำเร็จ รหัส: ${data.code} · บาร์โค้ด: ${data.barcode}`);
      await load();
    } catch (e) {
      toast("ไม่สำเร็จ: " + (e.message || e));
      b.disabled = false; b.textContent = "บันทึกสินค้า";
    }
  };
};

// ===== ส่งออก CSV =====
const csvCell = v => `"${String(v ?? "").replace(/"/g, '""')}"`;
function downloadCsv(name, lines) {
  const blob = new Blob(["\uFEFF" + lines.join("\n")], { type: "text/csv;charset=utf-8;" });
  const a = document.createElement("a"); a.href = URL.createObjectURL(blob); a.download = name; a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 30000);
}
function exportProductsCsv(prefix = "products_") {
  const header = ["รหัสกลุ่ม", "รหัสสินค้า", "ชื่อสินค้า", "ยี่ห้อ/สี/ขนาด", "บาร์โค้ด", "หน่วยฐาน", "ต้นทุน", "ราคาขาย", "คงเหลือ", "ขั้นต่ำ", "หมวดหมู่", "ลิงก์รูปภาพ"];
  const lines = [header.join(",")];
  S.forEach(s => {
    const cats = [...(PC.get(s.g) || [])].map(cid => (CATS.find(c => c.id === cid) || {}).name).filter(Boolean).join("|");
    lines.push([s.gcode, s.code, s.name, s.v, s.bc, s.unit, s.cost, s.units[0]?.p || 0, s.stock, s.min, cats, s.img].map(csvCell).join(","));
  });
  downloadCsv(`${prefix}${dstr(new Date())}.csv`, lines);
}
$("#pexp").onclick = () => exportProductsCsv();

// ===== นำเข้าสินค้าและรูปภาพด้วยไฟล์ =====
let impRows = [];
$("#pimp").onclick = () => {
  impRows = [];
  $("#dr").innerHTML = `<h2>นำเข้าสินค้าและรูปภาพด้วยไฟล์</h2>
  <div class="seg" id="imp-seg">
    <button class="on" data-m="img">1. อัปโหลดรูปภาพจำนวนมาก (แนะนำ)</button>
    <button data-m="file">2. นำเข้าข้อมูลสินค้า (Excel / CSV)</button>
  </div>
  <div id="imp-img-box">
    <p class="m sm">ตั้งชื่อไฟล์รูปเป็น <b>ชื่อสินค้า</b> (เช่น <b>ท่อ PVC.jpg</b> หรือ <b>ท่อ PVC 4 หุน.jpg</b>) ระบบจับคู่กับชื่อสินค้าในฐานข้อมูล (ไม่สนตัวพิมพ์/ช่องว่าง) แล้วเก็บรูปใน Storage ด้วยรหัสภายในภาษาอังกฤษ <b>p/&lt;รหัสภายในของกลุ่ม&gt;.jpg</b> (ไม่ใช้รหัสกลุ่ม G0001 เพราะรหัสเปลี่ยนได้เมื่อรันรหัสใหม่) เพราะ Supabase ไม่รับชื่อไฟล์ภาษาไทย อัปโหลดซ้ำจะทับรูปเดิม ไม่เหลือไฟล์ค้าง</p>
    <div class="dropzone" id="img-dz">แตกไฟล์ ZIP ก่อน แล้วเลือกไฟล์รูปภาพได้พร้อมกันหลายไฟล์ (แนะนำครั้งละ 200-300 รูป)</div>
    <input type="file" id="img-f" accept="image/*" multiple style="display:none">
    <div class="row" style="margin-top:8px"><button id="img-fix" type="button">จัดชื่อรูปเดิมในฐานข้อมูลเป็นรหัสภาษาอังกฤษ</button></div>
    <div id="img-log" class="sm" style="margin-top:8px"></div>
  </div>
  <div id="imp-file-box" style="display:none">
    <p class="m sm">รองรับไฟล์ <b>.xlsx, .xls, .csv</b> (หากใส่คอลัมน์ <b>รหัสสินค้า</b> เดิม เช่น P0001-01 ระบบจะอัปเดตทับรายการเดิมโดยไม่สร้างซ้ำ)</p>
    <div class="row" style="margin-bottom:8px">
      <button id="imp-tpl">ดาวน์โหลดไฟล์ตัวอย่าง (.csv)</button>
    </div>
    <div class="dropzone" id="imp-dz">คลิกเลือกไฟล์ Excel หรือ CSV ที่นี่</div>
    <input type="file" id="imp-f" accept=".csv,.xlsx,.xls" style="display:none">
    <div id="imp-prev"></div>
    <button class="pri" id="imp-go" style="width:100%;margin-top:10px;display:none">เริ่มนำเข้าข้อมูล</button>
    <div id="imp-log" class="sm" style="margin-top:8px"></div>
  </div>
  <div class="row" style="margin-top:14px"><button id="imp-cx">ปิด</button></div>`;
  $("#dr").oninput = null; $("#dr").onchange = null; editDirty = false; curEdit = null;
  $("#dr").classList.add("on");
  $("#imp-cx").onclick = () => $("#dr").classList.remove("on");

  $("#imp-seg").onclick = e => {
    const b = e.target.closest("button[data-m]"); if (!b) return;
    document.querySelectorAll("#imp-seg button").forEach(x => x.classList.toggle("on", x === b));
    $("#imp-file-box").style.display = b.dataset.m === "file" ? "" : "none";
    $("#imp-img-box").style.display = b.dataset.m === "img" ? "" : "none";
  };

  $("#imp-tpl").onclick = () => {
    const sample = "\uFEFFรหัสสินค้า,ชื่อสินค้า,ยี่ห้อ/สี/ขนาด,บาร์โค้ด,หน่วยนับ,ต้นทุน,ราคาขาย,สต็อกเริ่มต้น,ขั้นต่ำ,หมวดหมู่,รหัสกลุ่ม\n" +
      ",กาแฟกระป๋อง เบอร์ดี้,โรบัสต้า 180 มล.,,กระป๋อง,11,15,24,6,เครื่องดื่ม,\n" +
      ",ปากกาลูกลื่น แลนเซอร์,น้ำเงิน 0.5 มม.,8851234567890,ด้าม,4.5,7,100,20,เครื่องเขียน,";
    const blob = new Blob([sample], { type: "text/csv;charset=utf-8;" });
    const a = document.createElement("a"); a.href = URL.createObjectURL(blob); a.download = "smartpos_template.csv"; a.click();
  };

  $("#imp-dz").onclick = () => $("#imp-f").click();
  $("#imp-f").onchange = async e => {
    const file = e.target.files[0]; if (!file) return;
    const buf = await file.arrayBuffer();
    const wb = XLSX.read(buf, { type: "array" });
    const ws = wb.Sheets[wb.SheetNames[0]];
    const json = XLSX.utils.sheet_to_json(ws, { defval: "" });
    impRows = json.map(r => {
      const get = (...keys) => {
        for (const k of Object.keys(r)) {
          const ck = k.trim().toLowerCase();
          if (keys.some(x => ck.includes(x))) return r[k];
        }
        return "";
      };
      return {
        sku_code: String(get("รหัสสินค้า", "sku", "code")).trim(),
        name: String(get("ชื่อสินค้า", "name", "product")).trim(),
        variant: String(get("ยี่ห้อ", "สี", "ขนาด", "variant", "รุ่น")).trim(),
        barcode: String(get("บาร์โค้ด", "barcode")).trim(),
        unit: String(get("หน่วย", "unit")).trim() || "ชิ้น",
        cost: parseFloat(get("ต้นทุน", "cost")) || 0,
        price: parseFloat(get("ราคา", "price")) || 0,
        stock: get("สต็อก", "คงเหลือ", "stock", "qty") === "" ? null : parseFloat(get("สต็อก", "คงเหลือ", "stock", "qty")),
        min: parseFloat(get("ขั้นต่ำ", "min")) || 0,
        category: String(get("หมวด", "category", "cat")).trim(),
        group_code: String(get("รหัสกลุ่ม", "group")).trim(),
        image_url: String(get("รูป", "image")).trim()
      };
    }).filter(r => r.name);

    if (!impRows.length) {
      $("#imp-prev").innerHTML = '<p class="low">ไม่พบข้อมูลสินค้าในไฟล์ (ตรวจสอบหัวคอลัมน์ "ชื่อสินค้า")</p>';
      $("#imp-go").style.display = "none";
      return;
    }
    $("#imp-prev").innerHTML = `<div class="sm" style="margin-top:8px">พบข้อมูล <b>${impRows.length}</b> รายการ (แสดงตัวอย่าง 5 รายการแรก):</div>
    <table class="imp-tbl"><tr><th>รหัสสินค้า</th><th>ชื่อสินค้า</th><th>รุ่น/ขนาด</th><th>ราคา</th><th>สต็อก</th></tr>
    ${impRows.slice(0, 5).map(r => `<tr><td>${esc(r.sku_code || "(อัตโนมัติ)")}</td><td>${esc(r.name)}</td><td>${esc(r.variant)}</td><td>${fmt(r.price)}</td><td>${r.stock ?? "-"}</td></tr>`).join("")}</table>`;
    $("#imp-go").style.display = "";
  };

  $("#imp-go").onclick = async () => {
    const b = $("#imp-go"), log = $("#imp-log");
    b.disabled = true;
    let ok = 0, fail = 0, errs = [];
    for (let i = 0; i < impRows.length; i++) {
      const r = impRows[i];
      log.innerHTML = `กำลังนำเข้า ${i + 1} / ${impRows.length} รายการ...`;
      const args = {
        p_group_code: r.group_code || null,
        p_name: r.name,
        p_variant: r.variant,
        p_barcode: r.barcode || null,
        p_base_unit: r.unit,
        p_cost: r.cost,
        p_price: r.price,
        p_stock: r.stock,
        p_min_stock: r.min,
        p_category: r.category || null,
        p_image_url: r.image_url || null
      };
      const existingSku = r.sku_code
        ? S.find(s => s.code.toLowerCase() === r.sku_code.toLowerCase())
        : null;
      if (existingSku) args.p_sku_id = existingSku.id;
      const { data, error } = await POSApi.rpc("upsert_product_item", args);
      if (error) { fail++; errs.push(`แถว ${i + 2} (${r.name}): ${error.message}`); }
      else if (r.sku_code && !existingSku) {
        const codeResult = await POSApi.rpc("set_sku_code", { p_sku_id: data.id, p_sku_code: r.sku_code });
        if (codeResult.error) { fail++; errs.push(`แถว ${i + 2} (${r.name}): ${codeResult.error.message}`); }
        else ok++;
      } else ok++;
    }
    log.innerHTML = `<b style="color:var(--ok)">นำเข้าสำเร็จ ${ok} รายการ</b>` +
      (fail ? `<br><b class="low">ไม่สำเร็จ ${fail} รายการ:</b><br><small class="low">${errs.slice(0, 10).map(esc).join("<br>")}</small>` : "");
    b.disabled = false;
    await load();
  };

  $("#img-dz").onclick = () => $("#img-f").click();
  $("#img-f").onchange = async e => {
    const files = [...e.target.files]; if (!files.length) return;
    if (!canEdit) return toast("ไม่มีสิทธิ์แก้ไข");
    const log = $("#img-log"), index = POSProductImages.buildIndex([...G.values()], S);
    let ok = 0, skip = 0; const logs = [], done = new Map();   // group id -> file that already gave it a picture in this run
    for (let i = 0; i < files.length; i++) {
      const f = files[i], m = POSProductImages.match(f.name, index);
      log.textContent = `กำลังประมวลผลรูป ${i + 1} / ${files.length} (${f.name})...`;
      if (m.status !== "ok") {
        skip++; logs.push(m.status === "ambiguous" ? `! ${esc(f.name)} — ชื่อตรงกับหลายกลุ่ม: ${esc(m.groups.map(g => `${g.name} (${g.code})`).join(", "))}` : `✗ ${esc(f.name)} — ไม่พบสินค้าชื่อนี้`);
        continue;
      }
      const dup = m.groups.find(g => done.has(g.id));
      if (dup) { skip++; logs.push(`! ${esc(f.name)} — ข้าม: ${esc(dup.name)} ได้รูปจากไฟล์ ${esc(done.get(dup.id))} ไปแล้วในรอบนี้`); continue; }
      try {
        const blob = await shrink(f), url = await putGroupImage(m.groups[0], blob);
        const r = await POSApi.from("products").update({ image_url: url }).in("id", m.groups.map(g => g.id)).select("id");
        if (r.error) throw r.error;
        if ((r.data || []).length < m.groups.length) throw new Error("บันทึกลิงก์รูปไม่ครบ (ไม่มีสิทธิ์หรือไม่พบกลุ่ม)");
        m.groups.forEach(g => done.set(g.id, f.name)); ok++;
        logs.push(`✓ ${esc(f.name)} → ${esc(m.groups.map(g => g.name).join(", "))} (${esc(m.how)}) · ${esc(POSProductImages.storageKey(m.groups[0]))}`);
      } catch (err) { skip++; logs.push(`✗ ${esc(f.name)} — อัปโหลดล้มเหลว: ${esc(err.message || err)}`); }
    }
    log.innerHTML = `<b style="color:var(--ok)">อัปโหลดและจับคู่สำเร็จ ${ok} รูป</b> · ข้าม/ไม่พบ ${skip} รูป<div style="max-height:240px;overflow:auto;margin-top:6px">${logs.join("<br>")}</div>`;
    e.target.value = "";
    await load();
  };
  $("#img-fix").onclick = async () => {
    if (!canEdit) return toast("ไม่มีสิทธิ์แก้ไข");
    const todo = POSProductImages.planRename([...G.values()]);
    if (!todo.length) return toast("รูปทุกกลุ่มใช้ชื่อรหัสภาษาอังกฤษแล้ว");
    if (!confirm(`จัดชื่อไฟล์รูป ${nf(todo.length)} กลุ่มใหม่เป็น p/<รหัสภายในของกลุ่ม>.jpg ?\nระบบจะคัดลอกรูปเดิมไปชื่อใหม่ แก้ลิงก์ในฐานข้อมูล แล้วลบไฟล์เก่าที่ไม่มีกลุ่มใดใช้แล้ว\n(ชื่อสินค้าภาษาไทยยังอยู่ในฐานข้อมูลตามเดิม)`)) return;
    const log = $("#img-log"), failed = [], oldPaths = new Set(); let n = 0, next = 0;
    const worker = async () => {
      for (;;) {
        const t = todo[next++]; if (!t) return;
        try {
          const res = await fetch(t.group.image_url); if (!res.ok) throw new Error(`โหลดรูปเดิมไม่ได้ (${res.status})`);
          const url = await putGroupImage(t.group, await res.blob());
          const r = await POSApi.from("products").update({ image_url: url }).eq("id", t.group.id).select("id");
          if (r.error) throw r.error; if (!(r.data || []).length) throw new Error("บันทึกลิงก์ไม่ได้ (ไม่มีสิทธิ์)");
          if (t.from) oldPaths.add(t.from);
        } catch (err) { failed.push(`${t.group.code} ${t.group.name}: ${err.message || err}`); }
        n++; log.textContent = `กำลังจัดชื่อรูป ${nf(n)} / ${nf(todo.length)}`;
      }
    };
    await Promise.all(Array.from({ length: 3 }, worker));
    await load();
    const stillUsed = new Set([...G.values()].map(g => POSProductImages.pathFromUrl(g.image_url)));
    const removable = [...oldPaths].filter(p => p && !stillUsed.has(p)); let removed = 0, removeErr = "";
    for (let i = 0; i < removable.length; i += 100) {
      const r = await sb.storage.from("product-images").remove(removable.slice(i, i + 100));
      if (r.error) removeErr = r.error.message; else removed += (r.data || []).length;
    }
    log.innerHTML = `<b style="color:var(--ok)">จัดชื่อรูปแล้ว ${nf(todo.length - failed.length)} กลุ่ม</b> · ลบไฟล์เก่า ${nf(removed)} ไฟล์${removeErr ? ` <span class="low">(ลบไฟล์เก่าไม่ครบ: ${esc(removeErr)})</span>` : ""}${failed.length ? `<br><b class="low">ไม่สำเร็จ ${nf(failed.length)}:</b><div class="low" style="max-height:200px;overflow:auto">${failed.slice(0, 30).map(esc).join("<br>")}</div>` : ""}`;
  };
};

// ===== แก้ไขสินค้า =====
const unitRow = (u, i, ro) => `<div class="ut" data-id="${u.id || ""}"><input value="${esc(u.n)}" placeholder="ชื่อหน่วย" ${ro}><input type="number" step="any" value="${u.r}" ${i === 0 ? "disabled" : ro}><input type="number" step="any" value="${u.p}" ${ro}>${i === 0 ? "<span></span>" : `<button class="xu" ${ro} aria-label="ลบหน่วย">×</button>`}</div>`;
let editDirty = false;
function closeEdit(force) {
  if (!force && editDirty && !confirm("มีการแก้ไขที่ยังไม่บันทึก ต้องการปิดโดยไม่บันทึกใช่หรือไม่?")) return false;
  $("#dr").classList.remove("on"); editDirty = false; curEdit = null; pPaint(); return true;
}
function auditIssuesHtml(s) {
  const T = POSProductAudit.TYPES, found = (s.audit || []);
  if (s.active === false) return '<div class="dr-issues m">สินค้านี้ปิดใช้งานอยู่ จึงไม่ถูกนับในการตรวจสอบข้อมูล (เปิดใช้งานเพื่อตรวจ)</div>';
  if (!found.length) return '<div class="dr-issues" style="border-left-color:var(--ok)">✓ ไม่พบปัญหาข้อมูลของสินค้านี้</div>';
  const hasErr = found.some(t => T[t].level === "error");
  return `<div class="dr-issues${hasErr ? " err" : ""}"><b>ผลตรวจสอบ</b>${found.map(t => `<div><span class="tag ${T[t].level === "info" ? "" : "low"}">${esc(T[t].label)}</span> <span class="m">${esc(T[t].hint)}</span></div>`).join("")}</div>`;
}
function edit(id, fromNav) {
  const s = S.find(x => x.id === id); if (!s) return;
  if (!fromNav && curEdit && curEdit !== id && editDirty && !confirm("มีการแก้ไขที่ยังไม่บันทึก ต้องการเปิดสินค้าอื่นโดยไม่บันทึกใช่หรือไม่?")) return;
  const ro = canEdit ? "" : "disabled", idx = rows.findIndex(x => x.id === id), prev = idx > 0 ? rows[idx - 1] : null, next = idx >= 0 && idx < rows.length - 1 ? rows[idx + 1] : null;
  const stt = stockState(s);
  curEdit = id; editDirty = false;
  $("#dr").innerHTML = `<div class="dr-nav"><button id="e_prev" type="button" ${prev ? "" : "disabled"} aria-label="สินค้าก่อนหน้า">‹ ก่อนหน้า</button><span class="sp">${idx >= 0 ? `${nf(idx + 1)} / ${nf(rows.length)} ตามตัวกรอง` : "ไม่อยู่ในตัวกรองปัจจุบัน"}</span><button id="e_next" type="button" ${next ? "" : "disabled"} aria-label="สินค้าถัดไป">ถัดไป ›</button></div>
  <h2>${esc(s.code)} ${s.active === false ? '<span class="tag low">ปิดใช้งาน</span>' : ""}</h2><div class="m">กลุ่ม ${esc(s.gcode)} · สต็อก <b class="${stt && stt.k !== "low" ? "low" : ""}">${nf(s.stock)}</b> ${esc(s.unit)}${stt ? ` <span class="tag st-${stt.k}">${stt.t}</span>` : ""}${s.img && !isUrl(s.img) ? ` · อ้างอิงรูปเดิม: <b>${esc(s.img)}</b>` : ""}</div>
  ${auditIssuesHtml(s)}
  <div class="row"><button id="e_addvar" ${ro}>+ เพิ่มขนาด/แบบในกลุ่มนี้</button></div><label>ชื่อกลุ่ม (มีผลกับทุกตัวในกลุ่ม)</label><input id="e_g" value="${esc(s.name)}" ${ro}>
  <label>รูปกลุ่ม (ใช้ร่วมกันทุกตัวในกลุ่ม)</label><div style="display:flex;gap:10px;align-items:center"><img id="pv" src="${isUrl(s.img) ? esc(s.img) : ""}" alt="" class="th" style="width:72px;height:72px" onerror="this.style.visibility='hidden'"><div style="flex:1"><input type="file" id="imgf" accept="image/*" ${ro}><div class="m sm" id="imgs"></div></div></div>
  <label>ยี่ห้อ/สี/ขนาด</label><input id="e_v" value="${esc(s.v)}" ${ro}><label>บาร์โค้ด</label><input id="e_b" value="${esc(s.bc)}" inputmode="numeric" ${ro}>
  <div class="row"><div><label>ต้นทุนต่อหน่วยฐาน</label><input id="e_c" type="number" min="0" step="any" inputmode="decimal" value="${s.cost}" ${ro}></div><div><label>จุดสั่งซื้อขั้นต่ำ (เตือนใกล้หมด)</label><input id="e_min" type="number" min="0" step="any" inputmode="decimal" value="${s.min}" ${ro}></div></div>
  <label>หน่วยขาย (แถวแรก = หน่วยฐาน/หน่วยนับสต็อก · อัตราส่วน = หน่วยฐานต่อ 1 หน่วยนี้)</label><div id="us">${s.units.map((u, i) => unitRow(u, i, ro)).join("")}</div>
  <div class="row"><button id="uadd" ${ro}>เพิ่มหน่วยย่อย</button><label style="margin:0;display:flex;gap:6px;align-items:center">บวกเพิ่ม %<input id="mk" type="number" value="10" style="width:64px" ${ro}></label><button id="ucalc" ${ro}>คำนวณราคาย่อย</button></div>
  <label>หมวดหมู่ของกลุ่ม</label><div id="e_cats" style="display:flex;flex-wrap:wrap;gap:8px">${CATS.map(c => `<label style="margin:0;display:flex;gap:4px;align-items:center;color:var(--ink)"><input type="checkbox" data-c="${c.id}" style="width:auto" ${(PC.get(s.g) || new Set()).has(c.id) ? "checked" : ""} ${ro}>${esc(c.name)}</label>`).join("") || '<span class="m sm">ยังไม่มีหมวดหมู่ (เพิ่มที่แท็บตั้งค่า)</span>'}</div>
  <label class="dr-check"><input id="e_act" type="checkbox" ${s.active !== false ? "checked" : ""} ${ro}> เปิดใช้งาน (แสดงในหน้าขาย)</label>
  <label>ปรับสต็อก (นับจริง เป็นหน่วยฐาน: ${esc(s.unit)})</label><div class="row"><input id="e_stk" type="number" step="any" inputmode="decimal" placeholder="จำนวนที่นับได้" ${ro}><input id="e_stkn" placeholder="เหตุผล" ${ro}><button id="e_stkb" ${ro}>ปรับสต็อก</button></div>
  <div class="row dr-foot"><button class="pri" id="esave" ${ro}>บันทึก</button>${next ? `<button id="esavenext" ${ro}>บันทึกและถัดไป ›</button>` : ""}<button id="eclose">ปิด</button></div>${canEdit ? "" : '<p class="m">บัญชีนี้ดูได้อย่างเดียว</p>'}`;
  $("#dr").classList.add("on"); $("#dr").scrollTop = 0;
  const dirty = () => { if ($("#e_g")) editDirty = true; };   // ignore events once another module has replaced the drawer
  $("#dr").oninput = dirty; $("#dr").onchange = dirty;
  $("#uadd").onclick = () => { $("#us").insertAdjacentHTML("beforeend", unitRow({ n: "", r: 1, p: 0 }, 9, "")); dirty(); };
  $("#us").onclick = e => { if (e.target.classList.contains("xu")) { e.target.closest(".ut").remove(); dirty(); } };
  $("#ucalc").onclick = () => { const R = [...$("#us").children], b = +R[0].children[2].value, m = 1 + (+$("#mk").value || 0) / 100; R.slice(1).forEach(r => r.children[2].value = Math.ceil(b * (+r.children[1].value) * m)); dirty(); };
  $("#eclose").onclick = () => closeEdit();
  $("#e_addvar").onclick = () => { if (!closeEdit()) return; Bulk.openVariants(s); };
  $("#esave").onclick = () => save(s);
  if ($("#esavenext")) $("#esavenext").onclick = () => save(s, next.id);
  $("#imgf").onchange = e => upImg(s, e.target.files[0]);
  const go = t => { if (!t) return; if (editDirty && !confirm("มีการแก้ไขที่ยังไม่บันทึก ต้องการไปสินค้าอื่นโดยไม่บันทึกใช่หรือไม่?")) return; edit(t.id, true); };
  $("#e_prev").onclick = () => go(prev); $("#e_next").onclick = () => go(next);
  // keep the row being edited visible in the (virtual) table behind the drawer
  if (idx >= 0) { const v = $("#vp"), top = idx * RH; if (top < v.scrollTop || top + RH > v.scrollTop + v.clientHeight) v.scrollTop = Math.max(0, top - RH * 2); }
  pPaint();
  $("#e_stkb").onclick = async () => {
    const v = $("#e_stk").value; if (v === "") return toast("กรอกจำนวนที่นับได้");
    if (!isFinite(parseFloat(v))) return toast("จำนวนที่นับได้ไม่ถูกต้อง");
    const { data, error } = await POSApi.rpc("adjust_stock", { p_client_id: uid(), p_sku: s.id, p_counted: parseFloat(v), p_note: $("#e_stkn").value.trim() || null });
    if (error) return toast(error.message); toast(`ปรับสต็อกแล้ว (${data.delta > 0 ? "+" : ""}${nf(data.delta)})`); closeEdit(true); await load();
  };
}
// One picture per group, always at p/<group id>.jpg (ASCII, unaffected by code renumbering). upsert replaces the old picture; ?v= defeats the long browser cache.
async function putGroupImage(group, blob) {
  const k = POSProductImages.storageKey(group);
  const up = await sb.storage.from("product-images").upload(k, blob, { contentType: "image/jpeg", cacheControl: "31536000", upsert: true });
  if (up.error) throw up.error;
  return sb.storage.from("product-images").getPublicUrl(k).data.publicUrl + "?v=" + Date.now();
}
async function shrink(file, max = 800) {
  const bmp = await createImageBitmap(file), k = Math.min(1, max / Math.max(bmp.width, bmp.height)), c = document.createElement("canvas");
  c.width = Math.round(bmp.width * k); c.height = Math.round(bmp.height * k); c.getContext("2d").drawImage(bmp, 0, 0, c.width, c.height);
  return new Promise(r => c.toBlob(r, "image/jpeg", .82));
}
async function upImg(s, file) {
  if (!file) return; const st = $("#imgs"); if (!canEdit) { st.textContent = "ไม่มีสิทธิ์แก้ไข"; return; } st.textContent = "กำลังย่อและอัปโหลด...";
  try {
    const url = await putGroupImage(G.get(s.g), await shrink(file)), r = await POSApi.from("products").update({ image_url: url }).eq("id", s.g); if (r.error) throw r.error;
    $("#pv").src = url; $("#pv").style.visibility = "visible"; st.textContent = "อัปโหลดแล้ว"; await load();
  } catch (e) { st.textContent = "ไม่สำเร็จ: " + (e.message || e); }
}
async function save(s, thenId) {
  const b = $("#esave"), b2 = $("#esavenext"); const lock = v => { b.disabled = v; if (b2) b2.disabled = v; };
  lock(true); const errs = [], chk = r => { if (r.error) errs.push(r.error.message); };
  const fail = m => { lock(false); toast(m); return false; };
  const name = $("#e_g").value.trim(), cost = $("#e_c").value.trim() === "" ? 0 : Number($("#e_c").value), min = $("#e_min").value.trim() === "" ? 0 : Number($("#e_min").value), bc = $("#e_b").value.trim(), active = $("#e_act").checked;
  const R = [...$("#us").children].map(r => ({ id: r.dataset.id, n: r.children[0].value.trim(), r: +r.children[1].value || 1, p: +r.children[2].value || 0 })).filter(u => u.n);
  if (!R.length) return fail("ต้องมีหน่วยฐานอย่างน้อย 1 หน่วย");
  if (!name) return fail("ชื่อกลุ่มสินค้าต้องไม่ว่าง");
  if (!isFinite(cost) || cost < 0) return fail("ต้นทุนต้องเป็นตัวเลขตั้งแต่ 0 ขึ้นไป");
  if (!isFinite(min) || min < 0) return fail("จุดสั่งซื้อขั้นต่ำต้องเป็นตัวเลขตั้งแต่ 0 ขึ้นไป");
  if (R.some(u => u.p < 0)) return fail("ราคาขายต้องไม่ติดลบ");
  if (R.some((u, i) => i > 0 && !(u.r > 0))) return fail("อัตราส่วนหน่วยย่อยต้องมากกว่า 0");
  const names = R.map(u => u.n.toLowerCase()); if (new Set(names).size !== names.length) return fail("ชื่อหน่วยขายซ้ำกัน กรุณาตั้งชื่อให้ต่างกัน");
  if (bc) { const dup = S.find(x => x.id !== s.id && x.active !== false && (x.bc === bc || x.units.some(u => u.bc === bc))); if (dup) return fail(`บาร์โค้ดนี้ซ้ำกับ ${dup.code} (${dup.name}) กรุณาตรวจสอบ`); }
  if (name !== s.name) chk(await POSApi.from("products").update({ name }).eq("id", s.g));
  const upd = await POSApi.from("skus").update({ variant: $("#e_v").value.trim(), barcode: bc || null, base_unit: R[0].n, cost, min_stock: min }).eq("id", s.id).select("id");
  if (upd.error) errs.push(upd.error.message); else if (!Array.isArray(upd.data) || !upd.data.length) errs.push("บันทึกสินค้าไม่สำเร็จ (ไม่มีสิทธิ์หรือไม่พบข้อมูล)");
  if (active !== (s.active !== false)) { const r = await POSApi.rpc("set_skus_active", { p_ids: [s.id], p_active: active }); if (r.error) errs.push(r.error.message); }
  const cats = [...document.querySelectorAll("#e_cats input:checked")].map(x => x.dataset.c), old = [...(PC.get(s.g) || [])];
  if (cats.length !== old.length || cats.some(c => !old.includes(c))) chk(await POSApi.rpc("set_product_categories", { p_product: s.g, p_cats: cats }));
  const keep = new Set(R.map(u => u.id).filter(Boolean));
  for (const u of s.units) if (!keep.has(u.id)) { const r = await POSApi.from("units").delete().eq("id", u.id); if (r.error) errs.push(`ลบหน่วย ${u.n} ไม่ได้ (อาจถูกใช้ในบิลแล้ว): ${r.error.message}`); }
  for (const [i, u] of R.entries()) { const row = { name: u.n, ratio: i === 0 ? 1 : u.r, price: u.p }; chk(u.id ? await POSApi.from("units").update(row).eq("id", u.id) : await POSApi.from("units").insert({ ...row, sku_id: s.id })); }
  lock(false); await load();   // reload even on partial failure so the table shows what was really saved
  if (errs.length) { toast(errs[0]); if (curEdit === s.id) edit(s.id, true); return; }
  editDirty = false; toast("บันทึกแล้ว");
  if (thenId && S.some(x => x.id === thenId)) edit(thenId, true); else closeEdit(true);
}

// ===== Feature module: system diagnostics =====
$("#wipe").onclick = () => {
  const n = ls.get("out", []).length;
  if (!confirm(n ? `มี ${n} บิลที่ยังไม่ได้ส่งขึ้นเซิร์ฟเวอร์ จะหายถ้าล้าง ต้องการล้างใช่ไหม` : "ล้างข้อมูลสินค้าที่เก็บในเครื่อง? (ต้องออนไลน์เพื่อโหลดใหม่)")) return;
  clearLocal(); location.reload();
};
$("#out").onclick = () => forceShowLogin(false);

// ===== ตัวแก้รายการสินค้า =====
// Shared shop, party and tax state used by the application bootstrap.
let PN = new Map(), SHOP = {}, VAT = 0, SUPS = [];
const dstr = d => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
const canVoid = () => POSPermissions.canVoid(ME);

// ===== Feature modules =====
const Receiving = POSReceivingFeature.create({
  $, POSApi, toast, fmt, nf, esc, r2, uid,
  getState: () => ({ S, SK, BC, PC, CATS }), picker: window.POSProductPicker, isUrl, th: rowThumb,
  getSuppliers: () => SUPS, getVAT: () => VAT, load
});
const Finance = POSFinanceFeature.create({
  $, POSApi, toast, fmt, esc, r2, uid, load,
  receivingInit: () => { if (Receiving.isInitialized()) Receiving.init(); }
});
const Reports = POSReportsFeature.create({ $, POSApi, toast, fmt, nf, esc, r2, dstr });
const Bills = POSBillsFeature.create({
  $, POSApi, toast, fmt, nf, esc, r2, uid, dstr, receipt, load,
  getState: () => ({ S, PN }), getVAT: () => VAT,
  canVoid, getME: () => ME
});
function rcvInit() { return Receiving.init(); }
function finLoad() { return Finance.load(); }
function repInit() { return Reports.init(); }
function billsInit() { return Bills.init(); }
const Categories = POSCategoriesFeature.create({
  $, POSApi, toast, load,
  getCategories: () => CATS,
  canEdit: () => canEdit
});
const System = POSSystemFeature.create({
  $, POSApi, toast, esc, nf, r2, uid, load,
  getState: () => ({ user: ME, skus: SK, skuCount: S.length, sellableCount: SK.length }),
  getMeta: () => ({ appVersion: APP_VER, projectRef: REF, customConfig: !!CFG.url, dbVersion: DBV, shopName: SHOP.name || "ยังไม่ตั้งชื่อร้าน", vatRate: VAT }),
  getPermissions: () => ({ canEdit, canVoid: canVoid() }),
  getPendingCount: () => ls.get("out", []).length,
  getFailedCount: () => ls.get("fail", []).length
});
function info() { System.info(); }
function catRender() { Categories.render(); }
System.init();
Categories.init();
const SettingsAudit = POSSettingsAudit.create({
  $,
  getMeta: () => ({ appVersion: APP_VER, dbMajor: DB_MAJOR, dbVersion: DBV, dbCompatible: window.POS_VERSION.isDatabaseCompatible(DBV), dbRequired: window.POS_VERSION.dbPatch, shopName: SHOP.name || "ยังไม่ตั้งชื่อร้าน", vatRate: VAT }),
  getConfig: () => ({ url: POSClientInstance.url, key: POSClientInstance.key })
});
SettingsAudit.init();
Sound.init();
const ShopSettings = POSShopSettings.create({
  $, POSApi, toast,
  getUser: () => ME, getShop: () => SHOP, getVatRate: () => VAT,
  onSaved: async () => {
    const context = await ShopContext.load();
    ME = context.user; DBV = context.dbVersion; VAT = context.vatRate; SHOP = { ...context.shop };
    info();
  }
});
ShopSettings.init();

// ===== แท็บ / คีย์ลัด =====
function show(t) {
  tab = t; document.querySelectorAll(".tab").forEach(x => x.classList.toggle("on", x.id === "t-" + t));
  document.querySelectorAll("nav .t").forEach(x => x.classList.toggle("on", x.dataset.t === t));
  if (t === "prod") pPaint();
  if (t === "sale") $("#q").focus();
  if (t === "set") { info(); ShopSettings.render(); }
  if (t === "rcv") rcvInit();
  if (t === "fin") finLoad();
  if (t === "bills") billsInit();
  if (t === "rep") repInit();
}
document.querySelectorAll("nav .t").forEach(b => b.onclick = () => show(b.dataset.t));
document.addEventListener("keydown", e => {
  if (e.key === "Escape" && $("#dr").classList.contains("on")) { if (curEdit && $("#e_g")) closeEdit(); else $("#dr").classList.remove("on"); return; }
  if (tab === "prod" && (e.key === "F2" || (e.key === "/" && !/^(INPUT|TEXTAREA|SELECT)$/.test((document.activeElement || {}).tagName || "")))) { e.preventDefault(); $("#pq").focus(); $("#pq").select(); return; }
  if (tab !== "sale") return;
  if (e.key === "F2") { e.preventDefault(); $("#q").focus(); }
  if (e.key === "F8") { e.preventDefault(); pay(); }
  if (e.key === "F9") { e.preventDefault(); receipt(); }
  if (e.key === "Escape") clearCart(true);
});

// ===== เข้าสู่ระบบ =====
async function start(user) {
  $("#lg").style.display = "none"; $("#app").style.display = "flex"; setView(ls.get("view", "group")); showFail();
  try {
    const context = await ShopContext.load();
    ME = context.user; DBV = context.dbVersion; VAT = context.vatRate; SHOP = { ...context.shop };
  } catch (contextError) {
    ME = null; DBV = null; VAT = 0; SHOP = {};
    banner("โหลดข้อมูลร้าน/สิทธิ์ไม่สำเร็จ: " + esc(contextError.message || contextError), "e");
  }
  canMgr = POSPermissions.canManage(ME);
  canEdit = POSPermissions.canEditStock(ME);
  $("#nav-rep").style.display = canMgr ? "" : "none";

  let c = null;
  try {
    const cached = await POSOfflineCatalog.get();
    c = cached && cached.value ? cached.value : cached;
  } catch (cacheError) { console.warn("อ่าน IndexedDB catalog ไม่สำเร็จ", cacheError); }
  if (!c) c = ls.get("cat", null); // migrate/use legacy cache when present
  if (c) { build(c); refresh(); }
  // Ask the browser to retain the offline catalog where persistent storage is supported.
  POSOfflineCatalog.requestPersistence().catch(() => false);
  if (!window.POS_VERSION.isDatabaseCompatible(DBV)) {
    banner(`ฐานข้อมูลไม่รองรับแอปเวอร์ชันนี้ (ต้องการอย่างน้อย ${esc(window.POS_VERSION.dbPatch)} และ Major ${DB_MAJOR}; พบ: ${esc(DBV || "ไม่มี")}) — สำรองข้อมูลก่อน แล้วรัน db/PATCH-1.6.8-remove-shifts.sql (ต้องผ่าน PATCH-1.6.3 มาก่อน)`, "e");
    // Prevent transactions against an older schema whose RPC contracts may differ.
    $("#app").querySelectorAll("button, input, select, textarea").forEach(el => { el.disabled = true; });
    return;
  } else if (!ME) banner('บัญชีนี้ยังไม่มีสิทธิ์ใช้งาน <button id="claim">ตั้งฉันเป็นเจ้าของคนแรก</button> (ใช้ได้ตอนยังไม่มีผู้ใช้ในระบบเท่านั้น)');
  const cb = $("#claim"); if (cb) cb.onclick = async () => { const r = await POSApi.rpc("claim_first_owner", { p_name: user.email }); if (r.error) toast(r.error.message); else location.reload(); };
  info(); ShopSettings.render();
  const ok = await load();
  if (!ok && !c) banner("โหลดสินค้าไม่ได้: " + esc(load.err || "ตรวจอินเทอร์เน็ตและสิทธิ์ผู้ใช้"), "e");
  else if (!ok) banner("ออฟไลน์ ใช้ข้อมูลสินค้าที่บันทึกไว้ในเครื่อง");
  flush(); updateSyncStatus(); startDevicePresence(); $("#q").focus();
}
$("#go").onclick = async () => {
  $("#go").disabled = true; $("#lerr").textContent = "";
  try {
    const { data, error } = await POSAuth.signIn($("#em").value.trim(), $("#pw").value);
    $("#go").disabled = false;
    if (error) return $("#lerr").textContent = "เข้าสู่ระบบไม่ได้: " + error.message;
    ls.set("email", $("#em").value.trim());
    start(data.user);
  } catch (e) {
    $("#go").disabled = false;
    $("#lerr").textContent = "เชื่อมต่อเซิร์ฟเวอร์ไม่ได้: " + (e.message || e);
  }
};
$("#pw").addEventListener("keydown", e => { if (e.key === "Enter") $("#go").click(); });

// Online/offline lifecycle: retain pending documents locally and retry only on reconnect.
window.addEventListener("online", () => {
  toast("กลับมาออนไลน์แล้ว กำลังส่งบิลค้าง");
  updateSyncStatus(); flush();
  refreshSharedData("online");
});
window.addEventListener("focus", () => { refreshSharedData("focus"); updateFamilyDevicePresence(); });
document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "visible") { refreshSharedData("visible"); updateFamilyDevicePresence(); }
});
window.addEventListener("offline", () => {
  banner("ออฟไลน์: บิลใหม่จะถูกเก็บในเครื่องและส่งเมื่อกลับมาออนไลน์", "w");
  updateSyncStatus();
});
$("#sync-refresh-btn").addEventListener("click", async () => {
  if (cart.length || POSSyncQueue.pendingCount()) return toast("กรุณาบันทึก/ส่งบิลค้าง และเคลียร์ตะกร้าก่อนตรวจข้อมูลล่าสุด");
  if (!navigator.onLine) return toast("ออฟไลน์ จึงตรวจข้อมูลจากฐานข้อมูลกลางไม่ได้");
  const ok = await refreshSharedData("manual", true);
  toast(ok ? "ตรวจและอัปเดตข้อมูลจากฐานข้อมูลกลางแล้ว" : "ยังตรวจข้อมูลไม่ได้ กรุณาลองอีกครั้ง");
});
if ("serviceWorker" in navigator && location.protocol.startsWith("http")) {
  window.addEventListener("load", () => {
    navigator.serviceWorker.register("./sw.js").catch(err => console.warn("Service worker registration failed", err));
  }, { once: true });
}

(function () {
  const info_ = $("#cinfo");
  const bad = m => { info_.textContent = m; info_.style.color = "var(--bad)"; };
  const CONNECTED = POSClientInstance.configured;
  $("#ver").textContent = "เวอร์ชัน " + APP_VER;
  $("#cu").value = CFG.url || "";
  $("#ck").value = CFG.key || "";
  // Each database remembers its own login email (namespace is per project); passwords are never stored.
  if (CONNECTED) $("#em").value = ls.get("email", "") || "";
  $("#lg-db").textContent = CONNECTED ? "ฐานข้อมูล: " + REF + " — ใช้อีเมลที่สร้างไว้ในฐานข้อมูลนี้" : "ยังไม่ได้เชื่อมต่อฐานข้อมูล";
  info_.textContent = CONNECTED ? "ตอนนี้เชื่อมต่อ: " + REF + (POSClientInstance.urlFromKey ? " (URL ตามโปรเจกต์ของคีย์)" : "") : "ใส่ Project URL และ anon/publishable key ของฐานข้อมูลที่จะใช้ แล้วกดบันทึก";
  if (!CONNECTED) {
    // First run (or after disconnecting): the database form is the only thing to do.
    $("#cfg").open = true;
    ["em", "pw", "go"].forEach(id => { $("#" + id).disabled = true; });
    setTimeout(() => $("#cu").focus(), 50);
  }
  if (initCfgErr) bad("ค่าฐานข้อมูลที่บันทึกไว้ในเครื่องใช้ไม่ได้ กรุณากรอก Project URL และคีย์ใหม่");

  $("#csave").onclick = () => {
    const result = POSClientInstance.save($("#cu").value, $("#ck").value);
    if (result.error) return bad(result.error);
    location.hash = ""; location.reload();
  };
  $("#creset").onclick = () => { POSClientInstance.clear(); POSAuth.clearLocalSession(); location.hash = ""; location.reload(); };
  $("#chdb").onclick = () => forceShowLogin(true);
  if (location.hash === "#db") $("#cfg").open = true;
})();

POSAuth.onStateChange(event => {
  if (event === "SIGNED_OUT") {
    ShopContext.reset(); ME = null; SHOP = {}; VAT = 0; DBV = null; if (deviceHeartbeatTimer) { clearInterval(deviceHeartbeatTimer); deviceHeartbeatTimer = null; }
    $("#app").style.display = "none";
    $("#lg").style.display = "block";
    $("#lerr").textContent = "เซสชันสิ้นสุดแล้ว กรุณาเข้าสู่ระบบใหม่";
  }
});

POSAuth.getSession().then(({ data }) => {
  if (data && data.session && location.hash !== "#db") start(data.session.user);
}).catch(error => {
  $("#lerr").textContent = "ตรวจสอบเซสชันไม่ได้: " + (error.message || error);
});

// Full business backup, integrity validation and guarded transactional restore.
if (window.POSBackup) {
  window.POSBackup.init({ api: POSApi, getContext: () => ({ dbVersion: DBV, role: ME?.role || null }) });
}
