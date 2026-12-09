// Demand distributions for the Mouselab study. Mirrors mnv_cdf / _mnv_qstar_calc /
// _mnv_mean_calc in news_schema.sql: demand is always a whole number in [min, max].
//   uniform:    every whole number equally likely
//   normal:     N(mean, sd²) truncated to [min − ½, max + ½] and rounded
//   triangular: min, most likely value (mode), max, continuous then rounded
window.MNV = (() => {
  const phi = x => {               // Abramowitz & Stegun 7.1.26, as in SQL
    const a = Math.min(Math.abs(x), 10), z = a / Math.SQRT2, t = 1 / (1 + 0.3275911 * z);
    const e = t * Math.exp(-z * z) * (0.254829592 + t * (-0.284496736 + t * (1.421413741 + t * (-1.453152027 + t * 1.061405429))));
    return x >= 0 ? 1 - 0.5 * e : 0.5 * e;
  };
  const n = v => v === null || v === undefined || v === "" ? null : Number(v);
  function cdf(s, q) {
    const a = +s.demand_min, b = +s.demand_max; let v;
    if (s.dist === "normal") {
      const m = n(s.demand_mean), sd = n(s.demand_sd), lo = phi((a - .5 - m) / sd), hi = phi((b + .5 - m) / sd);
      v = (phi((q + .5 - m) / sd) - lo) / (hi - lo);
    } else if (s.dist === "triangular") {
      const c = n(s.demand_mode), x = q + .5;
      v = x <= a ? 0 : x >= b ? 1 : x <= c ? (x - a) ** 2 / ((b - a) * (c - a)) : 1 - (b - x) ** 2 / ((b - a) * (b - c));
    } else v = (q - a + 1) / (b - a + 1);
    return Math.min(1, Math.max(0, v));
  }
  function pmf(s) {                // [{k, p}] over the whole numbers in the range
    const out = []; let prev = 0;
    for (let k = +s.demand_min; k <= +s.demand_max; k++) { const c = cdf(s, k); out.push({ k, p: c - prev }); prev = c; }
    return out;
  }
  const cr = (s, cost) => (s.price - cost) / (s.price - s.salvage);
  function qstar(s, cost) { const r = cr(s, cost) - 1e-9; for (let k = +s.demand_min; k <= +s.demand_max; k++) if (cdf(s, k) >= r) return k; return +s.demand_max; }
  const mean = s => Math.round(pmf(s).reduce((x, d) => x + d.k * d.p, 0) * 100) / 100;
  // exact expected profit of ordering Q
  const expProfit = (s, cost, Q) => pmf(s).reduce((x, d) => x + d.p * (s.price * Math.min(Q, d.k) + s.salvage * Math.max(Q - d.k, 0) - cost * Q), 0);
  function draw(s, rounds) {
    const P = pmf(s); let acc = 0; const C = P.map(d => (acc += d.p));
    return Array.from({ length: rounds }, () => { const u = Math.random(); const i = C.findIndex(c => c >= u); return P[i < 0 ? P.length - 1 : i].k; });
  }
  function valid(s) {
    if (!(+s.demand_max > +s.demand_min)) return "Demand max must be above demand min.";
    if (s.dist === "normal" && !(n(s.demand_mean) !== null && n(s.demand_sd) > 0)) return "Normal demand needs a mean and a standard deviation above 0.";
    if (s.dist === "triangular" && !(n(s.demand_mode) >= +s.demand_min && n(s.demand_mode) <= +s.demand_max)) return "The most likely value must lie between min and max.";
    return "";
  }
  return { phi, cdf, pmf, cr, qstar, mean, expProfit, draw, valid };
})();
