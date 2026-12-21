// Canvas artwork used only to export the native sprite sheets.
// warm, hot and inferno adapt Chirag's Fire flame. See Assets/Flame-LICENSE.txt.
const tau = Math.PI * 2;
const clamp = (value, low, high) => Math.min(high, Math.max(low, value));
const celPoses = [
  { at: 0.0, knots: [
    [-0.476, -0.267, 0.0686, 0.1246, -0.1126, -0.2046],
    [-0.3025, -0.7424, 0.3149, 0.3487, -0.0691, -0.0765],
    [-0.0286, -0.9509, -0.0042, 0.137, 0.2354, 0.0923],
    [0.2019, -0.541, -0.6167, -0.2408, 0.1298, 0.0507],
    [0.4101, -0.2818, -0.2359, -0.1134, 0.2089, 0.1004],
    [0.4388, -0.0812, 0.0759, -0.0391, -0.1551, 0.08],
    [-0.0025, -0.0016, 0.1483, -0.0149, -0.2294, 0.0138],
  ] },
  { at: 0.120974, knots: [
    [-0.3797, -0.2398, -0.0152, 0.0272, 0.2977, -0.1545],
    [-0.1683, -0.6542, -0.2824, 0.131, 0.1547, -0.0568],
    [-0.1803, -0.8682, 0.1222, 0.1114, 0.5285, 0.188],
    [0.1231, -0.5226, -0.2558, -0.1142, 0.202, 0.111],
    [0.4407, -0.2677, -0.0723, -0.0992, 0.0555, 0.0984],
    [0.4188, -0.0789, 0.0759, -0.0391, -0.1551, 0.08],
    [-0.0025, -0.0016, 0.1483, -0.0149, -0.2531, 0.0032],
  ] },
  { at: 0.201613, knots: [
    [-0.3286, -0.2099, 0.0588, 0.1419, -0.099, -0.2389],
    [-0.0529, -0.5963, 0.0636, 0.1156, -0.0434, -0.0788],
    [-0.1531, -0.797, -0.1471, 0.0782, -0.0203, 0.1222],
    [0.1998, -0.4231, 0.2486, -0.1866, -0.0816, 0.0612],
    [0.3855, -0.2503, -0.0968, -0.0646, 0.1656, 0.1106],
    [0.4388, -0.0812, 0.0759, -0.0391, -0.1551, 0.08],
    [-0.0025, -0.0016, 0.1483, -0.0149, -0.2294, 0.0138],
  ] },
  { at: 0.322587, knots: [
    [-0.3484, -0.2286, -0.092, 0.1026, 0.357, -0.189],
    [-0.1693, -0.5417, -0.022, 0.0943, -0.0199, -0.1046],
    [0.0013, -0.6902, -0.0824, 0.057, 0.0184, 0.1176],
    [0.3047, -0.3646, -0.4453, -0.1969, 0.0306, 0.0346],
    [0.4176, -0.2109, -0.0352, -0.0378, 0.0352, 0.0378],
    [0.4159, -0.0754, 0.0759, -0.0391, -0.1551, 0.08],
    [-0.0025, -0.0016, 0.1483, -0.0149, -0.2294, 0.0138],
  ] },
  { at: 0.403226, knots: [
    [-0.2538, -0.2328, -0.0806, 0.1514, -0.0308, -0.1572],
    [-0.0107, -0.481, -0.0791, 0.0801, -0.0043, -0.1217],
    [-0.1232, -0.6891, -0.0392, 0.0429, 0.0443, 0.1146],
    [0.2246, -0.3069, 0.0321, -0.2562, 0.0115, 0.0191],
    [0.3786, -0.1828, -0.1319, -0.0769, 0.0896, 0.0638],
    [0.4007, -0.0716, 0.0759, -0.0391, -0.1551, 0.08],
    [-0.0025, -0.0016, 0.1483, -0.0149, -0.2294, 0.0138],
  ] },
  { at: 0.5242, knots: [
    [-0.2861, -0.2205, -0.1853, 0.034, 0.3598, -0.0881],
    [-0.1272, -0.5751, 0.0065, 0.1014, 0.0003, -0.0602],
    [-0.0117, -0.755, 0.012, 0.1099, 0.1017, 0.0569],
    [0.2654, -0.4749, -0.3795, -0.1062, 0.2455, 0.075],
    [0.3827, -0.2233, -0.1109, -0.0696, 0.1352, 0.0919],
    [0.4111, -0.077, 0.0759, -0.0391, -0.1551, 0.08],
    [-0.0025, -0.0016, 0.1483, -0.0149, -0.2294, 0.0138],
  ] },
  { at: 0.604838, knots: [
    [-0.2774, -0.2132, 0.032, 0.1428, -0.0408, -0.1826],
    [-0.0496, -0.6424, 0.0636, 0.1156, -0.0434, -0.0788],
    [-0.0882, -0.874, -0.1471, 0.0782, -0.0107, 0.1611],
    [0.2212, -0.4767, 0.2064, -0.1403, -0.0787, 0.0535],
    [0.3855, -0.2503, -0.0968, -0.0646, 0.1656, 0.1106],
    [0.4181, -0.0806, 0.0759, -0.0391, -0.1551, 0.08],
    [-0.0025, -0.0016, 0.1483, -0.0149, -0.2294, 0.0138],
  ] },
  { at: 0.725813, knots: [
    [-0.418, -0.2599, -0.0565, 0.1343, 0.1968, -0.1558],
    [-0.2461, -0.5783, -0.0622, 0.0576, 0.2372, -0.1595],
    [-0.1774, -0.9524, 0.3185, 0.2239, 0.6046, 0.2324],
    [0.1334, -0.5554, -0.1541, -0.1807, 0.0802, 0.1014],
    [0.5067, -0.2958, -0.1179, -0.072, 0.12, 0.0825],
    [0.4076, -0.0752, 0.0759, -0.0391, -0.1551, 0.08],
    [-0.0025, -0.0016, 0.1806, -0.0132, -0.233, -0.0128],
  ] },
  { at: 0.806451, knots: [
    [-0.4717, -0.3236, -0.1155, 0.1286, 0.3776, -0.212],
    [-0.1611, -0.724, 0.0057, 0.0964, 0.0455, -0.1147],
    [-0.089, -0.9836, 0.147, 0.1329, 0.3049, 0.0941],
    [0.2645, -0.5453, -0.3945, -0.2077, 0.1861, 0.1333],
    [0.4299, -0.2816, -0.1319, -0.0769, 0.0896, 0.0638],
    [0.4007, -0.0716, 0.0759, -0.0391, -0.1551, 0.08],
    [-0.0025, -0.0016, 0.1483, -0.0149, -0.2294, 0.0138],
  ] },
  { at: 0.927426, knots: [
    [-0.2188, -0.2771, -0.2256, 0.1683, 0.1257, -0.105],
    [-0.1525, -0.6326, -0.1572, 0.1905, 0.1055, -0.1501],
    [-0.1898, -0.9146, 0.1215, 0.0899, 0.4458, 0.0888],
    [0.1638, -0.5117, -0.3064, -0.1094, 0.1509, 0.0817],
    [0.4647, -0.2405, 0.0136, -0.1126, 0.0029, 0.0788],
    [0.4245, -0.0776, 0.0759, -0.0391, -0.1551, 0.08],
    [-0.0025, -0.0016, 0.1483, -0.0149, -0.2294, 0.0138],
  ] },
];

