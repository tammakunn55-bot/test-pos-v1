/* Shop information form (name, address, phone, tax id) and VAT rate.
   Writes only through the OWNER-only `set_setting` RPC; the database remains the authority. */
(function (global) {
  "use strict";
  const LIMITS = Object.freeze({ name: 120, address: 300, phone: 30 });

  function normalize(input) {
    const text = value => String(value == null ? "" : value).trim();
    const name = text(input.name), address = text(input.address), phone = text(input.phone);
    const taxId = text(input.taxId).replace(/[\s-]/g, "");
    const vatText = text(input.vatPercent).replace(/,/g, "");
    if (name.length > LIMITS.name) return { error: `ชื่อร้านยาวเกิน ${LIMITS.name} ตัวอักษร` };
    if (address.length > LIMITS.address) return { error: `ที่อยู่ยาวเกิน ${LIMITS.address} ตัวอักษร` };
    if (phone.length > LIMITS.phone) return { error: `เบอร์โทรยาวเกิน ${LIMITS.phone} ตัวอักษร` };
    if (taxId && !/^\d{13}$/.test(taxId)) return { error: "เลขประจำตัวผู้เสียภาษีต้องเป็นตัวเลข 13 หลัก (หรือเว้นว่าง)" };
    const percent = vatText === "" ? 0 : Number(vatText);
    if (!Number.isFinite(percent) || percent < 0 || percent > 100) return { error: "VAT ต้องเป็นตัวเลข 0–100 (เช่น 7)" };
    const vatRate = Math.round(percent * 100) / 10000; // 7 -> 0.07, stored as a 0-1 fraction
    return { shop: { name, address, phone, tax_id: taxId }, vatRate };
  }

  function create(deps) {
    const { $, POSApi, toast, getUser, getShop, getVatRate, onSaved } = deps;
    const ids = ["shop-name", "shop-address", "shop-phone", "shop-taxid", "shop-vat", "shop-save"];
    let saving = false;

    const isOwner = () => { const user = getUser(); return !!user && String(user.role || "").toUpperCase() === "OWNER"; };
    const say = (message, bad) => { const el = $("#shop-status"); if (!el) return; el.textContent = message || ""; el.style.color = bad ? "var(--bad)" : ""; };

    function render() {
      if (!$("#shop-name")) return;
      const shop = getShop() || {};
      $("#shop-name").value = shop.name || "";
      $("#shop-address").value = shop.address || "";
      $("#shop-phone").value = shop.phone || "";
      $("#shop-taxid").value = shop.tax_id || "";
      const vat = Number(getVatRate());
      $("#shop-vat").value = Number.isFinite(vat) ? String(Math.round(vat * 10000) / 100) : "0";
      const owner = isOwner();
      ids.forEach(id => { const el = $("#" + id); if (el) el.disabled = !owner; });
      say(owner ? "" : "เฉพาะบัญชีเจ้าของ (OWNER) เท่านั้นที่แก้ไขข้อมูลร้านได้");
    }

    async function save() {
      if (saving) return;
      if (!isOwner()) return say("เฉพาะบัญชีเจ้าของ (OWNER) เท่านั้นที่แก้ไขได้", true);
      const result = normalize({
        name: $("#shop-name").value, address: $("#shop-address").value, phone: $("#shop-phone").value,
        taxId: $("#shop-taxid").value, vatPercent: $("#shop-vat").value
      });
      if (result.error) return say(result.error, true);
      saving = true; $("#shop-save").disabled = true; say("กำลังบันทึก…");
      try {
        const shopResult = await POSApi.rpc("set_setting", { p_key: "shop", p_value: result.shop });
        if (shopResult.error) throw new Error(shopResult.error.message || String(shopResult.error));
        const currentVat = Number(getVatRate());
        if (!Number.isFinite(currentVat) || Math.abs(currentVat - result.vatRate) > 1e-9) {
          const vatResult = await POSApi.rpc("set_setting", { p_key: "vat_rate", p_value: result.vatRate });
          if (vatResult.error) throw new Error("บันทึกข้อมูลร้านแล้ว แต่บันทึก VAT ไม่สำเร็จ: " + (vatResult.error.message || String(vatResult.error)));
        }
        if (onSaved) await onSaved();
        render();
        say("บันทึกแล้ว"); toast("บันทึกข้อมูลร้านแล้ว");
      } catch (error) {
        say(error.message || String(error), true);
        if (onSaved) { try { await onSaved(); } catch (_) {} }
      } finally {
        saving = false; const button = $("#shop-save"); if (button) button.disabled = !isOwner();
      }
    }

    function init() { const button = $("#shop-save"); if (button) button.addEventListener("click", save); }
    return Object.freeze({ init, render, save });
  }

  global.POSShopSettings = Object.freeze({ create, normalize });
})(window);
