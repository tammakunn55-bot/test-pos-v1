window.POS_VERSION = Object.freeze({
  app: "1.7.5",
  dbMajor: "1",
  dbPatch: "1.2.6",
  isDatabaseCompatible(value) {
    const parse = input => /^\d+\.\d+\.\d+$/.test(String(input || ""))
      ? String(input).split(".").map(Number) : null;
    const actual = parse(value), required = parse(this.dbPatch);
    if (!actual || !required || String(actual[0]) !== this.dbMajor) return false;
    for (let i = 0; i < 3; i++) {
      if (actual[i] > required[i]) return true;
      if (actual[i] < required[i]) return false;
    }
    return true;
  }
});
