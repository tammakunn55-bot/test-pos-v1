const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

function loadScript(file, context = {}) {
  vm.runInNewContext(fs.readFileSync(file, 'utf8'), context, { filename: file });
  return context;
}

test('database compatibility rejects missing, malformed, old and wrong-major versions', () => {
  const ctx = loadScript('src/config/version.js', { window: {} });
  const version = ctx.window.POS_VERSION;
  assert.equal(version.isDatabaseCompatible('1.2.4'), false);   // 1.2.4 still has the shift tables/RPCs and the old backup table list
  assert.equal(version.isDatabaseCompatible('1.2.5'), false);
  assert.equal(version.isDatabaseCompatible('1.2.6'), true);
  assert.equal(version.isDatabaseCompatible('1.2.3'), false);
  assert.equal(version.isDatabaseCompatible('1.1.9'), false);
  assert.equal(version.isDatabaseCompatible('2.0.0'), false);
  assert.equal(version.isDatabaseCompatible(null), false);
  assert.equal(version.isDatabaseCompatible('bad'), false);
});

test('sync queue deduplicates enqueue and retry keeps the same client id', () => {
  const data = new Map();
  const storage = {
    get(key, fallback) { return data.has(key) ? structuredClone(data.get(key)) : fallback; },
    set(key, value) { data.set(key, structuredClone(value)); return true; }
  };
  const ctx = loadScript('src/services/sync-queue.js', { window: {} });
  const queue = ctx.window.POSSyncQueue.create(storage);
  const doc = { cid: 'test-cid-1', total: 120 };
  queue.enqueue(doc);
  queue.enqueue(doc);
  assert.equal(queue.pendingCount(), 1);
  queue.reject(doc, 'offline');
  assert.equal(queue.pendingCount(), 0);
  assert.equal(queue.failed().length, 1);
  assert.equal(queue.retryFailed(0), true);
  assert.equal(queue.pendingCount(), 1);
  assert.equal(queue.peek().cid, 'test-cid-1');
  assert.equal(queue.failed().length, 0);
});