function paint(ctx, path, top, bottom, stops) {
  const gradient = ctx.createLinearGradient(0, top, 0, bottom);
  for (const [offset, color] of stops) gradient.addColorStop(offset, color);
  ctx.fillStyle = gradient;
  ctx.fill(path);
}

// The first four tiers share a core gradient. Blast keeps its original colours.
const shellColours = [[0, "#ffc55a"], [0.47, "#ff862d"], [0.8, "#f44b21"], [1, "#c82920"]];
const coreColours = [[0, "#fff3ad"], [0.46, "#ffd45d"], [0.82, "#ffab33"], [1, "#ff7423"]];

// Every frequency is integral over the six-second take, including the slower
// gusts. A bend reaches the shoulder before the tip, leaving the foot planted.
const wrap = u => u - Math.floor(u);
const wave = (u, beats, offset = 0) => Math.sin(tau * (u * beats + offset));
function smoothUnit(n) {
  const t = clamp(n, 0, 1);
  return t * t * (3 - 2 * t);
}

function wind(tier, u) {
  const beats = [3, 4, 6, 11, 13][tier];
  const gust = 0.11 * wave(u, 1, 0.26) + 0.045 * wave(u, 3, 0.11);
  const sweep = wave(u, beats, gust - 0.16);
  return (0.76 + 0.12 * wave(u, 2, 0.4)) * sweep
    + 0.20 * wave(u, beats - 2, 0.42) + 0.10 * wave(u, beats + 3, 0.08);
}

