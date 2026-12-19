// Timeline math for the whole-video preview (and the BGM window). Plain functions so `npm test` can check them.
// The preview uses the raw cut lengths; the render rounds each cut to 1/30 s, so the two can drift by a few frames.

type Span = { start: number; end: number };
type Talk = Span & { text: string };

// music time at the video's first frame; an end pin wraps round the looping song (same as mix::Pin::start)
export const musicStart = (start: number, end: number | null, dur: number, len: number) => end == null || !len ? start : (((end - dur) % len) + len) % len;

// timeline start of each cut, plus the total at the end
export const starts = (durs: number[]) => durs.reduce((a, d) => (a.push(a[a.length - 1] + d), a), [0]);

// timeline second -> [cut index, seconds into that cut]; past the end stays on the last cut's end
export function locate(durs: number[], t: number): [number, number] {
  let at = 0;
  for (let i = 0; i < durs.length; i++) {
    if (t < at + durs[i] || i === durs.length - 1) return [i, Math.min(Math.max(0, t - at), durs[i])];
    at += durs[i];
  }
  return [0, 0];
}

// music time heard at timeline second t (the song loops)
export const musicAt = (t: number, start: number, len: number) => (len ? (start + t) % len : start + t);

// spoken spans of every cut on the timeline (render::talk + the per-cut offsets of render.rs)
export function talkSpans(cuts: (Span & { speech?: Talk[] })[]): [number, number][] {
  let at = 0;
  return cuts.flatMap((c) => {
    const o = at - c.start;
    at += c.end - c.start;
    return (c.speech ?? []).filter((g) => g.end > c.start && g.start < c.end).map((g): [number, number] => [Math.max(g.start, c.start) + o, Math.min(g.end, c.end) + o]);
  });
}

// BGM volume at t like mix::gain_expr (0.5, −75% under speech with 0.25 s ramps) and its 1.5 s fade-out
export function bgmGain(spans: [number, number][], t: number, total: number) {
  const duck = Math.min(1, spans.reduce((s, [a, b]) => s + Math.min(Math.max(Math.min((t - (a - 0.25)) / 0.25, (b + 0.25 - t) / 0.25), 0), 1), 0));
  return 0.5 * (1 - 0.75 * duck) * Math.min(Math.max((total - t) / 1.5, 0), 1);
}

// the subtitle shown at `off` seconds into a cut: the corrected caption wins ('' = none), else the raw line under it
export const subtitleAt = (c: Span & { caption?: string; speech?: Talk[] }, off: number) =>
  c.caption != null ? c.caption : c.speech?.find((g) => g.start <= c.start + off && c.start + off < g.end)?.text ?? '';

// grid drag: the card nearest the pointer and whether the drop goes after it (pointer on its right half)
export function dropAt(rects: { left: number; top: number; width: number; height: number }[], x: number, y: number): [number, boolean] {
  let best = 0, d = Infinity;
  rects.forEach((r, i) => { const e = (x - r.left - r.width / 2) ** 2 + (y - r.top - r.height / 2) ** 2; if (e < d) { d = e; best = i; } });
  return [best, !!rects.length && x >= rects[best].left + rects[best].width / 2];
}

// render-progress (render.rs) -> the line under the render: what it is doing, how far (0..1), seconds left or null.
// Left = time per cut so far × cuts to go, plus a guessed 10% of the cut time for join/mix/check.
// ponytail: the tail is a guess (the check decodes the whole file); measure it if the estimate feels off.
export type RenderStep = [stage: 'cut' | 'join' | 'mix' | 'check', done: number, total: number];
export function renderStatus([stage, done, total]: RenderStep, elapsed: number): { label: string; frac: number; left: number | null } {
  if (stage === 'cut') {
    const per = done ? elapsed / done : 0;
    return { label: `컷 ${Math.min(done + 1, total)}/${total} 만드는 중`, frac: (0.9 * done) / total, left: done ? per * (total - done) + 0.1 * per * total : null };
  }
  return { label: { join: '잇는 중', mix: '소리 맞추는 중', check: '검사 중' }[stage], frac: { join: 0.9, mix: 0.93, check: 0.97 }[stage], left: null };
}

// upload-progress (sync.mjs via main.rs) -> the same bar for a YouTube upload: per file, with "영상 2/5" when a day has several.
// `elapsed` counts from this file's first byte; left = elapsed × bytes to go / bytes sent (null until a second and a byte have passed).
export type UploadStep = [sent: number, size: number];
export function uploadStatus([sent, size]: UploadStep, elapsed: number): { label: string; frac: number; mb: string; left: number | null } {
  const frac = size ? sent / size : 0, MB = 1024 * 1024;
  return {
    label: `유튜브 올리는 중 ${Math.floor(frac * 100)}%`,
    frac,
    mb: size ? `${Math.round(sent / MB)}/${Math.round(size / MB)}MB` : '',
    left: sent > 0 && elapsed >= 1 ? (elapsed * (size - sent)) / sent : null,
  };
}

// ---- trimming in the whole preview ----
type Piece = { id?: string; path?: string; kind: string; start: number; end: number; duration: number };
// shortest cut a trim leaves (the editor's handles keep the same gap)
export const MIN_CUT = 0.5;

