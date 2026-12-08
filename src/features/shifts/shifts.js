(function (global) {
  "use strict";
  function create(deps) {
    const { $, POSApi, toast, fmt, getME, getShift, setShift } = deps;
    async function load() {
      const me = getME();
      if (!me) { $("#shbar").innerHTML = ""; setShift(null); return null; }
      const { data, error } = await POSApi.from("shifts").select("id,opened_at,open_cash").eq("user_id", me.id).is("closed_at", null).maybeSingle();
      if (error) { toast("โหลดกะไม่สำเร็จ: " + error.message); return null; }
      setShift(data || null); render(); return data || null;
    }
    function render() {
      const shift = getShift();
      $("#shbar").innerHTML = shift
        ? `<span>กะเปิดตั้งแต่ ${new Date(shift.opened_at).toLocaleString("th-TH", { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" })} · เงินตั้งต้น ${fmt(shift.open_cash)}</span><button id="shc">ปิดกะ</button>`
        : '<span class="m">ยังไม่เปิดกะ</span><button id="sho">เปิดกะ</button>';
      if ($("#sho")) $("#sho").onclick = open;
      if ($("#shc")) $("#shc").onclick = close;
    }
    async function open() {
      const value = prompt("เงินสดตั้งต้นในลิ้นชัก (บาท)", "0");
      if (value === null) return;
      const amount = Number(value);
      if (!Number.isFinite(amount) || amount < 0) return toast("กรุณากรอกเงินตั้งต้นเป็นจำนวนตั้งแต่ 0 บาทขึ้นไป");
      const { error } = await POSApi.rpc("open_shift", { p_open_cash: amount });
      if (error) return toast(error.message);
      toast("เปิดกะแล้ว"); await load();
    }
    async function close() {
      const shift = getShift(); if (!shift) return;
      const { data: summary, error } = await POSApi.rpc("shift_summary", { p_shift: shift.id });
      if (error) return toast(error.message);
      const labels = { CASH: "เงินสด", TRANSFER: "โอน", CREDIT: "ขายเชื่อ" };
      const methods = Object.entries(summary.by_method || {}).map(([key, value]) => `<div class="kv"><span>${labels[key] || key}</span><span>${fmt(value)}</span></div>`).join("");
      $("#dr").innerHTML = `<h2>ปิดกะ</h2><div class="kv"><span>ยอดขาย (${summary.sales_count} บิล)</span><span>${fmt(summary.sales_total)}</span></div>${methods}
        <div class="kv"><span>คืนสินค้า</span><span>${fmt(summary.returns_total)}</span></div><div class="kv"><span>รับสินค้า</span><span>${fmt(summary.receives_total)}</span></div>
        <div class="kv"><span>เงินตั้งต้น</span><span>${fmt(summary.shift.open_cash)}</span></div><div class="kv"><b>เงินสดที่ควรมีในลิ้นชัก</b><b>${fmt(summary.expected_cash)}</b></div>
        <label>เงินสดที่นับได้จริง</label><input id="cc" type="number" min="0" step="any" inputmode="decimal"><div class="tot"><span>ส่วนต่าง</span><strong id="cv" style="font-size:22px">-</strong></div>
        <label>หมายเหตุ</label><input id="cn2"><div class="row"><button class="pri" id="cok">ปิดกะ</button><button id="cx">ยกเลิก</button></div>`;
      $("#dr").classList.add("on");
      $("#cc").oninput = () => { const d = (Number($("#cc").value) || 0) - summary.expected_cash; $("#cv").textContent = $("#cc").value === "" ? "-" : (d > 0 ? "+" : "") + fmt(d); };
      $("#cx").onclick = () => $("#dr").classList.remove("on");
      $("#cok").onclick = async () => {
        const raw = $("#cc").value; const counted = Number(raw);
        if (raw === "" || !Number.isFinite(counted) || counted < 0) return toast("กรอกเงินสดที่นับได้ให้ถูกต้อง");
        const button = $("#cok"); button.disabled = true;
        const { data, error: closeError } = await POSApi.rpc("close_shift", { p_shift: shift.id, p_counted: counted, p_note: $("#cn2").value.trim() || null });
        if (closeError) { button.disabled = false; return toast(closeError.message); }
        $("#dr").classList.remove("on"); setShift(null); render(); toast(`ปิดกะแล้ว ส่วนต่าง ${fmt(data.variance)} บาท`);
      };
    }
    return Object.freeze({ load, render, hasOpen: () => !!getShift() });
  }
  global.POSShiftFeature = Object.freeze({ create });
})(window);