function drawCalm(ctx, u) {
  const base = 86;
  const tipX = 53 + 5.8 * wind(0, u - 0.052);
  const shoulder = 2.1 * wind(0, u - 0.016);
  const tipY = 23;
  const p = new Path2D();
  p.moveTo(51, base);
  p.bezierCurveTo(36, base + 1, 26, base - 10, 30, base - 23);
  p.bezierCurveTo(33 + shoulder, base - 36, 46 + 1.8 * shoulder, tipY + 19, tipX, tipY);
  p.bezierCurveTo(52 + shoulder, tipY + 18, 68 + shoulder, base - 46, 70, base - 26);
  p.bezierCurveTo(69, base - 8, 66, base + 1, 51, base);
  p.closePath();
  paint(ctx, p, tipY, base, shellColours);
  const coreTop = base - 30;
  const coreTip = 52 + 4.5 * wind(0, u + 0.008);
  ctx.save();
  ctx.clip(p);
  paint(ctx, innerFlame(base - 3, coreTop, 51, coreTip, 12), coreTop, base, coreColours);
  ctx.restore();
}

function innerFlame(base, top, middle, tip, width) {
  const height = base - top;
  const p = new Path2D();
  p.moveTo(middle, base);
  p.bezierCurveTo(middle - width * 0.85, base, middle - width, base - height * 0.17,
    middle - width * 0.91, base - height * 0.34);
  p.bezierCurveTo(middle - width * 0.72, base - height * 0.59, tip - width * 0.18, top + height * 0.23,
    tip, top);
  p.bezierCurveTo(tip + width * 0.03, top + height * 0.27, middle + width, base - height * 0.56,
    middle + width, base - height * 0.29);
  p.bezierCurveTo(middle + width, base - height * 0.11, middle + width * 0.5, base, middle, base);
  p.closePath();
  return p;
}

const warmOutline = [
  [-0.52381,-0.37209,-0.07143,0.21705,0.03929,-0.11938],
  [-0.2493,-0.69154,-0.12391,0.10648,0.10138,-0.08712],
  [0.04762,-1.0,-0.08571,0.12558,-0.01143,0.12651],
  [0.23123,-0.70427,-0.10224,-0.08379,0.11076,0.09077],
  [0.47619,-0.3876,-0.01238,-0.13705,0.0219,0.12124],
  [0.36739,-0.11094,0.08208,-0.0637,-0.09636,0.07478],
  [0.0,0.0,0.12857,0.0,-0.35714,0.0],
];

// Warm's original four cubics, split at three points to correspond to the animated
// shoulder and tip. The lower knots keep their exact rounded contour.
const knotMotion = [0, 0.48, 0.54, 0.33, 0, 0, 0];

// The original cel poses have unequal spacing. Blend their periodic neighbours
// with a compact, smooth kernel so a key pose never introduces a velocity step.
function familyKnots(phase) {
  const u = wrap(phase);
  const poses = [];
  let sum = 0;
  for (const pose of celPoses) {
    const distance = Math.abs(u - pose.at);
    const t = Math.min(distance, 1 - distance) / 0.19;
    if (t >= 1) continue;
    const weight = (1 - t * t) ** 4;
    poses.push({ pose, weight });
    sum += weight;
  }
  return warmOutline.map((knot, j) => knot.map((v, k) => {
    if (k % 2 === 1 || !knotMotion[j]) return v;
    let animated = 0;
    for (const { pose, weight } of poses) animated += pose.knots[j][k] * weight;
    return v + knotMotion[j] * (animated / sum - v);
  }));
}

function bend(tier, u, level, amplitude) {
  const h = clamp((level - 0.16) / 0.84, 0, 1);
  const lag = [0, 0.061, 0.050, 0.034][tier];
  return amplitude * h * h * wind(tier, u - lag * h);
}

