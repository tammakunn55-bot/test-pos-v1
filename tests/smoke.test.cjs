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
  assert.equal(version.isDatabaseCompatible('1.2.5'), true);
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
  assert.match(sw, /smart-pos-shell-v1\.7\.0-noshift-db1/);
  assert.match(sw, /assets\/icons\/icon-192\.png/);
});

test('database SQL contains guards for return source, payment range and settlement serialization', () => {
  const sql = fs.readFileSync('db/FULL-INSTALL-1.6.3.sql', 'utf8');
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

test('product editor validates input and refuses silent zero-row updates', () => {
  const js = fs.readFileSync('src/app.js', 'utf8');
  assert.match(js, /บาร์โค้ดนี้ซ้ำกับ/);
  assert.match(js, /ราคาขายต้องไม่ติดลบ/);
  assert.match(js, /min_stock: min/);
  assert.match(js, /\.select\("id"\);\s*\n\s*if \(upd\.error\)/);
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
