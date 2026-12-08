/* Shared browser runtime primitives. Keep this module free of feature/business logic. */
(function (global) {
  "use strict";
  function create(options = {}) {
    const namespace = String(options.namespace || "pos1:");
    const doc = options.document || document;
    const store = options.storage || localStorage;
    const cryptoApi = options.crypto || global.crypto;
    const $ = selector => doc.querySelector(selector);
    const r2 = value => Math.round((+value + Number.EPSILON) * 100) / 100;
    const nf = value => (+value).toLocaleString("th-TH", { maximumFractionDigits: 2 });
    const fmt = value => r2(value || 0).toLocaleString("th-TH", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
    const esc = value => String(value ?? "").replace(/[&<>\"]/g, char => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[char]));
    const uid = () => cryptoApi && cryptoApi.randomUUID ? cryptoApi.randomUUID()
      : "10000000-1000-4000-8000-100000000000".replace(/[018]/g, char => (char ^ (cryptoApi && cryptoApi.getRandomValues ? cryptoApi.getRandomValues(new Uint8Array(1))[0] : Math.random() * 256) & 15 >> char / 4).toString(16));
    const storage = Object.freeze({
      get(key, fallback) { try { return JSON.parse(store.getItem(namespace + key)) ?? fallback; } catch (_) { return fallback; } },
      set(key, value) { try { store.setItem(namespace + key, JSON.stringify(value)); return true; } catch (_) { return false; } },
      remove(key) { try { store.removeItem(namespace + key); return true; } catch (_) { return false; } }
    });
    function clearLocal() {
      try { Object.keys(store).filter(key => key.startsWith(namespace)).forEach(key => store.removeItem(key)); }
      catch (_) { /* Storage may be disabled or quota-restricted. */ }
    }
    const isUrl = value => /^https?:\/\//i.test(value || "");
    const imgBase = value => {
      if (!value) return "";
      const file = String(value).split("/").pop().split("?")[0];
      return file.replace(/\.[^.]+$/, "").trim().toLowerCase();
    };
    const th = item => isUrl(item.img)
      ? `<img class="th" src="${esc(item.img)}"${isUrl(item.imgFallback) ? ` data-fallback="${esc(item.imgFallback)}"` : ""} alt="" loading="lazy" onerror="if(this.dataset.fallback){const f=this.dataset.fallback;this.dataset.fallback='';this.src=f;}else{this.style.visibility='hidden'}">`
      : `<span class="th ph">${esc(item.code)}</span>`;
    return Object.freeze({ $, r2, nf, fmt, esc, uid, ls: storage, clearLocal, isUrl, imgBase, th });
  }
  global.POSRuntime = Object.freeze({ create });
})(window);