// A knot stores the vertex and its incoming and outgoing tangent offsets.
// Only the horizontal positions change, even when the tip blows back.
function warmPath(u, points) {
  const at = ([x, y, ...handles], handle) => {
    if (handle !== undefined) {
      x += handles[handle];
      y += handles[handle + 1];
    }
    return [51 + 50 * x + bend(1, u, -y, 11), 89 + 72 * y];
  };
  const path = new Path2D();
  path.moveTo(...at(points[0]));
  for (let j = 0; j < points.length; j++) {
    const next = points[(j + 1) % points.length];
    path.bezierCurveTo(...at(points[j], 2), ...at(next, 0), ...at(next));
  }
  path.closePath();
  return path;
}

// A gust lifts a shoulder into a second tongue before the taller tip reacts.
// The two sides have different rise times and share the same flowing outline.
const leftJet = { side: -1, phase: 0.16, beats: 7 };
const rightJet = { side: 1, phase: 0.52, beats: 9 };

function jetTip(u, tier, jet) {
  const { side, phase } = jet;
  const pulse = wave(u, jet.beats, phase + 0.085 * wave(u, 3, phase));
  const lift = 0.72 * pulse + 0.28 * wave(u, 4, phase);
  const drift = wind(tier, u - 0.021 + side * 0.006);
  const x = 50 + side * (22 + lift * 1.8) + 6.8 * drift;
  const y = (tier === 2 ? 32 : side < 0 ? 26 : 33) - 8.5 * lift;
  return [x, y];
}

function forkedOutline(u, tier, main, amplitude) {
  const fierce = tier === 3;
  const base = fierce ? 91 : 90, top = fierce ? 9 : 13;
  const tip = 51 + main[2][0] * 57 + bend(tier, u, 1, amplitude);
  const neck = 50 + bend(tier, u, 0.79, amplitude) + 2.2 * wave(u, 7);
  const body = 50 + bend(tier, u, 0.57, amplitude);
  const [lx, ly] = jetTip(u, tier, leftJet);
  const valley = body - 10;
  const notch = 0.53 * ly + 27 + 2.0 * wave(u, 7, 0.31);
  const left = fierce ? 18 : 21;
  const p = new Path2D();
  p.moveTo(50, base);
  p.bezierCurveTo(30, base, left, 80, left, 62);
  p.bezierCurveTo(left, 49, lx + 3, ly + 13, lx, ly);
  p.bezierCurveTo(lx + 6, ly + 5, valley - 1.5, notch - 5, valley, notch);
  p.bezierCurveTo(valley + 5, notch - 7, neck - 3, top + 14, tip, top);
  if (fierce) {
    const [rx, ry] = jetTip(u, tier, rightJet);
    const hollow = body + 10;
    const ridge = 0.54 * ry + 27 + 2 * wave(u, 9, 0.67);
    p.bezierCurveTo(neck + 9, top + 12, hollow + 1, ridge - 14, hollow, ridge);
    p.bezierCurveTo(hollow + 4.5, ridge - 2, rx - 6, ry + 6, rx, ry);
    p.bezierCurveTo(rx - 2, ry + 13, 82, 46, 82, 62);
  } else {
    p.bezierCurveTo(neck + 9, top + 17, 79, 42 + 3 * wave(u, 4), 79, 62);
  }
  p.bezierCurveTo(fierce ? 82 : 79, 81, 69, base, 50, base);
  p.closePath();
  return p;
}

function drawCartoon(ctx, tier, u) {
  const single = tier === 1;
  const triple = tier === 3;
  const height = single ? 72 : triple ? 82 : 77;
  const width = single ? 50 : triple ? 62 : 55;
  const amplitude = single ? 11 : triple ? 22 : 18;
  const base = single ? 89 : triple ? 91 : 90;
  const flow = (single ? 3 : triple ? 5 : 4) * u + 0.59;
  const main = familyKnots(flow);
  const top = base - height;
  const shell = single
    ? warmPath(u, main)
    : forkedOutline(u, tier, main, amplitude);

  paint(ctx, shell, top, base, shellColours);
  ctx.save();
  ctx.clip(shell);
  const coreTop = base - height * (triple ? 0.58 : 0.54);
  const coreTip = 52 + amplitude * 0.44 * wind(tier, u - 0.009);
  const coreWidth = width * (0.255 + 0.015 * wave(u, 7, 0.2));
  paint(ctx, innerFlame(base - 4, coreTop, 50.5, coreTip, coreWidth), coreTop, base, coreColours);
  ctx.restore();
}

