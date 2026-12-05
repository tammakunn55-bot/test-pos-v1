/* Supabase authentication lifecycle. Authorization remains enforced by RLS/RPC on the server. */
(function (global) {
  "use strict";
  function create({ client, storage = global.localStorage } = {}) {
    if (!client || !client.auth) throw new Error("Supabase auth client is required");
    return Object.freeze({
      signIn(email, password) {
        const cleanEmail = String(email || "").trim();
        if (!cleanEmail || !String(password || "")) {
          return Promise.resolve({ data: null, error: { message: "กรุณากรอกอีเมลและรหัสผ่าน" } });
        }
        return client.auth.signInWithPassword({ email: cleanEmail, password: String(password) });
      },
      getSession() { return client.auth.getSession(); },
      signOut() { return client.auth.signOut(); },
      onStateChange(callback) {
        if (typeof callback !== "function") throw new TypeError("callback must be a function");
        const result = client.auth.onAuthStateChange((event, session) => callback(event, session));
        const subscription = result && result.data && result.data.subscription;
        return () => { if (subscription && typeof subscription.unsubscribe === "function") subscription.unsubscribe(); };
      },
      clearLocalSession() {
        try {
          const keys = [];
          for (let i = 0; i < storage.length; i += 1) {
            const key = storage.key(i);
            if (key && (key.startsWith("sb-") || key.includes("supabase.auth"))) keys.push(key);
          }
          keys.forEach(key => storage.removeItem(key));
          return { ok: true };
        } catch (error) { return { ok: false, error }; }
      }
    });
  }
  global.POSAuthService = Object.freeze({ create });
})(window);
