/* Durable offline catalog cache. IndexedDB is used for catalog snapshots so a full
   localStorage (often occupied by settings/queues) does not disable offline product lookup. */
(function (global) {
  "use strict";
  const create = (options = {}) => {
    const indexedDBApi = options.indexedDB || global.indexedDB;
    const namespace = String(options.namespace || "pos1:default:");
    const dbName = "smart-pos-catalog-" + namespace.replace(/[^a-z0-9_-]/gi, "_").slice(0, 80);
    const storeName = "snapshots";
    let opening = null;
    function open() {
      if (!indexedDBApi) return Promise.reject(new Error("IndexedDB ไม่พร้อมใช้งาน"));
      if (opening) return opening;
      opening = new Promise((resolve, reject) => {
        let request;
        try { request = indexedDBApi.open(dbName, 1); } catch (error) { reject(error); opening = null; return; }
        request.onupgradeneeded = () => {
          const db = request.result;
          if (!db.objectStoreNames.contains(storeName)) db.createObjectStore(storeName);
        };
        request.onsuccess = () => {
          const db = request.result;
          db.onversionchange = () => db.close();
          resolve(db);
        };
        request.onerror = () => { opening = null; reject(request.error || new Error("เปิด IndexedDB ไม่สำเร็จ")); };
        request.onblocked = () => { opening = null; reject(new Error("IndexedDB ถูกบล็อกโดยแท็บอื่น")); };
      });
      return opening;
    }
    async function run(mode, action) {
      const db = await open();
      return new Promise((resolve, reject) => {
        let tx, result;
        try {
          tx = db.transaction(storeName, mode);
          const store = tx.objectStore(storeName);
          result = action(store);
          tx.oncomplete = () => resolve(result && result.result !== undefined ? result.result : result);
          tx.onerror = tx.onabort = () => reject(tx.error || new Error("บันทึก IndexedDB ไม่สำเร็จ"));
        } catch (error) { reject(error); }
      });
    }
    return Object.freeze({
      get: async () => {
        const db = await open();
        return new Promise((resolve, reject) => {
          const tx = db.transaction(storeName, "readonly");
          const request = tx.objectStore(storeName).get("catalog");
          request.onsuccess = () => resolve(request.result || null);
          request.onerror = () => reject(request.error || new Error("อ่านสำเนาสินค้าไม่สำเร็จ"));
        });
      },
      set: value => run("readwrite", store => store.put({ value, savedAt: Date.now() }, "catalog")).then(() => true),
      clear: () => run("readwrite", store => store.delete("catalog")).then(() => true),
      requestPersistence: async () => {
        try {
          if (global.navigator && global.navigator.storage && global.navigator.storage.persist) {
            return await global.navigator.storage.persist();
          }
        } catch (_) {}
        return false;
      }
    });
  };
  global.POSOfflineCatalog = Object.freeze({ create });
})(window);