// Each ember leaves a moving crest. Store its position at release so wrapping
// the clock cannot pull it back onto a different flame.
const fierceFan = [
  { delay: 0, life: 0.079, dx: 18, rise: 18, size: 2.45 },
  { delay: 0.008, life: 0.085, dx: 10, rise: 24, size: 2.05 },
  { delay: 0.015, life: 0.063, dx: 22, rise: 13, size: 1.70 },
];

function emit(birth, side, count, origin) {
  return fierceFan.slice(0, count).map((flake, i) => {
    const born = wrap(birth + flake.delay * (1 + 0.24 * wave(birth, 11)));
    const spread = wave(birth, 7, i * 0.34 + side * 0.08);
    const [x, y] = origin(born);
    const dx = side * (flake.dx + 3.4 * spread) + 4 * wind(4, born);
    return {
      born, x, y, index: i, life: flake.life + 0.008 * spread, size: flake.size,
      dx: clamp(x + dx, 5, 95) - x,
      rise: Math.min(y - 5, flake.rise - 3 * spread),
    };
  });
}
const fierceSparks = [leftJet, rightJet].flatMap(jet =>
  Array.from({length: jet.beats}, (_, i) => {
    const birth = (i + 0.27 - jet.phase) / jet.beats;
    const count = [3, 1, 2, 3, 2, 1][i % 6];
    return emit(birth, jet.side, count, u => jetTip(u, 3, jet));
  }).flat()
);

function drawFierceSparks(ctx, u, sizePt) {
  const small = sizePt <= 13;
  for (const s of fierceSparks) {
    const age = wrap(u - s.born) / s.life;
    if (age >= 1) continue;
    const travel = 1 - (1 - age) ** 2.4;
    const lift = 1.55 * age - 0.55 * age * age;
    const x = s.x + s.dx * travel, y = s.y - s.rise * lift;
    const angle = Math.atan2(-s.rise * (1.55 - 1.1 * age), s.dx * 2.4 * (1 - age) ** 1.4);
    const light = smoothUnit(age / 0.18) * smoothUnit((1 - age) / 0.5);
    const radius = s.size * (small ? 1.45 : 1) * (0.58 + 0.42 * light);
    const length = radius * (2.55 - 1.45 * age);
    ctx.save();
    ctx.translate(x, y);
    ctx.rotate(angle);
    ctx.globalAlpha = light;
    ctx.fillStyle = s.index % 2 ? "#ffe58b" : "#ffb641";
    ctx.beginPath();
    ctx.moveTo(-length, 0);
    ctx.quadraticCurveTo(length * 0.35, -radius * 1.7, length * 0.8, -radius * 0.48);
    ctx.quadraticCurveTo(length * 1.35, radius * 0.9, -length, 0);
    ctx.fill();
    ctx.restore();
  }
}

// Keep the 0.22.11 blast outline, core and spark timing independent of inferno.
const burstCoreColours = [[0, "#ffe88e"], [0.42, "#ffc24d"], [0.82, "#ff912d"], [1, "#ff6e25"]];
// Each curl is born on the shoulder and travels up the same continuous outline.
const curls = [
  { born: 0.00, life: 0.66, side: -1, span: 0.23, force: 1.18, flakes: 5 },
  { born: 0.18, life: 0.65, side:  1, span: 0.20, force: 0.94, flakes: 2 },
  { born: 0.40, life: 0.51, side: -1, span: 0.17, force: 0.78, flakes: 3 },
  { born: 0.68, life: 0.62, side: -1, span: 0.21, force: 1.07, flakes: 2 },
  { born: 0.79, life: 0.59, side:  1, span: 0.23, force: 1.06, flakes: 5 },
];
function risingCurls(u) {
  const active = [];
  for (const curl of curls) {
    const age = wrap(u - curl.born) / curl.life;
    if (age >= 1) continue;
    const level = -0.14 + 1.30 * age;
    const strength = curl.force * smoothUnit((level + 0.04) / 0.25)
      * smoothUnit((0.94 - level) / 0.34);
    active.push({ ...curl, level, strength });
  }
  return active;
}

