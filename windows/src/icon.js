// Draws the tray icon in code (a red spider mask with white eyes), so no image files are needed.
const { nativeImage } = require('electron');

// Teardrop lens (same shape as the face): sharp point at the outer top, round towards the nose.
// Built as a polygon from the three quadratic curves, in 0..1 face coordinates (left eye).
const LENS = (() => {
  const X0 = 0.17, Y0 = 0.36, W = 0.30, H = 0.26;
  const P = (u, v) => [X0 + u * W, Y0 + v * H];
  const segs = [[P(0, 0), P(0.8, 0.02), P(1, 0.78)], [P(1, 0.78), P(1.02, 1.04), P(0.55, 1)], [P(0.55, 1), P(0.12, 0.85), P(0, 0)]];
  const pts = [];
  for (const [a, c, b] of segs) for (let t = 0; t < 1; t += 0.05) {
    const m = 1 - t;
    pts.push([m * m * a[0] + 2 * m * t * c[0] + t * t * b[0], m * m * a[1] + 2 * m * t * c[1] + t * t * b[1]]);
  }
  return pts;
})();

function inPoly(x, y, poly) {
  let inside = false;
  for (let i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    const [xi, yi] = poly[i], [xj, yj] = poly[j];
    if ((yi > y) !== (yj > y) && x < ((xj - xi) * (y - yi)) / (yj - yi) + xi) inside = !inside;
  }
  return inside;
}

function inEye(x, y, left) { return inPoly(left ? x : 1 - x, y, LENS); }

function makeIcon(size = 32) {
  const buf = Buffer.alloc(size * size * 4);
  const c = (size - 1) / 2, r = size / 2 - 0.5;
  for (let py = 0; py < size; py++) {
    for (let px = 0; px < size; px++) {
      const i = (py * size + px) * 4;
      const d = Math.hypot(px - c, py - c);
      let rgba = [0, 0, 0, 0];
      if (d <= r) {
        const x = px / size, y = py / size;
        const eye = inEye(x, y, x < 0.5);
        const k = 0.055, rim = !eye && [[-k, 0], [k, 0], [0, -k], [0, k], [-k, -k], [k, k], [-k, k], [k, -k]].some(([ox, oy]) => inEye(x + ox, y + oy, x < 0.5));
        if (d > r - 1.6) rgba = [0, 0, 0, 255];
        else if (eye) rgba = [255, 255, 255, 255];
        else if (rim) rgba = [0, 0, 0, 255];
        else rgba = [220, 22, 30, 255];
      }
      buf[i] = rgba[2]; buf[i + 1] = rgba[1]; buf[i + 2] = rgba[0]; buf[i + 3] = rgba[3]; // BGRA
    }
  }
  return nativeImage.createFromBitmap(buf, { width: size, height: size });
}

module.exports = { makeIcon };
