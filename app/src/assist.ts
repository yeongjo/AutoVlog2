// Pinned cuts, partial re-edits, the source pool, versions and the check before a render.
// Plain functions (no React, no Tauri import) so `npm test` can check them.
import type { Analysis, Cut, Seg } from './main';
import type { Signal } from './choices';
import type { invoke } from '@tauri-apps/api/core';
import { PHOTO_SECS, VIDEO_SECS } from './batch.ts';

const len = (c: Cut) => c.end - c.start;

// ---- pinned cuts ----
// The same moment: the same photo, or a span sharing at least half of the shorter one.
const same = (a: Cut, b: Cut) => a.path === b.path && (a.kind === 'photo' || Math.min(a.end, b.end) - Math.max(a.start, b.start) >= 0.5 * Math.min(len(a), len(b)));

// An automatic plan with `before`'s pinned cuts put back exactly as they were, in their own order. Each goes where the plan
// had that cut (same id, else the same moment), or, when the plan left it out, as far along as it was; the plan's copies go.
export function keepPinned(before: Cut[], plan: Cut[]): Cut[] {
  const pins = before.filter((c) => c.pinned);
  const twin = (p: Cut) => { const i = plan.findIndex((c) => c.id === p.id); return i >= 0 ? i : plan.findIndex((c) => same(p, c)); };
  const hits = pins.map(twin);
  const ids = new Set(plan.map((c) => c.id));
  const gone = new Set(plan.filter((c) => pins.some((p) => (ids.has(p.id) ? p.id === c.id : same(p, c)))));
  const out: Cut[] = plan.filter((c) => !gone.has(c)).map((c) => (c.pinned ? { ...c, pinned: undefined } : c));
  const free = out.length;
  let at = 0;
  pins.forEach((p, k) => {
    const want = hits[k] >= 0 ? plan.slice(0, hits[k]).filter((c) => !gone.has(c)).length : Math.round((before.indexOf(p) / before.length) * free);
    at = Math.max(at, want);
    out.splice(at + k, 0, p);
  });
  return out;
}

// ---- re-editing a range ----
// Cut numbers (0-based, any order) -> [first, last] when they are one unbroken run of the timeline, else null.
export function run(indexes: number[], count: number): [number, number] | null {
  const s = [...new Set(indexes)].sort((a, b) => a - b), a = s[0], b = s[s.length - 1];
  return s.length && a >= 0 && b < count && b - a === s.length - 1 ? [a, b] : null;
}

// `cuts` with the run `part` (found by id) replaced by `plan`; every other cut is the same object as before, and the
// part's pinned cuts stay. null when that run is no longer there (the owner edited it meanwhile).
export function replaceRun(cuts: Cut[], part: Cut[], plan: Cut[]): Cut[] | null {
  const at = cuts.findIndex((c) => c.id === part[0]?.id);
  if (at < 0 || part.some((c, i) => cuts[at + i]?.id !== c.id)) return null;
  return [...cuts.slice(0, at), ...keepPinned(cuts.slice(at, at + part.length), plan), ...cuts.slice(at + part.length)];
}

// Taste signals that survive an automatic change: those of cuts it left alone, and, when only a range changed, earlier deletions.
export function carry(signals: Record<string, Signal>, before: Cut[], next: Cut[], partial: boolean) {
  const kept = new Set(next), was = new Map(before.map((c) => [c.id, c]));
  return Object.fromEntries(Object.entries(signals).filter(([id]) => (was.has(id) ? kept.has(was.get(id)!) : partial)));
}

// ---- sources not on the timeline ----
// `pool` (the session's `excluded`) plus one cut per source it does not know yet; an analyzed copy replaces a bare one.
export function archive(pool: Cut[], add: Cut[]): Cut[] {
  const by = new Map(pool.map((c) => [c.path, c]));
  let changed = false;
  for (const c of add) {
    const old = by.get(c.path);
    if (old && (old.analysis || !c.analysis)) continue;
    by.set(c.path, { ...c, excluded: old?.excluded ?? c.excluded, pinned: undefined, caption: undefined, reason: undefined });
    changed = true;
  }
  return changed ? [...by.values()] : pool;
}
export const unused = (pool: Cut[], cuts: Cut[]) => {
  const on = new Set(cuts.map((c) => c.path));
  return pool.filter((c) => !on.has(c.path)).sort((a, b) => a.taken_at.localeCompare(b.taken_at));
};

// `cuts` with new sources put in by capture time, each before the first cut taken later; the cuts keep their own order.
export function insertByTime(cuts: Cut[], fresh: Cut[]): Cut[] {
  const out = [...cuts];
  for (const c of [...fresh].sort((a, b) => a.taken_at.localeCompare(b.taken_at))) {
    const i = out.findIndex((x) => x.taken_at > c.taken_at);
    out.splice(i < 0 ? out.length : i, 0, c);
  }
  return out;
}

// A source ready for the timeline: a video without analysis gets it here, on its best span kept off mid-sentence (as in load()).
export async function ready(c: Cut, call: typeof invoke): Promise<Cut> {
  if (c.kind === 'photo') return c.end > c.start ? c : { ...c, start: 0, end: PHOTO_SECS };
  if (c.analysis) return c;
  const analysis = await call<Analysis>('analyze', { path: c.path, duration: c.duration, takenAt: c.taken_at });
  const speech = await call<Seg[]>('transcribe', { path: c.path, proxy: analysis.proxy }).catch(() => [] as Seg[]);
  const onsets = await call<number[]>('clip_onsets', { path: c.path, proxy: analysis.proxy }).catch(() => [] as number[]);
  const best = analysis.candidates[0];
  const [start, end] = best && !(c.end > c.start) ? await call<[number, number]>('protect', { start: best.start, end: best.end, segs: speech, duration: c.duration }) : [c.start, c.end > c.start ? c.end : Math.min(VIDEO_SECS, c.duration)];
  return { ...c, analysis, speech, onsets, start, end };
}

