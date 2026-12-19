import type { Cut } from './main';

export const styles = ['감성', '하이라이트', '기록형'] as const;
type Style = typeof styles[number];

export function variant(cuts: Cut[], style: Style) {
  const list = cuts.map((c) => {
    if (c.kind === 'photo') return { ...c, start: 0, end: style === '감성' ? 2.4 : style === '기록형' ? 1.8 : 1 };
    const candidates = c.analysis?.candidates ?? [];
    if (!candidates.length) return c;
    const scores = candidates.map((k, i) => {
      const preference = 0.25 / (1 + i);
      return preference + (style === '감성' ? (k.aesthetic ?? 0) - k.motion - (k.shake ?? 0)
        : style === '하이라이트' ? k.motion + k.audio + k.score
        : (c.speech ?? []).filter(g => g.start < k.end && g.end > k.start).length);
    });
    const k = candidates[scores.indexOf(Math.max(...scores))];
    const len = style === '감성' ? 3.5 : style === '기록형' ? 5 : 2;
    const start = Math.max(0, Math.min(c.duration - len, (k.start + k.end - len) / 2));
    return { ...c, start, end: Math.min(c.duration, start + len), caption: undefined, reason: undefined };
  });
  return style === '기록형' ? list.sort((a,b) => a.taken_at.localeCompare(b.taken_at)) : list;
}

export type Signal = Pick<Cut, 'path' | 'taken_at' | 'start' | 'end'> & { liked: boolean };

// Carry only the final manual trim or deletion per cut through undo snapshots.
export function changes(previous: Record<string, Signal>, before: Cut[], after: Cut[]) {
  const signals = { ...previous };
  const byId = new Map(after.map(c => [c.id, c]));
  for (const old of before) {
    if (!old.analysis || old.kind !== 'video') continue;
    const next = byId.get(old.id);
    if (next && next.start === old.start && next.end === old.end) continue;
    const { path, taken_at, start, end } = next ?? old;
    signals[old.id] = { path, taken_at, start, end, liked: !!next };
  }
  return signals;
}
