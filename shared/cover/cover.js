/*
 * Curio cover generator — the single source of truth.
 *
 *   generateCover({ palette, pattern, seed, title }) -> {
 *     width: 300, height: 400,
 *     bg: "#rrggbb",
 *     layers: [{ color, dx, dy, blend, clip?, items: [primitive…] }],
 *     titleColor: "#rrggbb",
 *     pattern, seed (normalized), palette (normalized)
 *   }
 *
 * Primitives (coordinates in the 300×400 cover space, y down):
 *   { t: "rect",   x, y, w, h }
 *   { t: "circle", cx, cy, r }                       filled, or stroked when `lw` is set
 *   { t: "path",   d: [["M",x,y],["L",x,y],["C",x1,y1,x2,y2,x,y],["Q",x1,y1,x,y],["Z"]] }
 *   Optional on any primitive: `lw` (stroke width → stroke instead of fill),
 *   `cap` ("round"|"butt"), `rule` ("evenodd"), `color` (overrides the layer color).
 * A layer's `clip` is a primitive (rect/circle/path) that masks the layer.
 * `blend` is "normal" or "multiply". `dx`/`dy` is the risograph misregistration offset.
 *
 * Arcs and ellipses are flattened to cubic Béziers here so every renderer
 * (SwiftUI Canvas, <canvas>, SVG) only needs M/L/C/Q/Z.
 *
 * Deterministic: SplitMix64 seeded from `seed`. Same input → same output everywhere.
 * Plain script (no import/export): works in JavaScriptCore, a browser <script>,
 * and Node (`require`/`import` of this file sets globalThis.CurioCover).
 */
