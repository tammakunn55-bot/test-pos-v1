/* Supabase browser client setup and public-key configuration validation.
   There is no built-in database: until a Project URL + anon/publishable key is saved on this device,
   the app stays in "unconfigured" mode and shows the database setup form instead of connecting. */
(function (global) {
  "use strict";
  const URL_PATTERN = /^https:\/\/[a-z0-9-]+\.supabase\.co$/i;

  function create({ supabaseLibrary, api, storage = global.localStorage }) {
    // The key decides the project: a legacy anon JWT carries its project ref, so the URL is derived from it.
    // sb_publishable_ keys carry no ref, so those still need an explicit URL.
    function keyInfo(rawKey) {
      let payload = null;
      try { payload = JSON.parse(atob(String(rawKey || "").trim().split(".")[1].replace(/-/g, "+").replace(/_/g, "/"))); } catch (_) {}
      const role = payload && payload.role ? payload.role : null;
      const ref = payload && typeof payload.ref === "string" && /^[a-z0-9-]+$/i.test(payload.ref) ? payload.ref.toLowerCase() : null;
      return { role, ref };
    }
    function resolveUrl(urlInput, keyInput) {
      const info = keyInfo(keyInput);
      if (info.role === "anon" && info.ref) return { url: `https://${info.ref}.supabase.co`, fromKey: true };
      return { url: String(urlInput || "").trim().replace(/\/+$/, ""), fromKey: false };
    }

    let config = {};
    try { config = JSON.parse(storage.getItem("pos1:config")) || {}; } catch (_) { config = {}; }
    const savedKey = String(config.key || "").trim();
    const resolved = resolveUrl(config.url, savedKey);
    let url = resolved.url, key = savedKey, urlFromKey = resolved.fromKey;
    let configError = false, client = null;

    if (url || key) {
      // Something was saved: it must be usable, otherwise report it and fall back to the setup form.
      if (!URL_PATTERN.test(url) || !key) configError = true;
      else {
        try { client = supabaseLibrary.createClient(url, key); api.bind(client); }
        catch (_) { configError = true; client = null; }
      }
    }
    const configured = !!client;
    if (!configured) { url = ""; key = ""; urlFromKey = false; }

    // Inert stand-in so the login screen can run without a database; every data call is refused.
    const notConnected = () => { throw new Error("ยังไม่ได้เชื่อมต่อฐานข้อมูล"); };
    const idleClient = Object.freeze({
      auth: Object.freeze({
        getSession: async () => ({ data: { session: null }, error: null }),
        signOut: async () => ({ error: null }),
        signInWithPassword: async () => ({ data: null, error: { message: "ยังไม่ได้เชื่อมต่อฐานข้อมูล กรุณาใส่ Project URL และคีย์ก่อน" } }),
        onAuthStateChange: () => ({ data: { subscription: { unsubscribe() {} } } })
      }),
      from: notConnected, rpc: notConnected, storage: Object.freeze({ from: notConnected })
    });

    const projectRef = configured ? (url.split("//")[1] || "").split(".")[0] : "unconfigured";
    const namespace = "pos1:" + projectRef + ":";

    function validate(urlInput, keyInput) {
      const cleanKey = String(keyInput || "").trim();
      const role = keyInfo(cleanKey).role;
      if (/^sb_secret_/.test(cleanKey) || role === "service_role") return { error: "นี่คือคีย์ลับ (service_role/secret) ห้ามใช้ในหน้าเว็บ ใช้ anon หรือ publishable key เท่านั้น" };
      if (!/^sb_publishable_/.test(cleanKey) && role !== "anon") return { error: "คีย์ไม่ถูกต้อง ต้องเป็น anon หรือ publishable key" };
      const result = resolveUrl(urlInput, cleanKey);
      if (!URL_PATTERN.test(result.url)) return { error: "URL ต้องเป็นรูปแบบ https://xxxx.supabase.co (publishable key ต้องระบุ URL เอง)" };
      return { url: result.url, key: cleanKey, urlFromKey: result.fromKey };
    }
    function save(urlInput, keyInput) {
      const result = validate(urlInput, keyInput);
      if (result.error) return result;
      try { storage.setItem("pos1:config", JSON.stringify({ url: result.url, key: result.key })); }
      catch (_) { return { error: "บันทึกในเครื่องไม่ได้" }; }
      return { ok: true };
    }
    function clear() {
      try { storage.removeItem("pos1:config"); return true; } catch (_) { return false; }
    }
    return Object.freeze({ client: configured ? client : idleClient, configured, url, key,
      config: Object.freeze({ ...config }), projectRef, namespace,
      configError, urlFromKey, hasCustomConfig: configured, validate, save, clear });
  }
  global.POSClient = Object.freeze({ create });
})(window);
