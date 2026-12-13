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

// selection after deleting cut i of n: the next cut slides into i, or the one before when i was the last
export const selAfterRemove = (i: number, n: number) => Math.max(0, Math.min(i, n - 2));

// grid drag: the card nearest the pointer and whether the drop goes after it (pointer on its right half)
export function dropAt(rects: { left: number; top: number; width: number; height: number }[], x: number, y: number): [number, boolean] {
  let best = 0, d = Infinity;
  rects.forEach((r, i) => { const e = (x - r.left - r.width / 2) ** 2 + (y - r.top - r.height / 2) ** 2; if (e < d) { d = e; best = i; } });
  return [best, !!rects.length && x >= rects[best].left + rects[best].width / 2];
}

// move item `from` into gap `slot` (0..n, the gap before item `slot`); returns the new list and where the item landed
export function reorder<T>(list: T[], from: number, slot: number): [T[], number] {
  const to = slot > from ? slot - 1 : slot;
  const n = list.filter((_, i) => i !== from);
  n.splice(to, 0, list[from]);
  return [n, to];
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
export type UploadStep = [sent: number, size: number, n: number, of: number];
export function uploadStatus([sent, size, n, of]: UploadStep, elapsed: number): { label: string; frac: number; mb: string; left: number | null } {
  const frac = size ? sent / size : 0, MB = 1024 * 1024;
  return {
    label: `${of > 1 ? `영상 ${n}/${of} · ` : ''}유튜브 올리는 중 ${Math.floor(frac * 100)}%`,
    frac,
    mb: size ? `${Math.round(sent / MB)}/${Math.round(size / MB)}MB` : '',
    left: sent > 0 && elapsed >= 1 ? (elapsed * (size - sent)) / sent : null,
  };
}
