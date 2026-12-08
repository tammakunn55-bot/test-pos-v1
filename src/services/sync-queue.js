/* Durable local queue for sales documents. Server post_doc idempotency is authoritative. */
(() => {
  const create = storage => {
    const read = key => {
      const value = storage.get(key, []);
      return Array.isArray(value) ? value : [];
    };
    const write = (key, value) => {
      if (storage.set(key, value) !== true) {
        throw new Error("บันทึกคิวบิลในเครื่องไม่สำเร็จ (พื้นที่จัดเก็บอาจเต็ม) กรุณาสำรองข้อมูล/เพิ่มพื้นที่ก่อนลองใหม่");
      }
    };
    return Object.freeze({
      enqueue(document) {
        if (!document || !document.cid) throw new Error("Queued document must have a client id");
        const pending = read("out");
        if (!pending.some(item => item && item.cid === document.cid)) {
          pending.push(document);
          write("out", pending);
        }
        return document.cid;
      },
      peek() { return read("out")[0] || null; },
      pending() { return read("out"); },
      pendingCount() { return read("out").length; },
      ack(clientId) {
        const pending = read("out");
        const index = pending.findIndex(item => item && item.cid === clientId);
        if (index < 0) return false;
        pending.splice(index, 1);
        write("out", pending);
        return true;
      },
      reject(document, errorMessage) {
        if (!document || !document.cid) throw new Error("Cannot reject a document without client id");
        const failed = read("fail");
        if (!failed.some(item => item && item.doc && item.doc.cid === document.cid)) {
          failed.push({ at: document.at, tot: document.tot, err: String(errorMessage || "Unknown error"), doc: document });
          // Persist the recovery copy before removing the pending copy.
          write("fail", failed);
        }
        this.ack(document.cid);
      },
      failed() { return read("fail"); },
      retryFailed(index) {
        const failed = read("fail");
        const item = failed[index];
        if (!item || !item.doc || !item.doc.cid) return false;
        const pending = read("out");
        // Two localStorage keys cannot be committed atomically. Persist the pending
        // copy first; if removing the failed copy then fails, both copies may remain,
        // but the shared CID keeps the server-side post idempotent and retry is safe.
        if (!pending.some(doc => doc && doc.cid === item.doc.cid)) {
          pending.push(item.doc);
          write("out", pending);
        }
        failed.splice(index, 1);
        write("fail", failed);
        return true;
      },
      clearFailed() { write("fail", []); }
    });
  };
  window.POSSyncQueue = Object.freeze({ create });
})();
