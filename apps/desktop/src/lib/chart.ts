// Small helpers for the hand-drawn SVG charts.

export interface Pt { x: number; y: number }

/** A smooth line through the points that never overshoots (monotone in x), as in the macOS charts. */
export function monotonePath(points: Pt[]): string {
  const n = points.length;
  if (n === 0) return "";
  if (n === 1) return `M${points[0].x},${points[0].y}`;
  if (n === 2) return `M${points[0].x},${points[0].y}L${points[1].x},${points[1].y}`;
  const dx: number[] = [], m: number[] = [];
  for (let i = 0; i < n - 1; i++) {
    dx.push(points[i + 1].x - points[i].x);
    m.push(dx[i] === 0 ? 0 : (points[i + 1].y - points[i].y) / dx[i]);
  }
  const t: number[] = [m[0]];
  for (let i = 1; i < n - 1; i++) {
    if (m[i - 1] * m[i] <= 0) t.push(0);
    else {
      const w1 = 2 * dx[i] + dx[i - 1], w2 = dx[i] + 2 * dx[i - 1];
      t.push((w1 + w2) / (w1 / m[i - 1] + w2 / m[i]));
    }
  }
  t.push(m[n - 2]);
  let d = `M${points[0].x},${points[0].y}`;
  for (let i = 0; i < n - 1; i++) {
    const h = dx[i] / 3;
    d += `C${points[i].x + h},${points[i].y + t[i] * h} ${points[i + 1].x - h},${points[i + 1].y - t[i + 1] * h} ${points[i + 1].x},${points[i + 1].y}`;
  }
  return d;
}

/** About `count` round tick values from 0 to at least `max`. */
export function niceTicks(max: number, count = 4): number[] {
  if (max <= 0) return [0];
  const raw = max / count;
  const mag = 10 ** Math.floor(Math.log10(raw));
  const step = [1, 2, 2.5, 5, 10].map((s) => s * mag).find((s) => s >= raw) ?? 10 * mag;
  const out: number[] = [];
  for (let v = 0; v <= max + step * 0.001; v += step) out.push(v);
  if (out[out.length - 1] < max) out.push(out[out.length - 1] + step);
  return out;
}

/** Local midnights strictly after `from` and before `to`. */
export function dayStarts(from: Date, to: Date): Date[] {
  const out: Date[] = [];
  const t = new Date(from.getFullYear(), from.getMonth(), from.getDate() + 1);
  while (t < to) {
    out.push(new Date(t));
    t.setDate(t.getDate() + 1);
  }
  return out;
}

/** Whole hours strictly after `from` and before `to`. */
export function hourStarts(from: Date, to: Date): Date[] {
  const out: Date[] = [];
  const t = new Date(from);
  t.setMinutes(0, 0, 0);
  t.setHours(t.getHours() + 1);
  while (t < to) {
    out.push(new Date(t));
    t.setHours(t.getHours() + 1);
  }
  return out;
}

/** A column from `y` (top) down to the baseline, its top corners rounded by up to `r` and its
 *  baseline end square. */
export function columnPath(x: number, y: number, w: number, h: number, r = 4): string {
  if (w <= 0 || h <= 0) return "";
  const k = Math.min(r, w / 2, h);
  const b = y + h;
  return `M${x},${b}V${y + k}Q${x},${y} ${x + k},${y}H${x + w - k}Q${x + w},${y} ${x + w},${y + k}V${b}Z`;
}
