(function (global) {
  "use strict";
  function create(deps) {
    const { $, POSApi, fmt, nf, esc, r2, dstr } = deps;
    const paymentLabels = { CASH: "เงินสด", TRANSFER: "โอน", CREDIT: "ขายเชื่อ" };
    function init() {
      if (!$("#rf").value) { const today = dstr(new Date()); $("#rf").value = today; $("#rto").value = today; }
      load();
    }
    $("#rep-presets").addEventListener("click", event => {
      const button = event.target.closest("button[data-p]"); if (!button) return;
      document.querySelectorAll("#rep-presets button[data-p]").forEach(item => item.classList.toggle("on", item === button));
      const now = new Date(), preset = button.dataset.p, to = dstr(now); let from = to;
      if (preset === "7d") { const date = new Date(now); date.setDate(date.getDate() - 6); from = dstr(date); }
      else if (preset === "month") from = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, "0")}-01`;
      $("#rf").value = from; $("#rto").value = to; load();
    });
    $("#rgo").onclick = () => { document.querySelectorAll("#rep-presets button[data-p]").forEach(item => item.classList.remove("on")); load(); };
    async function load() {
      const body = $("#rep-body");
      const fromText = $("#rf").value, toText = $("#rto").value;
      if (!fromText || !toText || fromText > toText) { body.innerHTML = '<div class="card low">กรุณาตรวจสอบช่วงวันที่รายงาน</div>'; return; }
      body.innerHTML = '<div class="card m">กำลังประมวลผลรายงาน...</div>';
      const from = new Date(fromText + "T00:00:00"), to = new Date(toText + "T00:00:00"); to.setDate(to.getDate() + 1);
      const { data: report, error } = await POSApi.rpc("report_summary", { p_from: from.toISOString(), p_to: to.toISOString() });
      if (error) { body.innerHTML = `<div class="card low">โหลดรายงานไม่สำเร็จ: ${esc(error.message)}</div>`; return; }
      const salesNet = r2((report.sales?.total || 0) - (report.returns?.total || 0));
      const profit = r2(salesNet - (report.cost_sold || 0) - (report.sales?.tax || 0) + (report.returns?.tax || 0));
      const methods = Object.entries(report.by_method || {}), top = report.top || [], days = report.by_day || [];
      body.innerHTML = `
        <div class="kpi-grid">
          <div class="kpi"><div class="kl">ยอดขายสุทธิ (${report.sales?.count || 0} บิล)</div><div class="kv2">${fmt(salesNet)}</div><div class="sm m">หักคืนสินค้า ${fmt(report.returns?.total || 0)}</div></div>
          <div class="kpi"><div class="kl">กำไรขั้นต้นโดยประมาณ</div><div class="kv2 ${profit >= 0 ? "okc" : "low"}">${fmt(profit)}</div><div class="sm m">ต้นทุนขาย ${fmt(report.cost_sold || 0)}</div></div>
          <div class="kpi"><div class="kl">ยอดรับสินค้าเข้า (${report.receives?.count || 0} ใบ)</div><div class="kv2">${fmt(report.receives?.total || 0)}</div></div>
          <div class="kpi"><div class="kl">มูลค่าสต็อกคงเหลือ</div><div class="kv2">${fmt(report.stock_value || 0)}</div><div class="sm ${report.low_stock > 0 ? "low" : "m"}">สินค้าใกล้หมด ${nf(report.low_stock || 0)} รายการ</div></div>
        </div>
        <div class="rep-grid"><section class="card"><h2>ยอดขายตามวิธีชำระเงิน</h2>
          ${methods.length ? `<table class="lt"><tr><th>ช่องทาง</th><th class="r">ยอดรวม (บาท)</th></tr>${methods.map(([key, value]) => `<tr><td>${paymentLabels[key] || esc(key)}</td><td class="r"><b>${fmt(value)}</b></td></tr>`).join("")}</table>` : '<p class="m sm">ไม่มียอดขายในช่วงเวลานี้</p>'}
          <h2 style="margin-top:16px">สถานะลูกหนี้ / เจ้าหนี้คงค้างทั้งหมด</h2><div class="kv"><span>ลูกหนี้ค้างรับรวม</span><b class="okc">${fmt(report.ar_total || 0)} บาท</b></div><div class="kv"><span>เจ้าหนี้ค้างจ่ายรวม</span><b class="low">${fmt(report.ap_total || 0)} บาท</b></div>
          ${days.length > 1 ? `<h2 style="margin-top:16px">ยอดขายรายวัน</h2><table class="lt"><tr><th>วันที่</th><th class="r">จำนวนบิล</th><th class="r">ยอดขาย</th></tr>${days.map(day => `<tr><td>${new Date(day.d).toLocaleDateString("th-TH", { day: "numeric", month: "short", year: "2-digit" })}</td><td class="r">${nf(day.count)}</td><td class="r"><b>${fmt(day.total)}</b></td></tr>`).join("")}</table>` : ""}
        </section><section class="card"><h2>10 อันดับสินค้าขายดี</h2>${top.length ? `<table class="lt"><tr><th>สินค้า</th><th class="r">จำนวน</th><th class="r">ยอดขาย</th></tr>${top.map((item, index) => `<tr><td><b>${index + 1}. ${esc(item.name)}</b> <small class="m">${esc(item.variant || "")}</small></td><td class="r">${nf(item.qty)}</td><td class="r"><b>${fmt(item.amount)}</b></td></tr>`).join("")}</table>` : '<p class="m sm">ไม่มีข้อมูลสินค้าขายดีในช่วงเวลานี้</p>'}</section></div>`;
    }
    return Object.freeze({ init, load });
  }
  global.POSReportsFeature = Object.freeze({ create });
})(window);
