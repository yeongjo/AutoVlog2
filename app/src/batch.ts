import type { Clip, Media, Analysis, Seg, Cut, Report } from './main';
import type { invoke } from '@tauri-apps/api/core';

export const PHOTO_SECS = 1.3;
export const VIDEO_SECS = 2.5;
export const shakeOf = (c: { kind: string; start: number; end: number; analysis?: Analysis }) => {
  const b = c.analysis?.shake?.slice(Math.floor(c.start), Math.ceil(c.end)) ?? [];
  return c.kind === 'video' && b.length ? b.reduce((x, y) => x + y, 0) / b.length : 0;
};
// Reads one video of a folder being opened. `put` gets each finding as a change to a cut list, for every list that holds the video
// (timeline, pool, undo steps); `done` with the last one. A span the user chose stays, one still as the program put it moves on:
// from the video's first seconds to the best candidate, then off mid-sentence.
type Span = [number, number];
const learn = (path: string, found: Partial<Cut>, from: (c: Cut) => Span | undefined, to?: Span) => (list: Cut[]) => !list.some((c) => c.path === path) ? list : list.map((c) => {
  if (c.path !== path) return c;
  const was = from(c);
  return { ...c, ...found, ...(to && was && !c.pinned && c.start === was[0] && c.end === was[1] ? { start: to[0], end: to[1] } : {}) };
});
export async function readVideo(v: Cut, call: typeof invoke, put: (change: (list: Cut[]) => Cut[], done: boolean) => void) {
  const { path, duration } = v;
  const analysis = await call<Analysis>('analyze', { path, duration, takenAt: v.taken_at });
  const top = analysis.candidates[0], best: Span | undefined = top && [top.start, top.end];
  // a cut analyzed before (the reading was stopped between the two steps) has its span already
  put(learn(path, { analysis }, (c) => c.analysis ? undefined : [0, Math.min(VIDEO_SECS, duration)], best), false);
  // no SenseVoice -> no speech info, cut stays
  const speech = await call<Seg[]>('transcribe', { path, proxy: analysis.proxy }).catch(() => [] as Seg[]);
  const whole = best && await call<Span>('protect', { start: best[0], end: best[1], segs: speech, duration });
  const onsets = await call<number[]>('clip_onsets', { path, proxy: analysis.proxy }).catch(() => [] as number[]);
  put(learn(path, { analysis, speech, onsets }, () => best, whole), true);
}
// `next` was made from an older list (a drag begun before its video was read): what `now` knows about the videos is put back
export const refill = (next: Cut[], now: Cut[]): Cut[] => {
  const out = next.map((c) => {
    const k = c.kind === 'video' && !c.onsets && now.find((x) => x.path === c.path && x.onsets);
    return k ? { ...c, analysis: k.analysis, speech: k.speech, onsets: k.onsets } : c;
  });
  return out.some((c, i) => c !== next[i]) ? out : next;
};
// distinct sources of the timeline, in the shape the exchange format wants; a video's reference is its proxy (the backend makes a scene sheet)
export const sources = (list: Cut[]) => {
  const seen = new Map<string, Cut>();
  list.forEach((c) => { if (!seen.has(c.path)) seen.set(c.path, c); });
  return [...seen.values()].map((c) => ({ path: c.path, kind: c.kind, taken_at: c.taken_at, duration: c.kind === 'video' ? c.duration : 0, reference: c.kind === 'photo' ? c.path : c.analysis?.proxy ?? null, speech: c.speech ?? [], candidates: c.analysis?.candidates ?? [] }));
};
export const timelineOf = (list: Cut[]) => list.map((c) => ({ sourceId: c.path, start: c.start, dur: c.end - c.start, subtitle: null }));
// each clip becomes its own cut; the same source may appear several times
export const fromClips = (clips: Clip[], list: Cut[]): Cut[] => {
  const byPath = new Map(list.map((c) => [c.path, c]));
  return clips.map((k) => ({ ...byPath.get(k.sourceId)!, id: crypto.randomUUID(), pinned: undefined, start: k.start, end: k.start + k.dur, caption: k.subtitle ?? undefined, reason: k.reason ?? undefined }));
};
export const renderCuts = (cuts: Cut[], subs: boolean, stab: boolean) => cuts.map((c) => ({ kind: c.kind, path: c.path, start: c.start, dur: c.end - c.start, stabilize: stab, shake: shakeOf(c), gyro: !!c.analysis?.gyro, talk: (c.speech ?? []).filter((g) => g.end > c.start && g.start < c.end).map((g): [number, number] => [Math.max(g.start, c.start) - c.start, Math.min(g.end, c.end) - c.start]), caption: subs && c.caption != null ? c.caption : null, subs: subs ? (c.speech ?? []).filter((g) => g.end > c.start && g.start < c.end).map((g) => ({ ...g, start: Math.max(g.start, c.start) - c.start, end: Math.min(g.end, c.end) - c.start })) : [] }));