// Q ('in': the play position becomes the cut's start) / W ('out': it becomes the end), `off` seconds into the cut.
// A photo keeps start 0 and only its length changes. null when the cut would get shorter than MIN_CUT.
export function trimAt(c: Piece, off: number, side: 'in' | 'out'): { start: number; end: number } | null {
  const len = c.end - c.start, keep = side === 'in' ? len - off : off;
  if (keep < MIN_CUT) return null;
  if (c.kind === 'photo') return { start: c.start, end: c.start + keep };
  return side === 'in' ? { start: c.start + off, end: c.end } : { start: c.start, end: c.start + off };
}

// Drag the bar's boundary `b` (0 = the first cut's start, n = the last cut's end, else between cuts b-1 and b) by `d` seconds.
// Between two cuts both move (left end and right start, the total stays); the outer edges trim one cut.
// A video never leaves its source (0..duration), every cut keeps MIN_CUT. Returns the new list and the d actually applied.
export function dragEdge<T extends Piece>(cuts: T[], b: number, d: number): [T[], number] {
  const L = cuts[b - 1], R = cuts[b];
  let lo = -Infinity, hi = Infinity;
  if (L) { lo = Math.max(lo, -(L.end - L.start - MIN_CUT)); if (L.kind === 'video') hi = Math.min(hi, L.duration - L.end); }
  if (R) { hi = Math.min(hi, R.end - R.start - MIN_CUT); if (R.kind === 'video') lo = Math.max(lo, -R.start); }
  d = Math.min(hi, Math.max(lo, d));
  // a photo's start stays 0: its length shrinks from the end instead
  return [cuts.map((c, k) => k === b - 1 ? { ...c, end: c.end + d } : k === b ? (c.kind === 'photo' ? { ...c, end: c.end - d } : { ...c, start: c.start + d }) : c), d];
}

// After an edit, keep the preview on the frame it was showing: the same cut (by id) at the same source second,
// held inside the cut if it was trimmed (its last frame, so the next cut is not shown instead), or at its start if the cut now
// shows another span. A gone cut whose frame another cut of that video still shows (undone split) continues there;
// a deleted one hands over to the start of the next cut left, or of the one before.
export function follow(prev: Piece[], next: Piece[], t: number): number {
  if (!next.length) return 0;
  const at = starts(next.map((c) => c.end - c.start));
  const [k, off] = locate(prev.map((c) => c.end - c.start), t), c = prev[k];
  if (!c) return 0;
  const find = (id?: string) => next.findIndex((x) => x.id === id), s = c.start + off;
  let j = find(c.id);
  if (j < 0 && c.kind === 'video' && c.path) j = next.findIndex((x) => x.path === c.path && x.start <= s && s < x.end);
  if (j < 0) {
    for (const x of [...prev.slice(k + 1), ...prev.slice(0, k).reverse()]) if ((j = find(x.id)) >= 0) return at[j];
    return at[Math.min(k, next.length - 1)];
  }
  const n = next[j], len = n.end - n.start;
  if (n.start >= c.end || n.end <= c.start) return at[j];
  if (s - n.start < len) return at[j] + Math.max(s - n.start, 0);
  return at[j] + (j === next.length - 1 ? len : Math.max(0, len - 1 / 30));
}

// ---- the preview bar as a zoomable editor timeline ----
// CSS background for a cut cell showing its start..end slice of a whole-video strip (thumbnails/waveform):
// the image is stretched to dur/len of the cell and slid left to `start` (background-position % = offset / (cell − image)).
export function artSlice(start: number, end: number, dur: number): { size: string; pos: string } {
  const len = Math.max(end - start, 1e-6);
  return { size: `${(Math.max(dur, len) / len) * 100}%`, pos: dur > len ? `${(start / (dur - len)) * 100}%` : '0%' };
}

// Frame index (of a strip of n frames over dur s) for each tile of a cut cell w px wide starting at `start` s, on a bar
// pps px per second: tiles tw px wide (the frame's own aspect) laid left to right, each showing the frame at its left edge.
export function tiles(start: number, dur: number, n: number, w: number, tw: number, pps: number): number[] {
  const out: number[] = [];
  for (let x = 0; x < w; x += tw) out.push(Math.min(n - 1, Math.max(0, Math.floor(((start + x / pps) / (dur || 1)) * n))));
  return out;
}

// Zoom the bar from z to nz (×view width, clamped 1..max) keeping the point under the pointer still:
// scroll = px scrolled, x = pointer px from the view's left, w = view width. Returns [zoom, scroll].
export function zoomAt(z: number, nz: number, max: number, scroll: number, x: number, w: number): [number, number] {
  nz = Math.min(max, Math.max(1, nz));
  return [nz, Math.min(w * nz - w, Math.max(0, ((scroll + x) * nz) / z - x))];
}

// scroll that keeps the play head (x px into the bar) on screen: unchanged while visible, else the head 20% in
export const keepInView = (x: number, scroll: number, w: number) => (x < scroll || x > scroll + w ? Math.max(0, x - w * 0.2) : scroll);