// Cubic offsets across one fold: full outer lip, pointed crest, hollow behind it.
const foldShape = [
  [-1, -0.14, [0, 0], [0.02, 0], [0.52, -0.42], [0.45, -1.18]],
  [-0.14, 0.36, [0.45, -1.18], [0.42, -0.70], [-0.57, 0.46], [-0.73, 0.22]],
  [0.36, 1, [-0.73, 0.22], [-0.70, 0], [-0.10, 0], [0, 0]],
];
function contourPoint(h, side, u, active, relief) {
  const drift = 14 * h * h + h * (5 * Math.sin(tau * (3 * u - h * 0.85))
    + 2.4 * Math.sin(tau * (u - h * 0.64)));
  let x = 49 + drift + side * 31 * Math.cos(h * Math.PI / 2) ** 1.35;
  let y = 64 - 53 * h;
  for (const curl of active) {
    if (curl.side !== side) continue;
    const r = (h - curl.level) / curl.span;
    if (r <= -1 || r >= 1) continue;
    const [lo, hi, a, b, c, d] = foldShape.find(part => r <= part[1]);
    const t = (r - lo) / (hi - lo), v = 1 - t;
    const amp = curl.strength * relief * smoothUnit(h / 0.15) * smoothUnit((1 - h) / 0.14);
    const cubic = k => v*v*v*a[k] + 3*v*v*t*b[k] + 3*v*t*t*c[k] + t*t*t*d[k];
    const lift = amp * cubic(1);
    x += side * 10 * amp * cubic(0) - 3.7 * lift;
    y += 13 * lift;
  }
  return [x, y];
}

function plumePath(u, relief) {
  const active = risingCurls(u);
  const shell = new Path2D();
  shell.moveTo(18, 64);
  for (const side of [-1, 1]) {
    // Include the exact crease knots to keep small travelling points crisp.
    const levels = Array.from({length: 45}, (_, i) => i / 44);
    for (const curl of active) {
      if (curl.side !== side) continue;
      for (const knot of [-1, -0.14, 0.36, 1]) {
        const h = curl.level + curl.span * knot;
        if (h > 0 && h < 1) levels.push(h);
      }
    }
    levels.sort((a, b) => -side * (a - b));
    for (const h of levels) shell.lineTo(...contourPoint(h, side, u, active, relief));
  }
  shell.bezierCurveTo(80, 81, 68, 92, 49, 92);
  shell.bezierCurveTo(31, 92, 18, 82, 18, 64);
  shell.closePath();
  return shell;
}

const burstFan = [
  { delay: 0, life: 0.27, dx: 21, rise: 16, size: 2.6 },
  { delay: 0.018, life: 0.31, dx: 10, rise: 25, size: 2.0 },
  { delay: 0.042, life: 0.23, dx: 25, rise: 10, size: 1.45 },
  { delay: 0.10, life: 0.29, dx: 6, rise: 19, size: 1.7 },
  { delay: 0.14, life: 0.21, dx: 15, rise: 8, size: 1.3 },
];
function makeSpark(born, x, y, side, flake, index) {
  return { born, x, y, index, life: flake.life, size: flake.size,
    dx: clamp(x + side * flake.dx + 3, 8, 92) - x, rise: Math.min(y - 8, flake.rise) };
}
const burstSparks = curls.flatMap(curl => burstFan.slice(0, curl.flakes).map((flake, index) => {
  const age = 0.48 + flake.delay;
  const born = wrap(curl.born + age * curl.life);
  const h = -0.14 + 1.30 * age - 0.14 * curl.span;
  const [x, y] = contourPoint(h, curl.side, born, risingCurls(born), 1);
  return makeSpark(born, x, y, curl.side, flake, index);
}));

