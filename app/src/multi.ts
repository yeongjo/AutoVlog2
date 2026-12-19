// Multi-select on the cut list: which cuts are picked, and the edits that apply to all of them.
// Plain functions so `npm test` can check them. An edit that changes nothing returns the same array (no undo step).
import { MIN_CUT } from './preview.ts';

type Piece = { id: string; kind: string; start: number; end: number; duration: number };

// Ctrl adds or removes one, Shift takes the range from the anchor, both together add the range; a plain click clears
export function pick(ids: string[], picked: string[], anchor: string, i: number, ctrl: boolean, shift: boolean): string[] {
  if (shift) {
    const a = ids.indexOf(anchor), from = a < 0 ? i : a;
    const range = ids.slice(Math.min(from, i), Math.max(from, i) + 1);
    return ctrl ? [...new Set([...picked, ...range])] : range;
  }
  if (!ctrl) return [];
  return picked.includes(ids[i]) ? picked.filter((x) => x !== ids[i]) : [...picked, ids[i]];
}

// the picked cuts, in their order, gathered into gap `slot` (0..n, the gap before item `slot`)
export function gather<T extends { id: string }>(list: T[], ids: string[], slot: number): T[] {
  const on = new Set(ids), rest = (l: T[]) => l.filter((c) => !on.has(c.id));
  const next = [...rest(list.slice(0, slot)), ...list.filter((c) => on.has(c.id)), ...rest(list.slice(slot))];
  return next.every((c, i) => c === list[i]) ? list : next;
}

// each picked cut one place forward (-1) or back (1); cuts already against the end stay
export function step<T extends { id: string }>(list: T[], ids: string[], d: -1 | 1): T[] {
  const on = new Set(ids), next = [...list];
  let moved = false;
  for (let k = 0; k < next.length; k++) {
    const i = d < 0 ? k : next.length - 1 - k, j = i + d;
    if (!on.has(next[i].id) || !next[j] || on.has(next[j].id)) continue;
    [next[i], next[j]] = [next[j], next[i]];
    moved = true;
  }
  return moved ? next : list;
}

// new length for each picked cut, kept to what it can be: never under MIN_CUT, a video never past its source's end
export function resize<T extends Piece>(list: T[], ids: string[], want: (len: number) => number): T[] {
  const on = new Set(ids);
  let changed = false;
  const next = list.map((c) => {
    if (!on.has(c.id)) return c;
    const len = c.end - c.start, max = c.kind === 'video' ? c.duration - c.start : Infinity;
    const to = Math.min(max, Math.max(MIN_CUT, want(len)));
    if (!Number.isFinite(to) || Math.abs(to - len) < 1e-6) return c;
    changed = true;
    return { ...c, end: c.start + to };
  });
  return changed ? next : list;
}
