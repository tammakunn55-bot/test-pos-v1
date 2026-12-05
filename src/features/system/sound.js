/* Small opt-in sound cues. No external audio assets or network requests. */
(function (global) {
  "use strict";
  function create(options) {
    const $ = options.$;
    const storage = options.storage;
    let context = null;
    let enabled = storage.get("soundEnabled", true) !== false;
    function tone(frequency, duration, delay = 0, type = "sine") {
      if (!enabled) return;
      const AudioCtx = global.AudioContext || global.webkitAudioContext;
      if (!AudioCtx) return;
      try {
        context = context || new AudioCtx();
        if (context.state === "suspended") context.resume().catch(() => {});
        const osc = context.createOscillator(), gain = context.createGain();
        osc.type = type; osc.frequency.value = frequency;
        const start = context.currentTime + delay, end = start + duration;
        gain.gain.setValueAtTime(0.0001, start);
        gain.gain.exponentialRampToValueAtTime(0.12, start + 0.015);
        gain.gain.exponentialRampToValueAtTime(0.0001, end);
        osc.connect(gain); gain.connect(context.destination);
        osc.start(start); osc.stop(end + 0.02);
      } catch (_) { /* Audio is optional; never interrupt POS operations. */ }
    }
    function success() { tone(660, .11); tone(880, .16, .12); }
    function error() { tone(220, .22, 0, "triangle"); }
    function test() { tone(523, .12); tone(659, .12, .14); tone(784, .18, .28); }
    function setEnabled(value) {
      enabled = !!value; storage.set("soundEnabled", enabled);
      if (enabled) test();
      const status = $("#sound-status");
      if (status) status.textContent = enabled ? "เปิดเสียงแล้ว (ตั้งค่าเฉพาะอุปกรณ์นี้)" : "ปิดเสียงแล้ว";
    }
    function init() {
      const toggle = $("#sound-enabled"), button = $("#sound-test");
      if (toggle) { toggle.checked = enabled; toggle.addEventListener("change", () => setEnabled(toggle.checked)); }
      if (button) button.addEventListener("click", test);
      const status = $("#sound-status"); if (status) status.textContent = enabled ? "เปิดเสียงอยู่ · เสียงจะเล่นหลังแตะหน้าจอ" : "ปิดเสียงอยู่";
    }
    return Object.freeze({ init, success, error, test, setEnabled, isEnabled: () => enabled });
  }
  global.POSSound = Object.freeze({ create });
})(window);