(function (root) {
  "use strict";

  var W = 300, H = 400;
  var PATTERNS = ["bands", "dots", "arcs", "grid", "waves", "burst", "blocks", "rings", "stripes", "orbits"];
  var INK = "#17150f", PAPER = "#fbf8f2";
  var FALLBACK = ["#f3efe6", "#17150f", "#ff4d1c"];
  var MASK = (1n << 64n) - 1n;

  // ---------- RNG ----------
  function normalizeSeed(seed) {
    if (typeof seed === "bigint") return seed & MASK;
    if (typeof seed === "number" && isFinite(seed)) {
      return BigInt(Math.trunc(seed)) & MASK;
    }
    if (typeof seed === "string" && /^-?\d+$/.test(seed.trim())) return BigInt(seed.trim()) & MASK;
    // Anything else (string, missing): FNV-1a over its text.
    var s = String(seed == null ? "" : seed), h = 0xcbf29ce484222325n;
    for (var i = 0; i < s.length; i++) { h ^= BigInt(s.charCodeAt(i)); h = (h * 0x100000001b3n) & MASK; }
    return h;
  }

  function SplitMix64(seed) { this.state = normalizeSeed(seed); }
  SplitMix64.prototype.nextU64 = function () {
    this.state = (this.state + 0x9e3779b97f4a7c15n) & MASK;
    var z = this.state;
    z = ((z ^ (z >> 30n)) * 0xbf58476d1ce4e5b9n) & MASK;
    z = ((z ^ (z >> 27n)) * 0x94d049bb133111ebn) & MASK;
    return z ^ (z >> 31n);
  };
  /** float in [0, 1) with 53 bits */
  SplitMix64.prototype.next = function () { return Number(this.nextU64() >> 11n) / 9007199254740992; };
  SplitMix64.prototype.range = function (a, b) { return a + (b - a) * this.next(); };
  SplitMix64.prototype.int = function (a, b) { return a + Math.floor(this.next() * (b - a + 1)); }; // inclusive
  SplitMix64.prototype.pick = function (arr) { return arr[Math.floor(this.next() * arr.length)]; };
  SplitMix64.prototype.chance = function (p) { return this.next() < p; };

  // ---------- color ----------
  function normHex(c) {
    if (typeof c !== "string") return null;
    var s = c.trim().replace(/^#/, "").toLowerCase();
    if (/^[0-9a-f]{3}$/.test(s)) s = s[0] + s[0] + s[1] + s[1] + s[2] + s[2];
    if (/^[0-9a-f]{8}$/.test(s)) s = s.slice(0, 6);
    if (!/^[0-9a-f]{6}$/.test(s)) return null;
    return "#" + s;
  }
  function rgb(hex) { var n = parseInt(hex.slice(1), 16); return [(n >> 16) & 255, (n >> 8) & 255, n & 255]; }
  function toHex(c) {
    return "#" + c.map(function (v) { var x = Math.max(0, Math.min(255, Math.round(v))).toString(16); return x.length < 2 ? "0" + x : x; }).join("");
  }
  function lum(hex) {
    var c = rgb(hex).map(function (v) { v /= 255; return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); });
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
  }
  function contrast(a, b) { var la = lum(a), lb = lum(b); return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05); }
  function mix(a, b, t) { var x = rgb(a), y = rgb(b); return toHex([0, 1, 2].map(function (i) { return x[i] + (y[i] - x[i]) * t; })); }
  /** Push `c` away from `bg` until it reads as a shape (contrast ≥ min). */
  function separate(c, bg, min) {
    if (contrast(c, bg) >= min) return c;
    var target = lum(bg) > 0.4 ? INK : PAPER;
    for (var t = 0.1; t <= 1.0001; t += 0.1) { var m = mix(c, target, t); if (contrast(m, bg) >= min) return m; }
    return target;
  }
  function normalizePalette(p) {
    var arr = Array.isArray(p) ? p.map(normHex) : [];
    var bg = arr[0] || FALLBACK[0];
    var primary = arr[1] || (lum(bg) > 0.4 ? INK : PAPER);
    var accent = arr[2] || FALLBACK[2];
    primary = separate(primary, bg, 1.6);
    accent = separate(accent, bg, 1.35);
    return [bg, primary, accent];
  }

  // ---------- geometry helpers ----------
  function r2(v) { return Math.round(v * 100) / 100; }
  function P(cmd) { return cmd.map(function (v, i) { return i === 0 ? v : r2(v); }); }
  function rect(x, y, w, h) { return { t: "rect", x: r2(x), y: r2(y), w: r2(w), h: r2(h) }; }
  function circle(cx, cy, r) { return { t: "circle", cx: r2(cx), cy: r2(cy), r: r2(r) }; }
  function ring(cx, cy, r, lw) { var c = circle(cx, cy, r); c.lw = r2(lw); return c; }
  function path(d, extra) { var p = { t: "path", d: d.map(P) }; if (extra) for (var k in extra) p[k] = extra[k]; return p; }
  function poly(pts) {
    var d = [["M", pts[0][0], pts[0][1]]];
    for (var i = 1; i < pts.length; i++) d.push(["L", pts[i][0], pts[i][1]]);
    d.push(["Z"]);
    return path(d);
  }
  function line(x1, y1, x2, y2, lw, cap) { return path([["M", x1, y1], ["L", x2, y2]], { lw: r2(lw), cap: cap || "butt" }); }
  /** Cubic segments for an arc (angles in radians, y-down, increasing clockwise on screen). */
  function arcCmds(cx, cy, r, a0, a1, moveTo) {
    var out = [], sweep = a1 - a0, n = Math.max(1, Math.ceil(Math.abs(sweep) / (Math.PI / 2) - 1e-9));
    var step = sweep / n, k = (4 / 3) * Math.tan(step / 4);
    var x0 = cx + r * Math.cos(a0), y0 = cy + r * Math.sin(a0);
    out.push([moveTo ? "M" : "L", x0, y0]);
    for (var i = 0; i < n; i++) {
      var s = a0 + i * step, e = s + step;
      var cs = Math.cos(s), ss = Math.sin(s), ce = Math.cos(e), se = Math.sin(e);
      out.push(["C", cx + r * (cs - k * ss), cy + r * (ss + k * cs), cx + r * (ce + k * se), cy + r * (se - k * ce), cx + r * ce, cy + r * se]);
    }
    return out;
  }
  /** Filled pie wedge / quarter circle etc. */
  function wedge(cx, cy, r, a0, a1) {
    var d = [["M", cx, cy]].concat(arcCmds(cx, cy, r, a0, a1, false));
    d.push(["Z"]);
    return path(d);
  }
  /** Annular sector (thick arc band). */
  function band(cx, cy, r0, r1, a0, a1) {
    var d = arcCmds(cx, cy, r1, a0, a1, true).concat(arcCmds(cx, cy, r0, a1, a0, false));
    d.push(["Z"]);
    return path(d);
  }
  /** Rotated ellipse as 4 cubics (stroke or fill). */
  function ellipse(cx, cy, rx, ry, rot) {
    var k = 0.5522847498, c = Math.cos(rot), s = Math.sin(rot);
    function T(x, y) { return [cx + x * c - y * s, cy + x * s + y * c]; }
    var p = [[rx, 0], [rx, k * ry], [k * rx, ry], [0, ry], [-k * rx, ry], [-rx, k * ry], [-rx, 0], [-rx, -k * ry], [-k * rx, -ry], [0, -ry], [k * rx, -ry], [rx, -k * ry]].map(function (q) { return T(q[0], q[1]); });
    var d = [["M", p[0][0], p[0][1]]];
    for (var i = 0; i < 4; i++) {
      var a = p[i * 3 + 1], b = p[i * 3 + 2], e = p[(i * 3 + 3) % 12];
      d.push(["C", a[0], a[1], b[0], b[1], e[0], e[1]]);
    }
    d.push(["Z"]);
    return path(d);
  }
  /** Rotated rectangle as a polygon (rotation around its centre). */
  function rrect(cx, cy, w, h, rot) {
    var c = Math.cos(rot), s = Math.sin(rot), hw = w / 2, hh = h / 2;
    return poly([[-hw, -hh], [hw, -hh], [hw, hh], [-hw, hh]].map(function (q) { return [cx + q[0] * c - q[1] * s, cy + q[0] * s + q[1] * c]; }));
  }

  // The calm zone (title) is the bottom-left: x < CALM_X, y > CALM_Y.
  var CALM_X = 236, CALM_Y = 282;
  /** L-shaped field: everything except the calm zone. */
  function fieldL(inset) {
    inset = inset || 0;
    return poly([[0, 0], [W, 0], [W, H], [CALM_X + inset, H], [CALM_X + inset, CALM_Y - inset], [0, CALM_Y - inset]]);
  }
  function fieldTop(bottom) { return rect(0, 0, W, bottom); }

  function layer(color, items, opts) {
    var l = { color: color, dx: 0, dy: 0, blend: "normal", items: items };
    if (opts) for (var k in opts) l[k] = opts[k];
    return l;
  }

  // ---------- pattern families ----------
  var F = {};

  F.bands = function (rng, pal) {
    var bg = pal[0], A = pal[1], B = pal[2];
    var v = rng.pick(["horizontal", "diagonal", "bars", "horizon"]);
    var main = [], acc = [];
    if (v === "horizontal") {
      var y = rng.range(-10, 24), accentAt = rng.int(1, 3), i = 0;
      while (y < CALM_Y - 34) {
        var h = rng.pick([14, 22, 34, 52, 70]);
        if (y + h > CALM_Y - 20) h = Math.max(10, CALM_Y - 20 - y);
        (i === accentAt ? acc : main).push(rect(0, y, W, h));
        y += h + rng.pick([10, 14, 22, 30]);
        i++;
      }
      return [layer(A, main), layer(B, acc)];
    }
    if (v === "diagonal") {
      var ang = rng.pick([-1, 1]) * rng.pick([Math.PI / 6, Math.PI / 4, Math.PI / 5]);
      var pitch = rng.pick([38, 46, 56]), thick = pitch * rng.range(0.42, 0.62);
      var ai = rng.int(2, 5), n = 0;
      for (var o = -360; o < 360; o += pitch, n++) {
        var it = rrect(150 + o * Math.cos(ang + Math.PI / 2), 140 + o * Math.sin(ang + Math.PI / 2), 900, thick, ang);
        (n % 7 === ai ? acc : main).push(it);
      }
      return [layer(A, main, { clip: fieldL(6) }), layer(B, acc, { clip: fieldL(6) })];
    }
    if (v === "bars") {
      // Vertical bars like a printed bar chart, tallest on the right.
      var bw = rng.pick([26, 30, 36]), gap = rng.pick([8, 10, 14]), x = rng.range(4, 16), k = 0;
      var hot = rng.int(2, 5);
      while (x + bw <= W + 4) {
        var right = x > CALM_X - 6;
        var top = rng.range(10, 120) * (right ? 0.7 : 1.15);
        var bottom = right ? H : CALM_Y - 18;
        if (bottom - top > 40) ((k === hot) ? acc : main).push(rect(x, top, bw, bottom - top));
        x += bw + gap; k++;
      }
      return [layer(A, main), layer(B, acc)];
    }
    // horizon: a sun half-disc sitting on stacked bands
    var base = rng.range(150, 200), sunR = rng.range(62, 96), sx = rng.range(110, 210);
    acc.push(wedge(sx, base, sunR, Math.PI, 2 * Math.PI));
    var yy = base, hh = 22;
    while (yy < CALM_Y - 24) { main.push(rect(0, yy, W, hh)); yy += hh + hh * 0.55; hh *= 0.78; }
    main.push(rect(0, base - 3, W, 3));
    return [layer(B, acc), layer(A, main)];
  };

  F.dots = function (rng, pal) {
    var A = pal[1], B = pal[2];
    var s = rng.pick([22, 26, 30, 34]), hex = rng.chance(0.5);
    var fx = rng.range(210, 320), fy = rng.range(-20, 110), reach = rng.range(260, 340);
    var main = [], acc = [];
    var accentEvery = rng.chance(0.5) ? rng.int(9, 17) : 0, n = 0;
    for (var row = 0, y = s / 2; y < H + s; y += s * (hex ? 0.866 : 1), row++) {
      for (var x = (hex && row % 2 ? s : s / 2); x < W + s; x += s) {
        var d = Math.hypot(x - fx, y - fy), v = 1 - d / reach;
        if (x < CALM_X && y > CALM_Y - 8) v = Math.min(v, 0);
        var r = s * 0.5 * Math.pow(Math.max(0, v), 0.75) * 0.98;
        if (r < 1.6) continue;
        n++;
        ((accentEvery && n % accentEvery === 0) ? acc : main).push(circle(x, y, r));
      }
    }
    var out = [layer(A, main)];
    if (accentEvery) out.push(layer(B, acc));
    else out.unshift(layer(B, [circle(fx - rng.range(30, 70), fy + rng.range(30, 80), rng.range(48, 80))]));
    return out;
  };

  F.arcs = function (rng, pal) {
    var A = pal[1], B = pal[2];
    var cols = rng.pick([3, 3, 4]), t = W / cols, rows = Math.ceil(H / t);
    var main = [], acc = [];
    var HALF = Math.PI / 2;
    for (var r = 0; r < rows; r++) for (var c = 0; c < cols; c++) {
      var x = c * t, y = r * t;
      if (x < CALM_X - 4 && y + t > CALM_Y + 6) continue;
      var kind = rng.pick(["q", "q", "q", "half", "disc", "none", "band"]);
      var into = rng.chance(0.27) ? acc : main;
      var corner = rng.int(0, 3);
      var cx = x + (corner === 1 || corner === 2 ? t : 0), cy = y + (corner >= 2 ? t : 0);
      var a0 = [0, HALF, Math.PI, 3 * HALF][corner];
      if (kind === "q") into.push(wedge(cx, cy, t, a0, a0 + HALF));
      else if (kind === "band") into.push(band(cx, cy, t * 0.5, t, a0, a0 + HALF));
      else if (kind === "half") {
        var side = rng.int(0, 3);
        var hx = x + [t / 2, t, t / 2, 0][side], hy = y + [0, t / 2, t, t / 2][side];
        var s0 = [0, HALF, Math.PI, -HALF][side];
        into.push(wedge(hx, hy, t / 2, s0, s0 + Math.PI));
      } else if (kind === "disc") into.push(circle(x + t / 2, y + t / 2, t / 2));
    }
    return [layer(A, main), layer(B, acc)];
  };

  F.grid = function (rng, pal) {
    var A = pal[1], B = pal[2];
    var cols = rng.pick([4, 5, 6]), m = W / cols, rows = Math.floor(CALM_Y / m);
    var lines = [], blocks = [], acc = [];
    var lw = rng.pick([2, 2.5, 3]);
    for (var c = 1; c < cols; c++) lines.push(line(c * m, 0, c * m, H, lw));
    for (var r = 1; r <= Math.ceil(H / m); r++) lines.push(line(0, r * m, W, r * m, lw));
    // A large span block and a few single modules.
    var bc = rng.int(Math.max(0, cols - 3), cols - 2), br = rng.int(0, Math.max(0, rows - 3));
    var span = rng.chance(0.5) ? 2 : 3;
    blocks.push(rect(bc * m, br * m, m * Math.min(span, cols - bc), m * span));
    var singles = rng.int(3, 6);
    for (var i = 0; i < singles; i++) {
      var sc = rng.int(0, cols - 1), sr = rng.int(0, Math.ceil(H / m));
      if (sc * m < CALM_X && (sr + 1) * m > CALM_Y) continue;
      var kind = rng.pick(["sq", "tri", "dot"]);
      var x = sc * m, y = sr * m, into = rng.chance(0.4) ? acc : blocks;
      if (kind === "sq") into.push(rect(x, y, m, m));
      else if (kind === "dot") into.push(circle(x + m / 2, y + m / 2, m * 0.38));
      else {
        var o = rng.int(0, 3);
        var pts = [[[x, y], [x + m, y], [x, y + m]], [[x, y], [x + m, y], [x + m, y + m]], [[x + m, y], [x + m, y + m], [x, y + m]], [[x, y], [x + m, y + m], [x, y + m]]][o];
        into.push(poly(pts));
      }
    }
    acc.push(circle((bc + 0.5) * m + m * (span - 1) / 2, (br + 0.5) * m + m * (span - 1) / 2, m * span * 0.3));
    return [layer(A, lines, { clip: fieldTop(Math.floor(CALM_Y / m) * m + lw / 2) }), layer(A, blocks), layer(B, acc, { solid: true })];
  };

  F.waves = function (rng, pal) {
    var bg = pal[0], A = pal[1], B = pal[2];
    var v = rng.pick(["fills", "lines", "fills"]);
    var len = rng.range(90, 170), amp = rng.range(9, 20), ph = rng.range(0, 2 * Math.PI);
    function wavePts(y0, a, phase) {
      var pts = [], step = len / 8;
      for (var x = -step; x <= W + step; x += step) pts.push([x, y0 + a * Math.sin(phase + (x / len) * 2 * Math.PI)]);
      return pts;
    }
    function smooth(pts, moveFirst) {
      // Catmull-Rom → cubic Bézier for a soft wave.
      var d = [[moveFirst ? "M" : "L", pts[0][0], pts[0][1]]];
      for (var i = 0; i < pts.length - 1; i++) {
        var p0 = pts[Math.max(0, i - 1)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[Math.min(pts.length - 1, i + 2)];
        d.push(["C", p1[0] + (p2[0] - p0[0]) / 6, p1[1] + (p2[1] - p0[1]) / 6, p2[0] - (p3[0] - p1[0]) / 6, p2[1] - (p3[1] - p1[1]) / 6, p2[0], p2[1]]);
      }
      return d;
    }
    if (v === "lines") {
      var lw = rng.pick([7, 9, 12]), gap = lw * rng.range(1.6, 2.4), main = [], acc = [], hot = rng.int(2, 5), k = 0;
      for (var y = rng.range(10, 26); y < CALM_Y - 10; y += gap, k++) {
        var p = path(smooth(wavePts(y, amp, ph + k * 0.35), true), { lw: lw, cap: "butt" });
        (k === hot ? acc : main).push(p);
      }
      return [layer(A, main), layer(B, acc)];
    }
    // Stacked filled swells, drawn top → bottom. Last swell stops above the calm zone on the left.
    var bandsN = rng.int(3, 5), top = rng.range(60, 120), bottom = CALM_Y - 10, out = [];
    var colors = [B, A, B, A, A];
    if (rng.chance(0.5)) colors = [A, B, A, B, A];
    var sun = rng.chance(0.6);
    if (sun) out.push(layer(B, [circle(rng.range(160, 250), top - rng.range(4, 30), rng.range(30, 52))]));
    for (var i = 0; i < bandsN; i++) {
      // Each swell fills all the way down; the next one paints over it, so no gaps.
      var y0 = top + (bottom - top) * (i / bandsN);
      var d = smooth(wavePts(y0, amp * (1 - i * 0.12), ph + i * 1.1), true);
      // Lower swells stop short of the shared bottom edge so only the last one's edge is antialiased.
      var b = i === bandsN - 1 ? bottom : bottom - 4;
      d.push(["L", W + 40, b], ["L", -40, b], ["Z"]);
      out.push(layer(colors[i % colors.length], [path(d)], { clip: fieldTop(bottom) }));
    }
    return out;
  };

  F.burst = function (rng, pal) {
    var A = pal[1], B = pal[2];
    var cx = rng.range(190, 300), cy = rng.range(-10, 130), n = rng.pick([12, 16, 20, 24]);
    var rot = rng.range(0, Math.PI), R = 520, rays = [];
    for (var i = 0; i < n; i += 1) {
      if (i % 2) continue;
      var a0 = rot + (i / n) * 2 * Math.PI, a1 = rot + ((i + 1) / n) * 2 * Math.PI;
      rays.push(poly([[cx, cy], [cx + R * Math.cos(a0), cy + R * Math.sin(a0)], [cx + R * Math.cos(a1), cy + R * Math.sin(a1)]]));
    }
    var sunR = rng.range(34, 64);
    var acc = [circle(cx, cy, sunR)];
    if (rng.chance(0.5)) acc.push(ring(cx, cy, sunR + rng.range(16, 26), rng.range(5, 9)));
    return [layer(A, rays, { clip: fieldL(4) }), layer(B, acc)];
  };

  F.blocks = function (rng, pal) {
    var A = pal[1], B = pal[2];
    var g = 25; // 12-column grid on 300
    var out = [], main = [], acc = [];
    var big = { x: g * rng.int(3, 6), y: g * rng.int(0, 2), w: g * rng.int(5, 9), h: g * rng.int(6, 9) };
    big.w = Math.min(big.w, W - big.x + g);
    main.push(rect(big.x, big.y, big.w, big.h));
    var second = { x: g * rng.int(0, 3), y: big.y + big.h - g * rng.int(2, 4), w: g * rng.int(4, 7), h: g * rng.int(2, 4) };
    if (second.y + second.h > CALM_Y - 12) second.h = Math.max(g, CALM_Y - 12 - second.y);
    acc.push(rect(second.x, second.y, second.w, second.h));
    var shape = rng.pick(["disc", "bar", "half", "square"]);
    if (shape === "disc") acc.push(circle(big.x + big.w * rng.range(0.15, 0.85), big.y + rng.range(10, 60), rng.range(26, 44)));
    else if (shape === "bar") main.push(rect(CALM_X + 14, rng.range(140, 220), W - CALM_X - 14, H));
    else if (shape === "half") acc.push(wedge(big.x, big.y + big.h / 2, Math.min(big.h / 2, 90), Math.PI / 2, Math.PI * 1.5));
    else main.push(rect(g * rng.int(0, 2), g * rng.int(0, 1), g * 2, g * 2));
    return [layer(A, main), layer(B, acc)];
  };

  F.rings = function (rng, pal) {
    var A = pal[1], B = pal[2];
    var cx = rng.range(170, 280), cy = rng.range(60, 170), n = rng.int(4, 7);
    var w = rng.pick([9, 12, 15]), core = rng.range(18, 34), main = [], acc = [];
    for (var i = 0; i < n; i++) main.push(ring(cx, cy, core + w * 0.5 + i * w * 2, w));
    acc.push(circle(cx, cy, core));
    var out = [layer(A, main, { clip: fieldL(4) }), layer(B, acc)];
    if (rng.chance(0.55)) {
      // A second, offset ring set — the moiré of two plates.
      var cx2 = cx - rng.range(40, 90), cy2 = cy + rng.range(20, 70), set = [];
      for (var j = 0; j < 3; j++) set.push(ring(cx2, cy2, core + w * 0.5 + j * w * 2, w));
      out.splice(1, 0, layer(B, set, { clip: fieldL(4) }));
    }
    return out;
  };

  F.stripes = function (rng, pal) {
    var A = pal[1], B = pal[2];
    var ang = rng.pick([0, Math.PI / 4, -Math.PI / 4, Math.PI / 2]);
    var lw = rng.pick([4, 5, 6, 8]), pitch = lw * rng.pick([2, 2.2, 2.6]);
    var shape = rng.pick(["circle", "square", "tri", "circle"]);
    var cx = rng.range(150, 200), cy = rng.range(120, 160), size = rng.range(108, 130), clip;
    if (shape === "circle") clip = circle(cx, cy, size);
    else if (shape === "square") clip = rrect(cx, cy, size * 1.6, size * 1.6, rng.pick([0, Math.PI / 4]));
    else clip = poly([[cx, cy - size * 1.15], [cx + size * 1.15, cy + size * 0.85], [cx - size * 1.15, cy + size * 0.85]]);
    var lines = [], c = Math.cos(ang), s = Math.sin(ang);
    for (var o = -300; o <= 300; o += pitch) {
      var px = cx + o * -s, py = cy + o * c;
      lines.push(line(px - 400 * c, py - 400 * s, px + 400 * c, py + 400 * s, lw));
    }
    // The solid twin: same shape, offset, in accent, under the stripes.
    var off = rng.range(26, 46), solid;
    var ox = rng.pick([-1, 1]) * off, oy = off * rng.range(0.4, 1);
    if (shape === "circle") solid = circle(cx + ox, cy + oy, size);
    else if (shape === "square") solid = rrect(cx + ox, cy + oy, size * 1.6, size * 1.6, 0);
    else solid = poly([[cx + ox, cy + oy - size * 1.15], [cx + ox + size * 1.15, cy + oy + size * 0.85], [cx + ox - size * 1.15, cy + oy + size * 0.85]]);
    return [layer(B, [solid], { clip: fieldL(4) }), layer(A, lines, { clip: clip })];
  };

  F.orbits = function (rng, pal) {
    var A = pal[1], B = pal[2];
    var cx = rng.range(160, 200), cy = rng.range(120, 160), pr = rng.range(48, 70);
    var tilt = rng.range(-0.6, -0.2), n = rng.int(2, 3), lw = rng.pick([5, 6, 8]);
    var orbits = [], moons = [], planet = [circle(cx, cy, pr)];
    for (var i = 0; i < n; i++) {
      var rx = pr + 30 + i * rng.range(30, 40), ry = rx * rng.range(0.3, 0.42);
      orbits.push(Object.assign(ellipse(cx, cy, rx, ry, tilt), { lw: lw }));
      var a = rng.range(0, 2 * Math.PI);
      var mx = cx + rx * Math.cos(a) * Math.cos(tilt) - ry * Math.sin(a) * Math.sin(tilt);
      var my = cy + rx * Math.cos(a) * Math.sin(tilt) + ry * Math.sin(a) * Math.cos(tilt);
      moons.push(circle(mx, my, rng.range(10, 18)));
    }
    if (rng.chance(0.5)) moons.push(circle(rng.range(30, 90), rng.range(30, 80), rng.range(10, 18)));
    var stars = [];
    var k = rng.int(4, 9);
    for (var j = 0; j < k; j++) {
      var sx = rng.range(10, W - 10), sy = rng.range(10, CALM_Y - 20), sr = rng.range(1.6, 3.2);
      stars.push(circle(sx, sy, sr));
    }
    return [layer(A, stars.concat(orbits), { clip: fieldL(4) }), layer(A, planet), layer(B, moons)];
  };

  // ---------- main ----------
  function generateCover(input) {
    input = input || {};
    var pal = normalizePalette(input.palette);
    var pattern = PATTERNS.indexOf(String(input.pattern || "").toLowerCase().trim()) >= 0
      ? String(input.pattern).toLowerCase().trim()
      : PATTERNS[Number(normalizeSeed(input.seed) % BigInt(PATTERNS.length))];
    var seed = normalizeSeed(input.seed);
    var rng = new SplitMix64(seed);
    var layers = F[pattern](rng, pal);

    // Risograph: one plate slightly off-register; overprint on light paper.
    var lightBg = lum(pal[0]) > 0.4;
    if (layers.length > 1 && rng.chance(0.75)) {
      var target = layers[layers.length - 1];
      target.dx = rng.pick([-2, -1.5, -1, 1, 1.5, 2]);
      target.dy = rng.pick([-1.5, -1, 1, 1.5]);
    }
    // Overprint the accent plate on light paper (the third colour where plates cross),
    // except where a family wants the accent to stay clean.
    if (lightBg) layers.forEach(function (l) { if (l.color === pal[2] && !l.solid && rng.chance(0.6)) l.blend = "multiply"; });
    layers = layers.filter(function (l) { return l.items.length > 0; });
    layers.forEach(function (l) { delete l.solid; });

    var titleColor = contrast(INK, pal[0]) >= contrast(PAPER, pal[0]) ? INK : PAPER;
    return {
      width: W, height: H, bg: pal[0], palette: pal, pattern: pattern, seed: seed.toString(),
      title: typeof input.title === "string" ? input.title : "",
      titleColor: titleColor, layers: layers
    };
  }

  // ---------- SVG serializer (web page, contact sheets, server-side) ----------
  function dString(d) { return d.map(function (c) { return c[0] + c.slice(1).join(" "); }).join(""); }
  function primSVG(p, color) {
    var fill = p.color || color, attrs;
    var paint = p.lw ? 'fill="none" stroke="' + fill + '" stroke-width="' + p.lw + '"' + (p.cap ? ' stroke-linecap="' + p.cap + '"' : "") : 'fill="' + fill + '"';
    if (p.rule === "evenodd") paint += ' fill-rule="evenodd"';
    if (p.t === "rect") attrs = '<rect x="' + p.x + '" y="' + p.y + '" width="' + p.w + '" height="' + p.h + '" ';
    else if (p.t === "circle") attrs = '<circle cx="' + p.cx + '" cy="' + p.cy + '" r="' + p.r + '" ';
    else attrs = '<path d="' + dString(p.d) + '" ';
    return attrs + paint + "/>";
  }
  function coverToSVG(cover, opts) {
    opts = opts || {};
    var id = opts.idPrefix || "c" + cover.seed.slice(-6);
    var out = ['<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' + cover.width + " " + cover.height + '"' + (opts.size ? ' width="' + opts.size[0] + '" height="' + opts.size[1] + '"' : "") + ">"];
    var defs = [];
    out.push('<rect width="' + cover.width + '" height="' + cover.height + '" fill="' + cover.bg + '"/>');
    cover.layers.forEach(function (l, i) {
      var clipAttr = "";
      if (l.clip) { defs.push('<clipPath id="' + id + "k" + i + '">' + primSVG(l.clip, "#000") + "</clipPath>"); clipAttr = ' clip-path="url(#' + id + "k" + i + ')"'; }
      var g = '<g' + clipAttr + (l.blend === "multiply" ? ' style="mix-blend-mode:multiply"' : "") + '><g transform="translate(' + l.dx + " " + l.dy + ')">';
      g += l.items.map(function (p) { return primSVG(p, l.color); }).join("") + "</g></g>";
      out.push(g);
    });
    if (opts.grain !== false) {
      defs.push('<filter id="' + id + 'n" x="0" y="0" width="100%" height="100%"><feTurbulence type="fractalNoise" baseFrequency="0.9" numOctaves="2" stitchTiles="stitch"/><feColorMatrix values="0 0 0 0 0  0 0 0 0 0  0 0 0 0 0  0 0 0 -1.6 1.1"/></filter>');
      out.push('<rect width="100%" height="100%" filter="url(#' + id + 'n)" opacity="0.10" style="mix-blend-mode:multiply"/>');
    }
    if (defs.length) out.splice(1, 0, "<defs>" + defs.join("") + "</defs>");
    out.push("</svg>");
    return out.join("");
  }

  var api = {
    generateCover: generateCover,
    coverToSVG: coverToSVG,
    SplitMix64: SplitMix64,
    normalizeSeed: normalizeSeed,
    normalizePalette: normalizePalette,
    PATTERNS: PATTERNS.slice(),
    version: 1
  };
  root.CurioCover = api;
  if (typeof module !== "undefined" && module.exports) module.exports = api;
})(typeof globalThis !== "undefined" ? globalThis : this);