type Edit = { todo?: string[]; excluded?: Cut[]; folder: string; cuts: Cut[]; bgm?: string; bgmStart?: number; bgmEnd?: number | null; subs?: boolean; stab?: boolean };
export type Job = { folder: string; stage: '대기' | '확인' | '분석' | 'AI 편집' | '4K 렌더' | '완료' | '실패' | '취소'; detail?: string; out?: string };
export function enqueue(jobs: Job[], paths: string[]): Job[] {
  const key = (p: string) => p.trim().replaceAll('\\', '/').replace(/\/+$/, '').toLowerCase();
  const seen = new Set(jobs.map(j => key(j.folder)));
  const next = [...jobs];
  for (const folder of paths) {
    if (seen.has(key(folder))) continue;
    seen.add(key(folder));
    next.push({ folder, stage: '대기' });
  }
  return next;
}

// Keep the editor's state and autosave completely separate from queued projects.
export async function runBatch(jobs: Job[], engine: string, signal: AbortSignal, call: typeof invoke, publish: (jobs: Job[]) => void) {
  const rows = [...jobs];
  for (const [i, job] of rows.entries()) {
    if (job.stage !== '대기') continue;
    const { folder } = job;
    function update(stage: Job['stage'], detail?: string, out?: string) {
      rows[i] = { folder, stage, detail, out };
      publish([...rows]);
    }
    try {
      signal.throwIfAborted();
      update('확인');
      const raw = await call<string | null>('batch_session', { folder });
      signal.throwIfAborted();
      let edit: Edit;
      if (raw) {
        const saved: Edit = edit = JSON.parse(raw);
        // saved while its folder was still being read: the videos left are read first
        for (const path of saved.todo ?? []) {
          const v = saved.cuts.find((c) => c.path === path);
          if (!v) continue;
          update('분석', '저장된 편집');
          await readVideo(v, call, (change) => { saved.cuts = change(saved.cuts); });
          signal.throwIfAborted();
        }
      }
      else {
        update('분석');
        const all = await call<Media[]>('scan', { folder, includeExcluded: true });
        const excluded = all.filter(m => m.excluded).map(m => ({ ...m, start: 0, end: PHOTO_SECS }));
        const media = all.filter(m => !m.excluded);
        if (!media.length) throw Error('사진이나 영상이 없습니다');
        let cuts: Cut[] = [];
        for (const m of media) {
          signal.throwIfAborted();
          update('분석', (cuts.length + 1) + '/' + media.length);
          if (m.kind === 'photo') {
            cuts.push({ ...m, start: 0, end: PHOTO_SECS });
            continue;
          }
          const analysis = await call<Analysis>('analyze', { path: m.path, duration: m.duration, takenAt: m.taken_at });
          signal.throwIfAborted();
          const speech = await call<Seg[]>('transcribe', { path: m.path, proxy: analysis.proxy }).catch(() => []);
          signal.throwIfAborted();
          const best = analysis.candidates[0];
          const [start, end] = best ? await call<[number, number]>('protect', { start: best.start, end: best.end, segs: speech, duration: m.duration }) : [0, Math.min(VIDEO_SECS, m.duration)];
          cuts.push({ ...m, analysis, speech, start, end });
        }
        signal.throwIfAborted();
        if (engine) {
          update('AI 편집');
          const timeline = timelineOf(cuts);
          const brief = { request: '', target: timeline.reduce((sum, c) => sum + c.dur, 0) };
          cuts = fromClips(await call<Clip[]>('ai_edit', { engine, model: '', sources: sources(cuts), timeline, brief }), cuts);
        }
        signal.throwIfAborted();
        edit = { folder, cuts, excluded };
        await call('batch_session', { folder, json: JSON.stringify(edit) });
      }
      signal.throwIfAborted();
      update('4K 렌더', raw ? '저장된 편집' : undefined);
      const { cuts, bgm, bgmStart, bgmEnd, subs = true, stab = false } = edit;
      const report = await call<Report>('render', { folder, batch: true, bgm, bgmStart, bgmEnd, cuts: renderCuts(cuts, subs, stab) });
      if (!report.decode_ok) throw Error(report.decode_error || '영상 확인 실패');
      update('완료', undefined, report.out);
    } catch (e) {
      if (signal.aborted) update('취소');
      else update('실패', String(e));
    }
  }
}
