"use strict";
// ชื่อแคชผูกกับเวอร์ชันใน version.js: แก้เวอร์ชันที่เดียว → sw.js ตรวจพบการเปลี่ยน (importScripts ถูกเทียบไบต์ด้วย) → ติดตั้งแคชใหม่
importScripts("./src/config/version.js");
const CACHE_NAME = "smart-pos-shell-v" + self.POS_VERSION.app;
const SHELL = [
  "./",
  "./index.html",
  "./manifest.webmanifest",
  "./assets/icons/icon-192.png",
  "./assets/icons/icon-512.png",
  "./assets/icons/apple-touch-icon.png",
  "./assets/styles/app.css",
  "./src/config/version.js",
  "./src/config/env.js",
  "./src/services/api.js",
  "./src/services/client.js",
  "./src/services/auth.js",
  "./src/core/permissions.js",
  "./src/core/runtime.js",
  "./src/core/shop-context.js",
  "./src/services/sync-queue.js",
  "./src/services/offline-catalog.js",
  "./src/features/sales/sales-core.js",
  "./src/features/search/product-search.js",
  "./src/features/products/product-images.js",
  "./src/features/products/product-regroup.js",
  "./src/features/products/product-health.js",
  "./src/features/products/product-audit.js",
  "./src/features/products/product-bulk.js",
  "./src/features/products/product-bulk-ui.js",
  "./src/features/inventory/inventory-core.js",
  "./src/features/receiving/receiving.js",
  "./src/features/finance/finance.js",
  "./src/features/shifts/shifts.js",
  "./src/features/reports/reports.js",
  "./src/features/bills/bills.js",
  "./src/features/categories/categories.js",
  "./src/features/system/system.js",
  "./src/features/settings/settings-audit.js",
  "./src/features/settings/shop-settings.js",
  "./src/features/settings/backup.js",
  "./src/app.js"
];
const CDN = [
  "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.45.4/dist/umd/supabase.js",
  "https://cdn.sheetjs.com/xlsx-0.20.3/package/dist/xlsx.full.min.js"
];

self.addEventListener("install", event => {
  event.waitUntil((async () => {
    const cache = await caches.open(CACHE_NAME);
    // "reload" bypasses the HTTP cache (e.g. GitHub Pages max-age) so a new version never stores old files
    await cache.addAll(SHELL.map(url => new Request(url, { cache: "reload" })));
    // Cache vendor scripts when CORS permits; failure must not block app-shell install.
    await Promise.all(CDN.map(async url => {
      try {
        const response = await fetch(url, { mode: "cors", cache: "reload" });
        if (response.ok) await cache.put(url, response);
      } catch (_) {}
    }));
    await self.skipWaiting();
  })());
});
self.addEventListener("activate", event => {
  event.waitUntil((async () => {
    const keys = await caches.keys();
    await Promise.all(keys.filter(key => key.startsWith("smart-pos-shell-") && key !== CACHE_NAME).map(key => caches.delete(key)));
    await self.clients.claim();
  })());
});
self.addEventListener("fetch", event => {
  const request = event.request;
  if (request.method !== "GET") return;
  const url = new URL(request.url);
  if (url.origin !== self.location.origin && !CDN.includes(request.url)) return;
  if (request.mode === "navigate") {
    event.respondWith((async () => {
      try {
        const fresh = await fetch(request);
        if (fresh.ok) { const cache = await caches.open(CACHE_NAME); cache.put("./index.html", fresh.clone()); }   // ไม่เก็บหน้า error/captive portal
        else { const old = await caches.match("./index.html"); if (old) return old; }
        return fresh;
      } catch (_) {
        return (await caches.match("./index.html")) || Response.error();
      }
    })());
    return;
  }
  event.respondWith((async () => {
    const cached = await caches.match(request);
    if (cached) return cached;
    try {
      const fresh = await fetch(request);
      if (fresh.ok && (url.origin === self.location.origin || CDN.includes(request.url))) {
        const cache = await caches.open(CACHE_NAME);
        cache.put(request, fresh.clone());
      }
      return fresh;
    } catch (_) {
      return cached || Response.error();
    }
  })());
});
