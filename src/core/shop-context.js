/* Single-shop runtime context shared by all authorized family accounts/devices.
   Reads the existing settings table and `me` RPC; there is no shop_id or tenant scope. */
(function (global) {
  "use strict";
  const parseValue = value => {
    if (typeof value !== "string") return value;
    try { return JSON.parse(value); } catch (_) { return value; }
  };
  function create({ POSApi }) {
    let state = Object.freeze({ user: null, shop: Object.freeze({}), vatRate: 0, dbVersion: null });
    async function load() {
      const [meResult, settingsResult] = await Promise.all([
        POSApi.rpc("me"),
        POSApi.from("settings").select("key,value")
      ]);
      if (meResult.error) throw meResult.error;
      if (settingsResult.error) throw settingsResult.error;
      const settings = Object.fromEntries((settingsResult.data || []).map(row => [row.key, parseValue(row.value)]));
      const user = meResult.data && meResult.data.id ? meResult.data : null;
      const shopValue = parseValue(settings.shop);
      const shop = shopValue && typeof shopValue === "object" && !Array.isArray(shopValue) ? { ...shopValue } : {};
      const rawVat = Number(settings.vat_rate ?? 0);
      const vatInvalid = settings.vat_rate != null && !(Number.isFinite(rawVat) && rawVat >= 0 && rawVat <= 1);
      const vatRate = vatInvalid ? 0 : rawVat;
      const dbVersion = settings.schema_version == null ? null : String(settings.schema_version);
      state = Object.freeze({ user, shop: Object.freeze(shop), vatRate, vatInvalid, dbVersion });
      return state;
    }
    function snapshot() { return state; }
    function reset() { state = Object.freeze({ user: null, shop: Object.freeze({}), vatRate: 0, dbVersion: null }); }
    return Object.freeze({ load, snapshot, reset });
  }
  global.POSShopContext = Object.freeze({ create });
})(window);
