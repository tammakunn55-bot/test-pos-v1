/* Service Worker ของ SMART-POS (ค่าเริ่มต้น) — ตัวแปร BUILD / PRECACHE ถูกเติมตอน `vite build`
   ถ้าคุณมี sw.js เดิมที่ปรับแต่งไว้ ให้ผสานเอง: ต้อง precache ไฟล์ใน ./js/ และ ./assets/ ด้วย */
const BUILD = "ad639b82b8";
const CACHE = 'smartpos-' + BUILD;
const PRECACHE = ["./","./assets/index-BoaiDZLE.css","./icon-192.png","./icon-512.png","./icon.svg","./index.html","./js/00-debug-overlay.js","./js/01-splash-timeout.js","./js/02-ui-hub.js","./js/03-core-app.js","./js/04-sql-compat-bridge.js","./js/05-enterprise-repair.js","./js/06-shift-cash-drawer.js","./js/07-product-export.js","./js/08-data-health-check.js","./js/09-backup-restore.js","./js/10-sync-queue-pin.js","./js/11-offline-readiness.js","./js/12-activity-log.js","./js/13-reports.js","./js/14-shelf-map.js","./js/15-location-picker.js","./js/16-success-animation.js","./js/17-zone-stock-count.js","./js/18-users-permissions.js","./js/19-session-token.js","./js/20-pvc-sizes.js","./js/21-internal-barcode.js","./js/22-sound-voice-settings.js","./js/23-multi-receive.js","./js/24-product-photo.js","./js/25-reorder-suggest.js","./js/26-pick-po.js","./js/27-keyboard-shortcuts.js","./js/28-cut-pipe.js","./js/29-printer-notify-stocktake.js","./js/30-health-fixer.js","./js/31-image-matcher.js","./manifest.webmanifest","https://fonts.googleapis.com/css2?family=Sarabun:wght@300;400;500;600;700;800&display=swap","https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.45.4"];

self.addEventListener('install', (e) => {
  e.waitUntil(
    caches.open(CACHE)
      .then((c) => Promise.all(PRECACHE.map((u) => {
        const cross = /^https?:/i.test(u);
        return c.add(new Request(u, cross ? { mode: 'no-cors' } : { cache: 'reload' })).catch(() => { });   // ไฟล์ไหนโหลดไม่ได้ไม่ทำให้ติดตั้งล้ม
      })))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener('activate', (e) => {
  e.waitUntil(
    caches.keys()
      .then((ks) => Promise.all(ks.filter((k) => k.startsWith('smartpos-') && k !== CACHE).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener('fetch', (e) => {
  const r = e.request;
  if (r.method !== 'GET') return;
  const u = new URL(r.url);
  // API ของ Supabase (ข้อมูลสด/ยืนยันตัวตน) ไม่เก็บแคช — ให้แอปจัดการออฟไลน์เองด้วยคิวซิงก์
  if (/\.supabase\.co$/i.test(u.hostname) && !u.pathname.startsWith('/storage/v1/object/public')) return;

  if (r.mode === 'navigate') {   // หน้าเว็บ: ลองเน็ตก่อน (ได้เวอร์ชันใหม่) ไม่มีเน็ตใช้ของในแคช
    e.respondWith(
      fetch(r).then((res) => { const cp = res.clone(); caches.open(CACHE).then((c) => c.put('./index.html', cp)); return res; })
        .catch(() => caches.match('./index.html').then((h) => h || caches.match('./')))
    );
    return;
  }
  // ไฟล์คงที่ (js/css/ฟอนต์/CDN): ใช้แคชก่อน ไม่มีค่อยโหลดแล้วเก็บ
  e.respondWith(
    caches.match(r).then((hit) => hit || fetch(r).then((res) => {
      if (res && (res.ok || res.type === 'opaque')) { const cp = res.clone(); caches.open(CACHE).then((c) => c.put(r, cp)); }
      return res;
    }))
  );
});