test('release metadata and service worker cache are aligned', () => {
  const manifest = JSON.parse(fs.readFileSync('manifest.webmanifest', 'utf8'));
  assert.equal(manifest.icons.length, 2);
  for (const icon of manifest.icons) assert.equal(fs.existsSync(icon.src.replace(/^\.\//, '')), true);
  const sw = fs.readFileSync('sw.js', 'utf8');
  assert.match(sw, /smart-pos-shell-v1\.7\.5-image-fix1-db1/);
  assert.match(sw, /assets\/icons\/icon-192\.png/);
});

test('database SQL contains guards for return source, payment range and settlement serialization', () => {
  const sql = fs.readFileSync('db/FULL-INSTALL-1.7.0.sql', 'utf8');
  assert.match(sql, /การคืนสินค้าต้องอ้างอิงใบขายต้นทาง/);
  assert.match(sql, /p_paid < 0 or p_paid > v_tot/);
  assert.match(sql, /pg_advisory_xact_lock\(hashtextextended\(p_batch, 0\)\)/);
  assert.match(sql, /from parties where id = p_party for update/);
  assert.match(sql, /delete_pin_state' for update/);
});

test('system health check is read-only and does not post or void test documents', () => {
  const source = fs.readFileSync('src/features/system/system.js', 'utf8');
  assert.match(source, /อ่านอย่างเดียว ไม่สร้างบิล ไม่ปรับสต็อก/);
  assert.doesNotMatch(source, /POSApi\.rpc\("post_doc"/);
  assert.doesNotMatch(source, /POSApi\.rpc\("void_doc"/);
});

test('sound module is optional and does not require external audio files', () => {
  const ctx = loadScript('src/features/system/sound.js', { window: {} });
  assert.equal(typeof ctx.window.POSSound.create, 'function');
});

test('system diagnostics use server-side integrity RPC and clearly bound document history', () => {
  const source = fs.readFileSync('src/features/system/system.js', 'utf8');
  assert.match(source, /POSApi\.rpc\("product_integrity_check"\)/);
  assert.match(source, /limit\(5000\)/);
  assert.match(source, /ไม่ใช่ประวัติทั้งหมด/);
  assert.match(source, /คิวบิลส่งไม่สำเร็จ/);
  assert.doesNotMatch(source, /POSApi\.rpc\("post_doc"/);
  assert.doesNotMatch(source, /POSApi\.rpc\("void_doc"/);
});

test('system diagnostics always restore the run button and render errors safely', () => {
  const source = fs.readFileSync('src/features/system/system.js', 'utf8');
  assert.match(source, /finally\s*\{/);
  assert.match(source, /esc\(x\.title\)/);
  assert.match(source, /if \(running\) return/);
});

test('inventory filter stock modes are mutually consistent (out / low / neg / has)', () => {
  const ctx = loadScript('src/features/inventory/inventory-core.js', { window: {} });
  const mk = (id, stock, min) => ({ id, code: id, gcode: 'g', name: id, g: id, t: id, stock, min, img: '' });
  const skus = [mk('a', -2, 5), mk('b', 0, 5), mk('c', 3, 5), mk('d', 9, 5), mk('e', 4, 0)];
  const ids = mode => ctx.window.POSInventoryCore.filterSkus({ skus, words: [], group: '', category: '', imageMode: '', productCategories: new Map(), stockMode: mode }).map(x => x.id);
  assert.deepEqual(ids('out'), ['a', 'b']);
  assert.deepEqual(ids('neg'), ['a']);
  assert.deepEqual(ids('low'), ['c']);
  assert.deepEqual(ids('has'), ['c', 'd', 'e']);
  assert.equal(ids('').length, 5);
});

test('product table row height is owned by one source (JS sets --rh, CSS does not override it)', () => {
  const css = fs.readFileSync('assets/styles/app.css', 'utf8'), js = fs.readFileSync('src/app.js', 'utf8');
  assert.match(css, /\.rw\{height:var\(--rh,56px\)/);
  assert.doesNotMatch(css, /#t-prod \.rw\{min-height/);
  assert.match(js, /setProperty\("--rh"/);
  assert.match(js, /RH = mobileMq\.matches \? 72 : 56/);
});

test('product editor validates input and delegates writes to the atomic server RPC', () => {
  const js = fs.readFileSync('src/app.js', 'utf8');
  assert.match(js, /บาร์โค้ดนี้ซ้ำกับ/);
  assert.match(js, /ราคาขายต้องเป็นตัวเลขตั้งแต่ 0 ขึ้นไป/);
  assert.match(js, /min_stock: min/);
  assert.match(js, /POSApi\.rpc\("save_product_editor"/);
  assert.match(js, /Number\.isFinite\(u\.r\)/);
});

test('return form never builds an unquoted numeric attribute selector (it throws and keeps the save button disabled)', () => {
  const js = fs.readFileSync('src/features/bills/bills.js', 'utf8');
  assert.doesNotMatch(js, /\[data-k=" \+/);
  assert.match(js, /data-k="\$\{index\}"/);
  assert.match(js, /ใบขายนี้คืนครบแล้ว/);
});

test('shared stock logic: "need" mode = out + low + negative, and every screen uses the one picker', () => {
  const ctx = loadScript('src/features/inventory/inventory-core.js', { window: {} });
  const core = ctx.window.POSInventoryCore;
  const mk = (stock, min) => ({ stock, min });
  assert.equal(core.stockMatch('need', mk(0, 0)), true);
  assert.equal(core.stockMatch('need', mk(-1, 0)), true);
  assert.equal(core.stockMatch('need', mk(5, 5)), true);
  assert.equal(core.stockMatch('need', mk(6, 5)), false);
  assert.equal(core.stockMatch('need', mk(3, 0)), false);
  assert.equal(core.stockState(mk(0, 5)).k, 'out');
  const rcv = fs.readFileSync('src/features/receiving/receiving.js', 'utf8'), html = fs.readFileSync('index.html', 'utf8');
  assert.match(rcv, /picker\.create/);
  assert.match(html, /id="rv-pick"/); assert.match(html, /id="po-pick"/);
  assert.match(html, /product-picker\.js/);
  assert.match(fs.readFileSync('sw.js', 'utf8'), /product-picker\.js/);
});

test('IMP-import cleanup feature is fully removed (button, audit type, filter, handlers)', () => {
  const all = ['src/app.js', 'index.html', 'src/features/products/product-audit.js', 'src/features/inventory/inventory-core.js'].map(f => fs.readFileSync(f, 'utf8')).join('\n');
  assert.doesNotMatch(all, /pclean|IMP_JUNK|isImp|cleanimp|IMPxxxx/);
});

test('shift (open/close) feature is removed from the client', () => {
  assert.equal(fs.existsSync('src/features/shifts/shifts.js'), false);
  const all = ['src/app.js', 'index.html', 'sw.js', 'src/features/bills/bills.js', 'src/features/finance/finance.js', 'assets/styles/app.css'].map(f => fs.readFileSync(f, 'utf8')).join('\n');
  assert.doesNotMatch(all, /shbar|loadShift|getShift|hasOpenShift|POSShiftFeature|shifts\.js/);
});

test('database scripts: shifts removed from the full install; patch rewrites functions BEFORE dropping anything', () => {
  const full = fs.readFileSync('db/FULL-INSTALL-1.7.0.sql', 'utf8'), patch = fs.readFileSync('db/PATCH-1.7.0-remove-shifts.sql', 'utf8');
  const beforeCleanup = full.slice(0, full.indexOf('-- ===== ลบระบบกะ'));
  assert.doesNotMatch(beforeCleanup, /shift/i);
  const at = text => patch.indexOf(text);
  assert.ok(at('create or replace function post_doc(') > 0 && at('create or replace function post_doc(') < at('drop table if exists public.shifts'));
  assert.ok(at('create or replace function settle_party(') < at('alter table public.docs'));
  assert.ok(at('ฟังก์ชันเหล่านี้ยังอ้างอิงกะ') < at('drop table if exists public.shifts'));
  assert.match(patch, /grant execute on function public\.restore_business_backup\(jsonb\) to authenticated/);
  assert.doesNotMatch(fs.readFileSync('src/features/settings/backup.js', 'utf8'), /"shifts"/);
});

function loadAuditPanel(overrides = {}) {
  const ctx = { window: {}, document: { createElement: () => ({}) } };
  vm.createContext(ctx);
  for (const file of ['src/features/products/product-audit.js', 'src/features/products/product-audit-panel.js']) {
    vm.runInContext(fs.readFileSync(file, 'utf8'), ctx, { filename: file });
  }
  ctx.POSProductAudit = ctx.window.POSProductAudit;   // the panel reads it as a global, like the browser does
  const els = {
    '#paudit': { textContent: '', className: '' },
    '#pim': { value: '', options: [], querySelector: () => null, appendChild(group) { this.options = [...group.innerHTML.matchAll(/value="([^"]+)"/g)].map(m => ({ value: m[1] })); } },
    '#auditp': { style: { display: 'none' }, innerHTML: '', scrollIntoView() {}, addEventListener(type, fn) { this.click = fn; } }
  };
  const calls = { toast: [], edit: [] };
  const state = { S: [], G: new Map(), AUDIT: null, canEdit: false };
  const panel = ctx.window.POSProductAuditPanel.create({
    $: selector => els[selector], POSApi: {}, toast: message => calls.toast.push(message), esc: String, nf: String,
    load() {}, edit: id => calls.edit.push(id), pApply() {}, csvCell: String, downloadCsv() {}, dstr: String, exportProductsCsv() {},
    getState: () => state, ...overrides
  });
  return { panel, els, calls, state };
}

test('audit panel reads the catalogue through getState() at call time, never a captured copy', () => {
  const { panel, els, state } = loadAuditPanel();
  panel.auditUi();                                   // no audit yet: must leave the button alone
  assert.equal(els['#paudit'].textContent, '');
  state.AUDIT = { flagged: 3, errors: 1, counts: { NO_PRICE: 2 } };
  panel.auditUi();
  assert.equal(els['#paudit'].textContent, 'ตรวจสอบข้อมูล (3)');
  assert.equal(els['#paudit'].className, 'bad');
  assert.deepEqual(els['#pim'].options.map(o => o.value), ['audit:fix', 'audit:NO_PRICE']);
  state.AUDIT = { flagged: 0, errors: 0, counts: {} };   // app.js reassigns AUDIT on every load
  panel.auditUi();
  assert.equal(els['#paudit'].textContent, 'ตรวจสอบข้อมูล ✓');
  assert.equal(els['#paudit'].className, '');
});

test('audit panel tags show only inside an audit filter, and its buttons are wired by init()', () => {
  const { panel, els, calls, state } = loadAuditPanel();
  const sku = { audit: ['NO_PRICE'] };
  assert.equal(panel.auditTags(sku), '');
  els['#pim'].value = 'audit:NO_PRICE';
  assert.match(panel.auditTags(sku), /class="tag low"/);
  assert.equal(panel.auditTags({}), '');
  panel.init();
  els['#paudit'].onclick();                          // no data yet
  assert.deepEqual(calls.toast, ['ยังไม่มีข้อมูลสินค้า']);
  els['#auditp'].style.display = '';
  const click = (selector, dataset) => els['#auditp'].click({ target: { closest: s => (s === selector ? { dataset } : null) } });
  click('[data-edit]', { edit: 'sku-1' });
  assert.deepEqual(calls.edit, ['sku-1']);
  click('button[data-act]', { act: 'close' });
  assert.equal(els['#auditp'].style.display, 'none');
  state.AUDIT = { flagged: 0, errors: 0, counts: {} };
  assert.doesNotThrow(() => els['#paudit'].onclick());
});

test('audit panel is split out of app.js and loaded before it (page and service worker)', () => {
  const app = fs.readFileSync('src/app.js', 'utf8'), html = fs.readFileSync('index.html', 'utf8'), sw = fs.readFileSync('sw.js', 'utf8');
  assert.doesNotMatch(app, /function (auditPanel|auditView|healthPanel|fillPanel|alphaPanel|regroupPanel|recodePanel|auditLedger|auditFixSpaces|auditCsv)\b/);
  assert.match(app, /POSProductAuditPanel\.create\(/);
  for (const text of [html, sw]) {
    const at = name => text.indexOf(`product-${name}.js`);
    assert.ok(at('audit') > 0 && at('audit') < at('audit-panel') && at('audit-panel') < text.indexOf('app.js'));
  }
});

test('product import drawer: opens, resets the editor, switches tabs and refuses to import nothing', async () => {
  const ctx = { window: {}, document: { querySelectorAll: () => [] }, confirm: () => false, XLSX: {} };
  ctx.window = ctx;
  vm.createContext(ctx);
  for (const file of ['src/features/products/product-images.js', 'src/features/products/product-import.js']) {
    vm.runInContext(fs.readFileSync(file, 'utf8'), ctx, { filename: file });
  }
  const els = {}, make = () => ({ innerHTML: '', textContent: '', disabled: false, style: { display: 'none' }, classList: { add() {}, remove() {}, toggle() {} } });
  const $ = selector => (els[selector] ??= make());
  let resets = 0;
  ctx.POSProductImport.create({
    $, POSApi: {}, sb: {}, toast() {}, esc: String, nf: String, fmt: String, load() {}, putGroupImage() {}, shrink() {},
    resetDrawer: () => { resets++; }, getState: () => ({ S: [], G: new Map(), canEdit: true })
  }).init();
  $('#pimp').onclick();
  assert.equal(resets, 1);
  assert.match($('#dr').innerHTML, /id="imp-seg"/);
  const seg = mode => $('#imp-seg').onclick({ target: { closest: () => ({ dataset: { m: mode } }) } });
  seg('file');
  assert.deepEqual([$('#imp-file-box').style.display, $('#imp-img-box').style.display], ['', 'none']);
  seg('img');
  assert.deepEqual([$('#imp-file-box').style.display, $('#imp-img-box').style.display], ['none', '']);
  await $('#imp-go').onclick();
  assert.match($('#imp-log').innerHTML, /นำเข้าสำเร็จ 0 รายการ/);
  assert.equal($('#imp-go').disabled, false);
});

test('product import is split out of app.js, loaded before it, and the editor reset has one owner', () => {
  const app = fs.readFileSync('src/app.js', 'utf8'), html = fs.readFileSync('index.html', 'utf8'), sw = fs.readFileSync('sw.js', 'utf8');
  assert.doesNotMatch(app, /#pimp|#imp-|#img-/);
  assert.match(app, /POSProductImport\.create\(/);
  assert.equal(app.split('editDirty = false; curEdit = null;').length - 1, 2);   // resetDrawer() itself + the unsaved-changes close path
  for (const text of [html, sw]) assert.ok(text.indexOf('product-import.js') > 0 && text.indexOf('product-import.js') < text.indexOf('app.js'));
});


test('offline startup can use a previously verified context but downgrades permissions to cashier', () => {
  const source = fs.readFileSync('src/app.js', 'utf8');
  assert.match(source, /const cachedContext = !navigator\.onLine \? ls\.get\("offlineContext", null\) : null/);
  assert.match(source, /role: "CASHIER", flags: \[\], active: true/);
  assert.match(source, /ออฟไลน์: ใช้ข้อมูลสินค้าในเครื่องและสิทธิ์ขายแบบจำกัด/);
});

test('release uses the current full-install SQL for database guard regression checks', () => {
  assert.equal(fs.existsSync('db/FULL-INSTALL-1.7.0.sql'), true);
  const sql = fs.readFileSync('db/FULL-INSTALL-1.7.0.sql', 'utf8');
  assert.match(sql, /การคืนสินค้าต้องอ้างอิงใบขายต้นทาง/);
  assert.match(sql, /pg_advisory_xact_lock\(hashtextextended\(p_batch, 0\)\)/);
});


test('missing selling prices use configurable markup on base cost and unit ratio without overwriting existing prices', () => {
  const ctx = loadScript('src/features/products/product-regroup.js', { window: {} });
  loadScript('src/features/products/product-health.js', ctx);
  const plan = ctx.window.POSProductHealth.planFill([
    { id: 'sku1', code: 'P1', name: 'สินค้า', cost: 100, active: true, units: [
      { id: 'u1', n: 'ชิ้น', r: 1, p: 0 },
      { id: 'u2', n: 'แพ็ค', r: 2, p: 250 },
      { id: 'u3', n: 'ลัง', r: 5, p: 0 }
    ] }
  ], { markupPct: 20 });
  assert.equal(plan.stats.price, 2);
  assert.equal(JSON.stringify(plan.items[0].units.map(u => [u.id, u.price])), JSON.stringify([['u1', 120], ['u3', 600]]));
  assert.throws(() => ctx.window.POSProductHealth.planFill([], { markupPct: 501 }), /0 ถึง 500/);
});


test('category hierarchy is included in catalog SQL and offline filters include descendants', () => {
  const sql = fs.readFileSync('db/FULL-INSTALL-1.7.0.sql', 'utf8');
  assert.match(sql, /parent_id uuid references categories\(id\) on delete set null/);
  assert.match(sql, /'parent_id', parent_id/);
  const core = loadScript('src/features/inventory/inventory-core.js', { window: {}, Set });
  const coreSet = Set;
  const skus = [{ id:'s1', g:'p1', gcode:'', name:'one', t:'one', stock:1, min:0, img:'' }, { id:'s2', g:'p2', gcode:'', name:'two', t:'two', stock:1, min:0, img:'' }];
  const pc = new Map([['p1', new Set(['main'])], ['p2', new Set(['child'])]]);
  const result = core.window.POSInventoryCore.filterSkus({ skus, words:[], group:'', category:new coreSet(['main','child']), imageMode:'', productCategories:pc, stockMode:'' });
  assert.equal(result.length, 2);
});


test('product editor writes through one atomic RPC and does not issue partial client-side table writes', () => {
  const js = fs.readFileSync('src/app.js', 'utf8');
  const start = js.indexOf('async function save(s, thenId)');
  const end = js.indexOf('// ===== Feature module: system diagnostics =====', start);
  const editor = js.slice(start, end);
  assert.match(editor, /POSApi\.rpc\("save_product_editor"/);
  assert.doesNotMatch(editor, /POSApi\.from\("(products|skus|units)"\)\.(update|insert|delete)/);
  const full = fs.readFileSync('db/FULL-INSTALL-1.7.0.sql', 'utf8');
  const patch = fs.readFileSync('db/PATCH-1.7.5-production-hardening.sql', 'utf8');
  for (const sql of [full, patch]) {
    assert.match(sql, /create or replace function (public\.)?save_product_editor\(/);
    assert.match(sql, /grant execute on function public\.save_product_editor\(uuid,text,text,text,text,numeric,numeric,boolean,jsonb,uuid\[\]\) to authenticated/);
    assert.match(sql, /หน่วยนี้มีประวัติในบิล\/ใบสั่งซื้อ จึงเปลี่ยนชื่อหรืออัตราส่วนไม่ได้/);
    assert.match(sql, /ลบหน่วยขายไม่ได้ เพราะมีประวัติในบิลหรือใบสั่งซื้อ/);
  }
});

test('category hierarchy trigger serializes parent selection and enforces only two levels', () => {
  const full = fs.readFileSync('db/FULL-INSTALL-1.7.0.sql', 'utf8');
  const patch = fs.readFileSync('db/PATCH-1.7.5-production-hardening.sql', 'utf8');
  for (const sql of [full, patch]) {
    assert.match(sql, /for update;\s*if not found then\s*raise exception 'เลือกหมวดหมู่หลักที่ถูกต้อง/);
    assert.match(sql, /หมวดหมู่ที่มีหมวดย่อยอยู่แล้ว ไม่สามารถย้ายไปเป็นหมวดย่อยได้/);
  }
});


test('purchase-order creation is idempotent and locks SKU/unit rows against concurrent unit edits', () => {
  const full = fs.readFileSync('db/FULL-INSTALL-1.7.0.sql', 'utf8');
  const patch = fs.readFileSync('db/PATCH-1.7.5-production-hardening.sql', 'utf8');
  for (const sql of [full, patch]) {
    assert.match(sql, /pg_advisory_xact_lock\(hashtextextended\(p_client_id, 0\)\)/);
    assert.ok(sql.indexOf("can_do('STOCK_ADJ') then raise exception 'ไม่มีสิทธิ์สั่งซื้อ'") < sql.indexOf('if found then return jsonb_build_object(\'id\', po.id'));
    assert.match(sql, /from (public\.)?skus where id = \(l->>'sku_id'\)::uuid for update/);
    assert.match(sql, /from (public\.)?units where id = nullif\(l->>'unit_id', ''\)::uuid and sku_id = sk.id for update/);
  }
});


test('offline bill flush keeps queued bills on rejected network calls and only acknowledges confirmed server documents', () => {
  const js = fs.readFileSync('src/app.js', 'utf8');
  const start = js.indexOf('async function flush()');
  const end = js.indexOf('function showFail()', start);
  const flush = js.slice(start, end);
  assert.match(flush, /if \(busy \|\| !navigator\.onLine \|\| !ME\)/);
  assert.match(flush, /catch \(networkError\)/);
  assert.match(flush, /บิลยังอยู่ในคิว/);
  assert.match(flush, /if \(!data \|\| !data\.doc_no\)/);
  assert.ok(flush.indexOf('if (!data || !data.doc_no)') < flush.indexOf('POSSyncQueue.ack(d.cid)'));
});


test('offline checkout blocks credit sales and cached-stock overselling before queuing a bill', () => {
  const js = fs.readFileSync('src/app.js', 'utf8');
  const start = js.indexOf('async function pay()');
  const end = js.indexOf('async function flush()', start);
  const pay = js.slice(start, end);
  assert.match(pay, /if \(method === "CREDIT"\)[\s\S]*?return;/);
  assert.match(pay, /cart\.filter\(line => line\.q \* line\.u\.r > line\.s\.stock\)/);
  assert.ok(pay.indexOf('if (shortages.length)') < pay.indexOf('POSSyncQueue.enqueue(doc)'));
});


test('app compatibility gate requires schema 1.2.6 and SQL paths set it after the new RPCs exist', () => {
  const version = fs.readFileSync('src/config/version.js', 'utf8');
  const full = fs.readFileSync('db/FULL-INSTALL-1.7.0.sql', 'utf8');
  const patch = fs.readFileSync('db/PATCH-1.7.5-production-hardening.sql', 'utf8');
  assert.match(version, /dbPatch: "1\.2\.6"/);
  for (const sql of [full, patch]) {
    const marker = sql.lastIndexOf('1.2.6');
    assert.ok(marker > 0);
    assert.match(sql.slice(marker - 100, marker), /schema_version/);
    assert.ok(sql.indexOf('save_product_editor(') < marker);
  }
});


test('product thumbnail renderer supports canonical Storage URL with one legacy fallback', () => {
  const ctx = loadScript('src/core/runtime.js', {
    window: { crypto: { randomUUID: () => 'test-id' } },
    document: {},
    localStorage: { getItem() { return null; }, setItem() {}, removeItem() {} }
  });
  const runtime = ctx.window.POSRuntime.create({ document: {}, storage: { getItem() { return null; }, setItem() {}, removeItem() {} } });
  const html = runtime.th({ code: 'G001', img: 'https://example.supabase.co/storage/v1/object/public/product-images/p/abc.jpg', imgFallback: 'https://example.supabase.co/storage/v1/object/public/product-images/old.jpg' });
  assert.match(html, /src="https:\/\/example\.supabase\.co\/storage/);
  assert.match(html, /data-fallback="https:\/\/example\.supabase\.co\/storage/);
  assert.match(html, /this\.dataset\.fallback=''/);
});
