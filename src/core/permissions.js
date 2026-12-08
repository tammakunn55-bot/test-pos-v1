/* UI permission helpers. These checks improve UX; database RLS and RPC checks are authoritative. */
(function (global) {
  "use strict";
  const MANAGER_ROLES = new Set(["OWNER", "MANAGER"]);
  function flagsOf(user) { return Array.isArray(user && user.flags) ? user.flags : []; }
  function canManage(user) { return !!user && MANAGER_ROLES.has(String(user.role || "").toUpperCase()); }
  function canEditStock(user) { return canManage(user) || flagsOf(user).includes("STOCK_ADJ"); }
  function canVoid(user) { return canManage(user) || flagsOf(user).includes("DELETE"); }
  function canDiscount(user) { return canManage(user) || flagsOf(user).includes("DISCOUNT"); }
  function canCredit(user) { return canManage(user) || flagsOf(user).includes("CREDIT"); }
  function canNegStock(user) { return canManage(user) || flagsOf(user).includes("NEG_STOCK"); }
  function snapshot(user) { return Object.freeze({ authenticated: !!user, canManage: canManage(user), canEditStock: canEditStock(user), canVoid: canVoid(user) }); }
  global.POSPermissions = Object.freeze({ canManage, canEditStock, canVoid, canDiscount, canCredit, canNegStock, snapshot });
})(window);