function drawBurstSparks(ctx, u, sizePt) {
  const limit = sizePt <= 13 ? 3 : sizePt <= 32 ? 4 : burstFan.length;
  for (const s of burstSparks) {
    const age = wrap(u - s.born) / s.life;
    if (age < 0 || age >= 1 || s.index >= limit) continue;
    const travel = 1 - (1 - age) ** 2.7;
    const lift = 2.3 * age - 1.3 * age * age;
    const x = s.x + s.dx * travel, y = s.y - s.rise * lift;
    const angle = Math.atan2(-s.rise * (2.3 - 2.6 * age), s.dx * 2.7 * (1 - age) ** 1.7);
    const fade = Math.min(1, (1 - age) / 0.34);
    const radius = s.size * (sizePt <= 13 ? 1.48 : 1) * (0.62 + 0.38 * fade);
    const length = radius * (1.45 + 1.45 * (1 - age));
    ctx.save();
    ctx.translate(x, y);
    ctx.rotate(angle);
    ctx.globalAlpha = fade;
    ctx.fillStyle = s.index === 0 || s.index === 3 ? "#ffb441" : "#ffdb74";
    ctx.beginPath();
    ctx.moveTo(-length, 0);
    ctx.quadraticCurveTo(length * 0.35, -radius * 1.7, length * 0.8, -radius * 0.48);
    ctx.quadraticCurveTo(length * 1.35, radius * 0.9, -length, 0);
    ctx.fill();
    ctx.restore();
  }
}

function drawBurst(ctx, u) {
  const shell = plumePath(u, 1);
  paint(ctx, shell, 11, 92, shellColours);
  ctx.save();
  ctx.clip(shell);
  ctx.translate(49, 88);
  ctx.scale(0.58, 0.60);
  ctx.translate(-49, -92);
  paint(ctx, plumePath(wrap(u + 0.044), 0.30), 11, 92, burstCoreColours);
  ctx.restore();
}

function renderFlameFrame(canvas, tier, phase, sizePt) {
  const ctx = canvas.getContext("2d");
  ctx.resetTransform();
  ctx.clearRect(0, 0, canvas.width, canvas.height);
  ctx.scale(canvas.width / 100, canvas.height / 100);
  if (tier === 0) drawCalm(ctx, phase);
  else if (tier === 4) drawBurst(ctx, phase);
  else drawCartoon(ctx, tier, phase);
  if (tier === 3) drawFierceSparks(ctx, phase, sizePt);
  if (tier === 4) drawBurstSparks(ctx, phase, sizePt);
}

// Keep the artwork centred on a single box for the entire take. Cropping each
// pose independently makes even the anchored foot wobble as the sparks fly.
function frameCrop(frame, tier, sizePt, frames, pixels) {
  const union = document.createElement("canvas");
  union.width = union.height = frame.width;
  const mask = union.getContext("2d", { willReadFrequently: true });
  for (let i = 0; i < frames; i++) {
    renderFlameFrame(frame, tier, i / frames, sizePt);
    mask.drawImage(frame, 0, 0);
  }
  const { data, width, height } = mask.getImageData(0, 0, union.width, union.height);
  let left = width, right = 0, top = height, bottom = 0;
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      if (data[(y * width + x) * 4 + 3] <= 16) continue;
      left = Math.min(left, x);
      right = Math.max(right, x + 1);
      top = Math.min(top, y);
      bottom = Math.max(bottom, y + 1);
    }
  }
  if (left >= right || top >= bottom) throw new Error("Empty flame");
  // Leave one transparent pixel on each edge of a cell.
  const side = Math.max(right - left, bottom - top) * pixels / (pixels - 2);
  return [(right + left - side) / 2, (bottom + top - side) / 2, side, side];
}

function renderFlameSheet({ tier, pixels, sizePt }) {
  // Retain the original blast grid. AppKit crops and downsamples it after export.
  const blast = tier === 4;
  const columns = blast ? 9 : 20, rows = blast ? 5 : 18, frames = columns * rows;
  const frame = document.createElement("canvas");
  frame.width = frame.height = blast ? pixels : 200;
  // The original blast uses the default rasterizer. Changing it also changes antialiasing.
  if (!blast) frame.getContext("2d", { willReadFrequently: true });
  const crop = blast ? [0, 0, pixels, pixels] : frameCrop(frame, tier, sizePt, frames, pixels);
  const sheet = document.createElement("canvas");
  sheet.width = columns * pixels;
  sheet.height = rows * pixels;
  const ctx = sheet.getContext("2d", { willReadFrequently: true });
  ctx.imageSmoothingQuality = "high";
  for (let i = 0; i < frames; i++) {
    renderFlameFrame(frame, tier, i / frames, sizePt);
    const col = i % columns, row = Math.floor(i / columns);
    ctx.drawImage(frame, ...crop, col * pixels, row * pixels, pixels, pixels);
  }
  return sheet;
}
