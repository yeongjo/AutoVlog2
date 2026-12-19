// Photo culling: what counts, in which order, and what a key does. The screen is CullScreen.tsx, the data cull.rs.
export type Mark = { rating: number; rejected: boolean };
export type Photo = {
  key: string; files: string[]; view: string; thumb: string; taken_at: string;
  auto: number; reasons: string[];
  mark: Mark | null; // a person's stars (here or in RapidRAW); null = the automatic score applies
  group: number; size: number; best: boolean; why: string;
  edited: boolean; exported: boolean;
};
export type Scan = { photos: Photo[]; learned: number; taste: boolean; export: string };
export type Sort = 'score' | 'time';

/** The stars that count: a person's always win, rejected is 0. */
export const stars = (p: Photo) => (p.mark ? (p.mark.rejected ? 0 : p.mark.rating) : p.auto);

/** Indexes of `list` (capture order) in the order to show: by stars (the group's pick first among equals) or by time. */
export function order(list: Photo[], by: Sort): number[] {
  const ix = list.map((_, i) => i);
  if (by === 'time') return ix;
  return ix.sort((a, b) => stars(list[b]) - stars(list[a]) || +list[b].best - +list[a].best || a - b);
}

export type Action = { rate: number } | { reject: true } | { move: number } | { group: number } | { compare: true } | { edit: true };

/** 1–5 stars, 0 clears, X rejects (again = not rejected), arrows move (up/down: to the next similar-photo group), C compares the group, E opens it in RapidRAW. */
export function action(key: string): Action | null {
  if (/^[0-5]$/.test(key)) return { rate: +key };
  const k = key.toLowerCase();
  if (k === 'x') return { reject: true };
  if (k === 'c') return { compare: true };
  if (k === 'e') return { edit: true };
  return ({ ArrowRight: { move: 1 }, ArrowLeft: { move: -1 }, ArrowDown: { group: 1 }, ArrowUp: { group: -1 } } as Record<string, Action>)[key] ?? null;
}

/** The person's mark after a rating key or X. */
export function marked(p: Photo, a: { rate: number } | { reject: true }): Mark | null {
  if ('reject' in a) return p.mark?.rejected ? null : { rating: 0, rejected: true };
  return a.rate ? { rating: a.rate, rejected: false } : null;
}

/** The position in `ord` of the first photo of the next (dir 1) or previous (-1) group. */
export function nextGroup(list: Photo[], ord: number[], at: number, dir: number): number {
  const g = list[ord[at]]?.group;
  let k = at;
  while (k + dir >= 0 && k + dir < ord.length && list[ord[k + dir]].group === g) k += dir;
  k = Math.max(0, Math.min(ord.length - 1, k + dir));
  if (dir < 0) { const h = list[ord[k]].group; while (k > 0 && list[ord[k - 1]].group === h) k--; }
  return k;
}

/** What "RapidRAW로 편집" opens: every 5-star photo, or the one on screen when there is none; a RAW rather than its JPG. */
export function toOpen(list: Photo[], current?: Photo): string[] {
  const five = list.filter((p) => stars(p) === 5);
  const raw = (p: Photo) => p.files.find((f) => /\.(arw|cr2|cr3|nef|raf|rw2|orf|pef|srw|dng|nrw)$/i.test(f)) ?? p.files[0];
  return (five.length ? five : current ? [current] : []).map(raw);
}