// ---- versions ----
export type Version = { folder: string; at: number; kind: string; cuts: Cut[] };
// a version keeps only what the owner can change; the analysis is put back from the sources known now
export const slim = (cuts: Cut[]) => cuts.map(({ analysis: _a, speech: _s, onsets: _o, ...c }) => c as Cut);
export function hydrate(cuts: Cut[], known: Cut[]): Cut[] {
  const by = new Map(archive([], known).map((c) => [c.path, c]));
  return cuts.map((c) => { const k = by.get(c.path); return k?.analysis ? { ...c, analysis: k.analysis, speech: k.speech, onsets: k.onsets } : c; });
}

// ---- check before a render ----
export type Problem = { kind: 'missing' | 'silent' | 'subtitle'; id?: string; text: string };
// How much burned-in text fits the 16:9 frame, in widths of one Hangul letter, for render.rs's subtitle style (FontSize 14
// of 288, Malgun Gothic), measured on rendered 4K frames: 46 letters a line, 20 lines. Hangul breaks anywhere, other words
// only at spaces, so a long one (a link) runs off the sides and too many lines off the top. Re-measure if the style changes.
const LINE = 46, LINES = 20;
const wide = (ch: string) => ch.charCodeAt(0) > 0x2e7f;
export function overflows(text: string): boolean {
  let lines = 0;
  for (const row of text.split('\n')) {
    let w = 0;
    lines++;
    for (const bit of row.match(/\s+|[\u2e80-\uffff]|[^\s\u2e80-\uffff]+/g) ?? []) {
      const n = wide(bit) ? 1 : bit.length * 0.52;
      if (n > LINE && bit.trim()) return true;
      if (w + n > LINE && bit.trim()) { lines++; w = n; } else w += n;
    }
  }
  return lines > LINES;
}

// a line may lose this much at a cut's edge before it counts as broken off (recognition times are this loose)
const EDGE = 0.2;
export function subtitleProblems(cuts: Cut[]): Problem[] {
  return cuts.flatMap((c, i): Problem[] => {
    if (c.kind !== 'video' || c.caption === '') return [];
    const lines = (c.speech ?? []).filter((g) => g.text.trim() && g.end > c.start && g.start < c.end);
    const out: Problem[] = [];
    if ((c.caption != null ? [c.caption] : lines.map((g) => g.text)).some(overflows)) out.push({ kind: 'subtitle', id: c.id, text: '자막이 화면 밖으로 나감' });
    // a corrected caption is whole by itself; a raw line also goes on when the neighbouring cut is the same footage
    if (c.caption != null) return out;
    const p = cuts[i - 1], n = cuts[i + 1];
    const from = p?.path === c.path && Math.abs(p.end - c.start) < 0.05, to = n?.path === c.path && Math.abs(n.start - c.end) < 0.05;
    const head = !from && lines.some((g) => g.start < c.start - EDGE && g.end > c.start + EDGE), tail = !to && lines.some((g) => g.end > c.end + EDGE && g.start < c.end - EDGE);
    if (head || tail) out.push({ kind: 'subtitle', id: c.id, text: `자막이 ${head && tail ? '앞뒤' : head ? '앞' : '뒤'}에서 끊김` });
    return out;
  });
}

const file = (p: string) => p.split(/[\\/]/).pop();
export const lost = (cuts: Cut[], bgm: string, gone: Set<string>): Problem[] =>
  [...(gone.has(bgm) ? [{ kind: 'missing' as const, text: `${file(bgm)} 없음` }] : []),
    ...cuts.filter((c) => gone.has(c.path)).map((c) => ({ kind: 'missing' as const, id: c.id, text: `${file(c.path)} 없음` }))];
export async function missing(cuts: Cut[], bgm: string, call: typeof invoke): Promise<Problem[]> {
  const gone = await call<string[]>('missing_files', { paths: [...new Set([...cuts.map((c) => c.path), ...(bgm ? [bgm] : [])])] });
  return lost(cuts, bgm, new Set(gone));
}

// Everything worth a look before rendering. Music covers silence, and photos are silent by design, so only video cuts
// without BGM are listened to. A failed sound check is not a reason to hold the render back.
export async function inspect(cuts: Cut[], bgm: string, subs: boolean, call: typeof invoke): Promise<Problem[]> {
  const gone = await missing(cuts, bgm, call);
  const heard = bgm ? [] : cuts.filter((c) => c.kind === 'video' && !gone.some((g) => g.id === c.id));
  const quiet = heard.length ? await call<number[]>('silences', { spans: heard.map((c) => ({ path: c.analysis?.proxy ?? c.path, start: c.start, end: c.end })) }).catch(() => [] as number[]) : [];
  return [...gone, ...heard.flatMap((c, i) => (quiet[i] > 0 ? [{ kind: 'silent' as const, id: c.id, text: `무음 ${quiet[i].toFixed(1)}초` }] : [])), ...(subs ? subtitleProblems(cuts) : [])];
}
