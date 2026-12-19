import { Batch } from './BatchPanel';
import { PHOTO_SECS, VIDEO_SECS, sources, timelineOf, fromClips, shakeOf, renderCuts } from './batch';
import { StrictMode, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import { createRoot } from 'react-dom/client';
import { invoke, convertFileSrc } from '@tauri-apps/api/core';
import { listen } from '@tauri-apps/api/event';
import { getCurrentWebview } from '@tauri-apps/api/webview';
import { open, ask } from '@tauri-apps/plugin-dialog';
import './style.css';
import { musicStart, starts, locate, musicAt, talkSpans, bgmGain, subtitleAt, selAfterRemove, dropAt, reorder, trimAt, dragEdge, follow, artSlice, tiles, zoomAt, keepInView, renderStatus, uploadStatus, type RenderStep, type UploadStep } from './preview';

import { ChoicesPanel } from './ChoicesPanel';
import { changes, styles, variant, type Signal } from './choices';
import { archive, carry, hydrate, inspect, keepPinned, missing, ready, replaceRun, run, slim, unused, type Problem, type Version } from './assist';
import { CheckPanel, ICONS, PinButton, RedoPanel, SaveState, SourceBin, useAutosave, VersionsPanel, type Range } from './AssistPanels';
export type Clip = { sourceId: string; start: number; dur: number; subtitle: string | null; reason?: string | null };
type Cand = { start: number; end: number; score: number; audio: number; motion: number; aesthetic?: number; shake?: number };
export type Media = { excluded?: boolean; id: string; kind: 'photo' | 'video'; path: string; taken_at: string; duration: number };
export type Analysis = { proxy: string; candidates: Cand[]; shake?: number[]; gyro?: boolean };
type Evaluation = { verdict: 'passed' | 'failed' | 'insufficient'; message: string; training_count: number; holdout_count: number; baseline_accuracy: number | null; candidate_accuracy: number | null; baseline_loss: number | null; candidate_loss: number | null };
type Taste = { liked: number; disliked: number; version: number; can_rollback: boolean; evaluation: Evaluation | null };
// One timeline cut: a video span (start..end of the original) or a photo shown for `end - start` seconds.
export type Seg = { start: number; end: number; text: string };
// reason: the subscription AI's one line on why it picked this span
// pinned: automatic edits leave this cut as it is (assist.ts keepPinned)
// caption: the subscription AI's corrected subtitle for the whole cut (wins over the raw speech lines; '' = none)
export type Cut = Media & { start: number; end: number; analysis?: Analysis; speech?: Seg[]; onsets?: number[]; caption?: string; reason?: string; pinned?: boolean };
type Beats = { beats: number[]; downbeats: number[]; bpm: number; regular: boolean; manual: boolean; length: number };
// a folder edited before, as the start screen lists it (session::Project)
type Project = { folder: string; cuts: number; duration: number; modified: number; missing: boolean; thumb: ['photo' | 'video', string, number] | null; rendered: boolean; uploaded: boolean };
// one entry of the render history (renders.rs); `gone` = file deleted, only the YouTube link is left;
// `folder: ''` = an older version's render of no known folder ("이전 렌더")
type Render = { thumb?: string | null; folder: string; file: string; at: number; duration: number; url: string | null; gone: boolean; keep: boolean };
export type Report = { out: string; duration: number; expected: number; decode_ok: boolean; decode_error: string; silences: [number, number][]; unexpected_silences: number; lufs: number; true_peak: number; stabilized: number; gyroflow: number };

// default cut lengths: short cuts keep the vlog moving (speech stretches a video pick to its sentence end)
// hand-shake at or above this gets stabilized (same threshold as the backend's shake::THRESHOLD)
const SHAKY = 0.35;
const LOOP = 'M17 2l4 4-4 4M3 11V9a4 4 0 0 1 4-4h14M7 22l-4-4 4-4M21 13v2a4 4 0 0 1-4 4H3';
const PLAY = 'M7 4l13 8-13 8z';
const PAUSE = 'M8 5v14M16 5v14';
const WAVE = 'M2 12c2-5 4-5 6 0s4 5 6 0 4-5 6 0';
const UP = 'M7 10v12M15 5.9 14 10h5.8a2 2 0 0 1 1.9 2.6l-2.3 8a2 2 0 0 1-1.9 1.4H4a2 2 0 0 1-2-2v-8a2 2 0 0 1 2-2h2.8a2 2 0 0 0 1.8-1.1L12 2a3.1 3.1 0 0 1 3 3.9z';
const DOWN = 'M17 14V2M9 18.1 10 14H4.2a2 2 0 0 1-1.9-2.6l2.3-8A2 2 0 0 1 6.5 2H20a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2h-2.8a2 2 0 0 0-1.8 1.1L12 22a3.1 3.1 0 0 1-3-3.9z';
const LENGTHS: [number, string][] = [[0, '길이 자동'], [30, '30초'], [60, '1분'], [120, '2분'], [180, '3분'], [300, '5분']];
// step ② picks (AI engine, model, target length), kept for the whole app across restarts
const aiPick: { engine?: string; model?: string; length?: number } = (() => { try { return JSON.parse(localStorage.getItem('aiPick') ?? '{}') ?? {}; } catch { return {}; } })();
// most zoom of the preview bar: this many px per second
const PX_PER_SEC = 80;
// the preview bar's frame row height (px) and analysis::THUMBS, the editor track strip's frame count
const FRAME_H = 40, THUMBS = 14;
const mmss = (s: number) => `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, '0')}`;
const PRIVACY: Record<string, string> = { unlisted: '일부공개', private: '비공개', public: '공개' };
const fmt = (s: number) => `${Math.floor(s / 60)}:${(s % 60).toFixed(1).padStart(4, '0')}`;
const clock = (s: number) => `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, '0')}`;
const name = (p: string) => p.split(/[\\/]/).pop();
const FOLDER = 'M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z';
const MORE = 'M12 6h.01M12 12h.01M12 18h.01';
const YT = 'M2 8a3 3 0 0 1 3-3h14a3 3 0 0 1 3 3v8a3 3 0 0 1-3 3H5a3 3 0 0 1-3-3zM10 9l5 3-5 3z';
const UPLOAD = 'M12 15V3m0 0L8 7m4-4 4 4M5 21h14';
const TRASH = 'M3 6h18M8 6V4h8v2M6 6l1 14h10l1-14';
const CARET = 'm6 9 6 6 6-6';
const when = (ms: number) => { const d = new Date(ms); return `${d.getMonth() + 1}/${d.getDate()} ${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`; };

function Icon({ d }: { d: string }) {
  return <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round"><path d={d} /></svg>;
}

// Start screen: open a folder (button or drop) or pick up a folder edited before.
function Home({ projects, hover, error, onOpen, onPick, onBatch, onMenu }: { onBatch: () => void; projects: Project[]; hover: boolean; error: string; onOpen: (folder: string) => void; onPick: () => void; onMenu: (e: React.MouseEvent, p: Project) => void }) {
  return (
    <div className="home">
      <button className={'open' + (hover ? ' hover' : '')} onClick={onPick}><Icon d={FOLDER} />폴더 열기</button>
      <button className="txt link" onClick={onBatch}>여러 폴더 일괄 편집 · 4K 렌더</button>
      {error && <p className="err">{error}</p>}
      {projects.length > 0 && <section><h2>최근 프로젝트</h2><div className="projects">
        {projects.map((p) => (
          <button key={p.folder} className={'project' + (p.missing ? ' gone' : '')} title={p.missing ? `원본 폴더가 없습니다: ${p.folder}` : p.folder}
            onClick={() => onOpen(p.folder)} onContextMenu={(e) => { e.preventDefault(); onMenu(e, p); }}>
            {p.thumb?.[0] === 'photo' ? <img src={convertFileSrc(p.thumb[1])} loading="lazy" alt="" />
              : p.thumb ? <video src={convertFileSrc(p.thumb[1]) + `#t=${p.thumb[2]}`} preload="metadata" muted />
              : <span className="blank" />}
            {(p.rendered || p.uploaded) && <i className="badge" title={p.uploaded ? '유튜브에 올림' : '렌더 있음'}><Icon d={p.uploaded ? YT : PLAY} /></i>}
            <b>{name(p.folder)}</b>
            <span>{p.cuts}컷 · {clock(p.duration)}<em>{when(p.modified)}</em></span>
          </button>
        ))}
      </div></section>}
    </div>
  );
}

// Plays [start,end) of the proxy on loop; the range slider edits it.
function Editor({ cut, onChange, onSplit, onAdd, answer, pending, onAnswer }: { cut: Cut; onChange: (c: Cut) => void; onSplit: (at: number) => void; onAdd: (at: number) => void; answer?: boolean; pending: boolean; onAnswer: (liked: boolean) => void }) {
  const v = useRef<HTMLVideoElement>(null);
  const a = cut.analysis;
  const max = cut.duration;
  // hovering a recommendation previews it without touching the cut; clicking applies it
  const [preview, setPreview] = useState<Cand | null>(null);
  const span = preview ?? cut;
  const aes = a?.candidates.find((c) => Math.abs(c.start - cut.start) < 0.05)?.aesthetic ?? 0;
  useEffect(() => { setPreview(null); }, [cut.id]);
  // free: the whole video plays (clicking the track jumps there); otherwise the cut's span loops
  const [free, setFree] = useState(false);
  const [pos, setPos] = useState(0);
  // thumbnail strip + waveform behind the track (made once per video, cached)
  const [art, setArt] = useState(['', '']);
  useEffect(() => {
    setArt(['', '']);
    if (a) invoke<[string, string]>('strip', { proxy: a.proxy, duration: max }).then(setArt).catch(() => {});
  }, [a?.proxy]);
  useEffect(() => { setFree(false); if (v.current) { v.current.currentTime = span.start; v.current.play().catch(() => {}); } }, [cut.id, span.start, span.end]);
  const seek = (e: React.PointerEvent<HTMLDivElement>) => {
    if (e.target instanceof HTMLInputElement || !v.current) return;
    const r = e.currentTarget.getBoundingClientRect();
    setFree(true);
    v.current.currentTime = Math.max(0, Math.min(1, (e.clientX - r.left) / r.width)) * max;
    v.current.play().catch(() => {});
  };
  if (cut.kind === 'photo') {
    return (
      <div className="editor">
        <img className="stage" src={convertFileSrc(cut.path)} />
        <label className="range"><span>{(cut.end - cut.start).toFixed(1)}초</span>
          <input type="range" min={1} max={6} step={0.5} value={cut.end - cut.start} onChange={(e) => onChange({ ...cut, end: cut.start + +e.target.value })} />
        </label>
      </div>
    );
  }
  // pushing one handle past the other drags the other along, keeping the length
  const len = cut.end - cut.start;
  const setStart = (s: number) => onChange({ ...cut, start: s, end: s > cut.end - 0.5 ? Math.min(s + len, max) : cut.end });
  const setEnd = (e: number) => onChange({ ...cut, end: e, start: e < cut.start + 0.5 ? Math.max(e - len, 0) : cut.start });
  return (
    <div className="editor">
      {a ? <video ref={v} className="stage" src={convertFileSrc(a.proxy)} muted={false} onTimeUpdate={(e) => { const t = e.currentTarget; setPos(t.currentTime); if (!free && (t.currentTime >= span.end || t.currentTime < span.start - 0.5)) t.currentTime = span.start; }} controls />
         : <div className="stage wait">분석 중</div>}
      <div className="track" onPointerDown={seek} title="눌러서 그 위치부터 보기">
        {art[0] && <img className="thumbs" src={convertFileSrc(art[0])} alt="" />}
        {art[1] && <img className="wave" src={convertFileSrc(art[1])} alt="" />}
        {a?.candidates.map((c, i) => <i key={i} className="mark" style={{ left: `${(c.start / max) * 100}%`, width: `${((c.end - c.start) / max) * 100}%`, opacity: 0.25 + 0.5 * c.score }} />)}
        <i className="sel" style={{ left: `${(span.start / max) * 100}%`, width: `${((span.end - span.start) / max) * 100}%` }} />
        {a && <i className="head" style={{ left: `${(pos / max) * 100}%` }} />}
        <input type="range" aria-label="시작" min={0} max={max} step={0.1} value={cut.start} onChange={(e) => setStart(+e.target.value)} />
        <input type="range" aria-label="끝" min={0} max={max} step={0.1} value={cut.end} onChange={(e) => setEnd(+e.target.value)} />
      </div>
      <div className="times"><b>{fmt(cut.start)}</b><span>{(cut.end - cut.start).toFixed(1)}초</span><b>{fmt(cut.end)}</b></div>
      {cut.caption && <p className="caption" title="AI가 고친 자막">{cut.caption}</p>}
      {cut.reason && <p className="reason" title="AI가 이 구간을 고른 이유">{cut.reason}</p>}
      <div className="chips">
        {a?.candidates.map((c, i) => {
          const on = Math.abs(c.start - cut.start) < 0.05 && Math.abs(c.end - cut.end) < 0.05;
          return <button key={i} className={'chip' + (on ? ' on' : '')} onClick={() => onChange({ ...cut, start: c.start, end: c.end })}
            onMouseEnter={() => setPreview(c)} onMouseLeave={() => setPreview(null)} onFocus={() => setPreview(c)} onBlur={() => setPreview(null)}>
            <b>{i + 1}</b><span>{fmt(c.start)}</span><em style={{ width: `${c.score * 100}%` }} />
          </button>;
        })}
      </div>
      <div className="taste">
        <button className={'icon' + (free ? '' : ' on')} title={free ? '이 구간만 반복' : '전체 보기 (막대를 눌러도 됩니다)'} disabled={!a} onClick={() => { if (free) { setFree(false); if (v.current) v.current.currentTime = span.start; } else setFree(true); }}><Icon d={LOOP} /></button>
        <button className="icon" title="재생 위치에서 새 컷" disabled={!a} onClick={() => onAdd(pos)}><Icon d="M12 5v14M5 12h14" /></button>
        <button className="chip" title="재생 위치에서 나누기" disabled={!a} onClick={() => { if (v.current) onSplit(v.current.currentTime); }}>나누기</button>
        <button className={'icon' + (answer === true ? ' on' : '')} title="취향에 맞음" disabled={!a} onClick={() => onAnswer(true)}><Icon d={UP} /></button>
        <button className={'icon' + (answer === false ? ' on' : '')} title="취향에 안 맞음" disabled={!a} onClick={() => onAnswer(false)}><Icon d={DOWN} /></button>
        {pending && <span className="dots" role="status" aria-label="반영 중" title="반영 중"><i /><i /><i /></span>}
        {aes > 0 && <span title="CLIP 미적 점수 (이 구간 가운데 프레임)">미적 {Math.round(aes * 100)}</span>}
        {shakeOf(cut) >= SHAKY && <span className="shaky" title={a?.gyro ? '흔들림 · Gyroflow로 보정' : '흔들림 · vidstab으로 보정'}><Icon d={WAVE} /></span>}
      </div>
    </div>
  );
}

// Every cut in order on one timeline. Video cuts alternate between two <video> slots, so the next one is already
// loaded and parked on its start when the cut changes; photos run on the wall clock with the render's blur + zoom.
// Editing goes on while it plays: Q/W trim the playing cut, the bar's cut boundaries drag, and any edit keeps the frame (follow).
function FullPreview({ cuts, sel, onCut, onEdit, onMenu, subs, bgm, bgmStart, bgmEnd, onClose }: { cuts: Cut[]; sel: number; onCut: (i: number) => void; onEdit: (next: Cut[], key?: string) => void; onMenu: (e: React.MouseEvent, i: number) => void; subs: boolean; bgm: string; bgmStart: number; bgmEnd: number | null; onClose: () => void }) {
  const durs = useMemo(() => cuts.map((c) => c.end - c.start), [cuts]);
  const at = useMemo(() => starts(durs), [durs]);
  const total = at[at.length - 1];
  const talk = useMemo(() => talkSpans(cuts), [cuts]);
  const slotOf = useMemo(() => { let n = 0; return cuts.map((c) => (c.kind === 'video' ? n++ % 2 : -1)); }, [cuts]);
  const slots = [useRef<HTMLVideoElement>(null), useRef<HTMLVideoElement>(null)];
  const audio = useRef<HTMLAudioElement>(null);
  const [len, setLen] = useState(0);
  const ms = musicStart(bgmStart, bgmEnd, total, len);
  const tRef = useRef(at[sel] ?? 0);
  const [, setT] = useState(tRef.current);
  // an edit (here, in the grid, undo) moves the time to where the frame on screen now sits
  const prevCuts = useRef(cuts);
  if (prevCuts.current !== cuts) { tRef.current = follow(prevCuts.current, cuts, tRef.current); prevCuts.current = cuts; }
  const t = tRef.current;
  const [playing, setPlaying] = useState(true);
  const [nonce, setNonce] = useState(0);
  const [i, off] = locate(durs, Math.min(t, total));
  const c = cuts[i];
  // each slot holds the first video cut from here on that belongs to it: the current one and the next one
  const holds = [0, 1].map((s) => cuts.findIndex((_, k) => k >= i && slotOf[k] === s));
  const jump = (to: number) => { tRef.current = Math.max(0, Math.min(to, total)); setT(tRef.current); setNonce((n) => n + 1); };
  useEffect(() => { if (i !== sel) onCut(i); }, [i]);
  useEffect(() => { if (sel !== locate(durs, tRef.current)[0]) jump(at[sel] ?? 0); }, [sel]);
  // park/seek/play the slots and the BGM whenever the cut, play state or position jumps
  useEffect(() => {
    [0, 1].forEach((s) => {
      const el = slots[s].current, k = holds[s];
      if (!el || k < 0 || !cuts[k].analysis) return;
      const want = cuts[k].start + (k === i ? off : 0);
      if (Math.abs(el.currentTime - want) > 0.05) el.currentTime = want;
      if (k === i && playing) el.play().catch(() => {}); else el.pause();
    });
    const a = audio.current;
    if (a && len) {
      const want = musicAt(tRef.current, ms, len);
      if (Math.abs(a.currentTime - want) > 0.1) a.currentTime = want;
      a.volume = bgmGain(talk, tRef.current, total);
      if (playing) a.play().catch(() => {}); else a.pause();
    }
  }, [i, holds[0], holds[1], playing, nonce, len, ms, cuts]);
  // the clock: a playing video cut drives the time (so a stall waits), anything else runs on the wall clock
  useEffect(() => {
    if (!playing) return;
    let last = performance.now(), id = 0;
    const step = (now: number) => {
      const dt = (now - last) / 1000;
      last = now;
      const [k] = locate(durs, tRef.current);
      const c = cuts[k], el = c?.kind === 'video' && c.analysis ? slots[slotOf[k]].current : null;
      let nt = tRef.current;
      if (!el) nt += dt;
      else if (el.ended) nt = at[k + 1];
      else if (!el.paused && !el.seeking && el.readyState >= 2) nt = Math.max(nt, at[k] + el.currentTime - c.start);
      nt = Math.min(nt, at[k + 1]);
      const a = audio.current;
      if (a && len) {
        const want = musicAt(nt, ms, len), d = Math.abs(a.currentTime - want);
        if (d > 0.25 && d < len - 0.25) a.currentTime = want; // drifted (the loop's wrap is not drift)
        a.volume = bgmGain(talk, nt, total);
      }
      tRef.current = nt;
      setT(nt);
      if (nt >= total) setPlaying(false);
      else id = requestAnimationFrame(step);
    };
    id = requestAnimationFrame(step);
    return () => cancelAnimationFrame(id);
  }, [playing, cuts, len, ms]);
  // Q: the play position becomes the cut's start, W: its end (by key position, so a Korean layout works too)
  const live = useRef({ cuts, i, off });
  live.current = { cuts, i, off };
  useEffect(() => {
    const k = (e: KeyboardEvent) => {
      if ((e.code !== 'KeyQ' && e.code !== 'KeyW') || e.ctrlKey || e.metaKey || e.altKey || (e.target as HTMLElement).closest('input, textarea, select')) return;
      const { cuts, i, off } = live.current, span = cuts[i] && trimAt(cuts[i], off, e.code === 'KeyQ' ? 'in' : 'out');
      e.preventDefault();
      if (span) onEdit(cuts.map((c, k) => (k === i ? { ...c, ...span } : c)));
    };
    window.addEventListener('keydown', k);
    return () => window.removeEventListener('keydown', k);
  }, []);
  const scrub = (e: React.PointerEvent<HTMLDivElement>) => {
    const r = e.currentTarget.getBoundingClientRect();
    jump(Math.max(0, Math.min(1, (e.clientX - r.left) / r.width)) * total);
  };
  // the cut boundary within 6 px of the pointer (0..n, see dragEdge), or -1
  const edgeAt = (e: React.PointerEvent<HTMLDivElement>) => {
    const r = e.currentTarget.getBoundingClientRect(), x = e.clientX - r.left;
    let b = -1, best = 6;
    at.forEach((s, k) => { const d = Math.abs((s / (total || 1)) * r.width - x); if (d <= best) { best = d; b = k; } });
    return b;
  };
  // a boundary drag: measured against the bar as it was at the press (one undo step per drag)
  const grab = useRef<{ b: number; x: number; w: number; total: number; base: Cut[]; key: string } | null>(null);
  const [edge, setEdge] = useState(-1);
  const barDown = (e: React.PointerEvent<HTMLDivElement>) => {
    e.currentTarget.setPointerCapture(e.pointerId);
    const b = edgeAt(e);
    if (b < 0) return scrub(e);
    setEdge(b);
    grab.current = { b, x: e.clientX, w: e.currentTarget.getBoundingClientRect().width, total, base: cuts, key: `edge${Date.now()}` };
  };
  const barMove = (e: React.PointerEvent<HTMLDivElement>) => {
    const g = grab.current;
    if (g && e.buttons) { const [n, d] = dragEdge(g.base, g.b, ((e.clientX - g.x) / g.w) * g.total); if (d) onEdit(n, g.key); }
    else if (e.buttons) scrub(e);
    else if (!g) setEdge(edgeAt(e));
  };
  const pct = (x: number) => `${(x / (total || 1)) * 100}%`;
  // zoom: Ctrl+wheel at the pointer or −/+ at the play head; the bar scrolls sideways and follows the head
  const view = useRef<HTMLDivElement>(null);
  const [zoom, setZoom] = useState(1);
  const zoomRef = useRef(1);
  zoomRef.current = zoom;
  const [vw, setVw] = useState(0);
  const pps = (vw * zoom) / (total || 1); // bar px per second
  const scrollTo = useRef<number | null>(null);
  const zoomTo = (nz: number, x?: number) => {
    const el = view.current;
    if (!el) return;
    const w = el.clientWidth, [z, s] = zoomAt(zoomRef.current, nz, Math.max(1, (total * PX_PER_SEC) / w), el.scrollLeft, x ?? Math.min(w, Math.max(0, (tRef.current / (total || 1)) * el.scrollWidth - el.scrollLeft)), w);
    scrollTo.current = s;
    setZoom(z);
  };
  const zoomFn = useRef(zoomTo);
  zoomFn.current = zoomTo;
  useLayoutEffect(() => { if (view.current && scrollTo.current != null) view.current.scrollLeft = scrollTo.current; scrollTo.current = null; }, [zoom]);
  useEffect(() => {
    const el = view.current!;
    const wheel = (e: WheelEvent) => {
      if (e.ctrlKey) { e.preventDefault(); zoomFn.current(zoomRef.current * Math.exp(-e.deltaY / 300), e.clientX - el.getBoundingClientRect().left); }
      else if (zoomRef.current > 1 && Math.abs(e.deltaY) > Math.abs(e.deltaX)) { e.preventDefault(); el.scrollLeft += e.deltaY; }
    };
    el.addEventListener('wheel', wheel, { passive: false });
    const ro = new ResizeObserver(() => setVw(el.clientWidth));
    ro.observe(el);
    return () => { el.removeEventListener('wheel', wheel); ro.disconnect(); };
  }, []);
  // each video cut's cell: frames at their own aspect, left to right from the cut's start (the last one cropped), over its waveform.
  // Frames come from the editor track's 14-frame strip; once zoomed in so far that strip would repeat a frame, a denser one
  // (`frames`, ~2 a second, made once per video and cached) replaces it. One request at a time.
  const [arts, setArts] = useState<Record<string, { img: string; n: number; ar: number; wave: string }>>({});
  const asked = useRef(new Set<string>());
  const chain = useRef(Promise.resolve());
  const load = (cmd: 'strip' | 'frames', p: string, duration: number) => {
    if (asked.current.has(cmd + p)) return;
    asked.current.add(cmd + p);
    chain.current = chain.current.then(async () => {
      const [img, x] = await invoke<[string, string | number]>(cmd, { proxy: p, duration });
      const n = cmd === 'strip' ? THUMBS : (x as number), el = new Image();
      if (img) { el.src = convertFileSrc(img); await el.decode(); }
      setArts((m) => (img ? { ...m, [p]: { img, n, ar: el.naturalWidth / n / el.naturalHeight, wave: cmd === 'strip' ? (x as string) : m[p].wave } } : cmd === 'strip' ? { ...m, [p]: { img, n: 0, ar: 0, wave: x as string } } : m));
    }).catch(() => {});
  };
  useEffect(() => { cuts.forEach((c) => c.analysis && load('strip', c.analysis.proxy, c.duration)); }, [cuts]);
  useEffect(() => {
    cuts.forEach((c) => { const a = c.analysis && arts[c.analysis.proxy]; if (a?.n && (pps * c.duration) / a.n > 1.5 * FRAME_H * a.ar) load('frames', c.analysis!.proxy, c.duration); });
  }, [arts, pps]);
  const cells = useMemo(() => cuts.map((c, k) => {
    const css: React.CSSProperties = { left: pct(at[k]), width: pct(durs[k]) };
    if (c.kind === 'photo') return <i key={c.id} className="cell" style={{ ...css, backgroundImage: `url("${convertFileSrc(c.path)}")`, backgroundSize: `auto ${FRAME_H}px`, backgroundRepeat: 'repeat-x' }} />;
    const a = c.analysis && arts[c.analysis.proxy], tw = FRAME_H * (a?.ar || 16 / 9);
    if (a?.wave) { const { size, pos } = artSlice(c.start, c.end, c.duration); Object.assign(css, { backgroundImage: `url("${convertFileSrc(a.wave)}")`, backgroundSize: `${size} 20px`, backgroundPosition: `${pos} bottom` }); }
    const src = a?.img && `url("${convertFileSrc(a.img)}")`;
    return (
      <i key={c.id} className="cell" style={css}>
        {src && tiles(c.start, c.duration, a.n, durs[k] * pps, tw, pps).map((f, j) => <span key={j} style={{ width: tw, backgroundImage: src, backgroundSize: `${a.n * tw}px ${FRAME_H}px`, backgroundPosition: `${-f * tw}px 0` }} />)}
      </i>
    );
  }), [cuts, arts, at, pps]);
  useEffect(() => {
    const el = view.current;
    if (!el || zoom === 1) return;
    const s = keepInView((t / (total || 1)) * el.scrollWidth, el.scrollLeft, el.clientWidth);
    if (s !== el.scrollLeft) el.scrollLeft = s;
  }, [t]);
  const p = durs[i] ? off / durs[i] : 0;
  const kb = 1 + (0.05 / 3) * (i % 2 === 0 ? p : 1 - p); // render.rs PHOTO_ZOOM: even cuts zoom in, odd out
  const next = cuts[i + 1];
  const sub = subs && c ? subtitleAt(c, off) : '';
  return (
    <div className="editor">
      <div className="stage pv" onContextMenu={(e) => { e.preventDefault(); onMenu(e, i); }}>
        {[0, 1].map((s) => {
          const k = holds[s], a = k >= 0 ? cuts[k].analysis : undefined;
          return <video key={s} ref={slots[s]} src={a ? convertFileSrc(a.proxy) : undefined} preload="auto" className={k === i ? 'on' : ''} />;
        })}
        {c?.kind === 'photo' && <div className="photo" style={{ transform: `scale(${kb})` }}><img className="blur" src={convertFileSrc(c.path)} alt="" /><img src={convertFileSrc(c.path)} alt="" /></div>}
        {c?.kind === 'video' && !c.analysis && <span className="wait">분석 중</span>}
        {next?.kind === 'photo' && <img hidden src={convertFileSrc(next.path)} alt="" />}
        {sub && <p className="pv-sub">{sub}</p>}
      </div>
      {bgm && <audio ref={audio} src={convertFileSrc(bgm)} loop preload="auto" onLoadedMetadata={(e) => setLen(e.currentTarget.duration || 0)} />}
      <div className="pvbar">
        <button className="icon" title={playing ? '일시정지' : '재생'} onClick={() => { if (!playing && t >= total) jump(0); setPlaying(!playing); }}><Icon d={playing ? PAUSE : PLAY} /></button>
        <div className="tlw" ref={view}>
          <div className={'tl' + (edge >= 0 || grab.current ? ' edge' : '')} style={{ width: `${zoom * 100}%` }} onPointerDown={barDown} onPointerMove={barMove} onPointerUp={(e) => { grab.current = null; setEdge(edgeAt(e)); }} onPointerLeave={() => setEdge(-1)}>
            {cells}
            <i className="cur" style={{ left: pct(at[i]), width: pct(durs[i] ?? 0) }} />
            {edge > 0 && edge < at.length - 1 && <i className="tick" style={{ left: pct(at[edge]) }} />}
            <i className="head" style={{ left: pct(t) }} />
          </div>
        </div>
        <span className="zoom">
          <button className="icon" title="축소 (Ctrl+휠)" disabled={zoom <= 1} onClick={() => zoomTo(zoom / 2)}><Icon d="M5 12h14" /></button>
          <button className="icon" title="확대 (Ctrl+휠)" onClick={() => zoomTo(zoom * 2)}><Icon d="M12 5v14M5 12h14" /></button>
        </span>
        <span className="clock">{clock(t)} / {clock(total)}</span>
        <button className="txt" onClick={onClose}>편집</button>
      </div>
    </div>
  );
}

// Pick the music point heard at the video's first frame (시작) or its last (끝: the ending lands on the video's end).
function BgmStartPanel({ music, start, end, total, onApply, onClose }: { music: string; start: number; end: number | null; total: number; onApply: (start: number, end: number | null) => void; onClose: () => void }) {
  const audio = useRef<HTMLAudioElement>(null);
  const [max, setMax] = useState(0);
  const [toEnd, setToEnd] = useState(end != null);
  const [at, setAt] = useState(end ?? start);
  const [ready, setReady] = useState(false);
  const [playing, setPlaying] = useState(false);
  const [error, setError] = useState('');
  function seek(value: number) {
    setAt(value);
    if (audio.current) audio.current.currentTime = value;
  }
  const len = audio.current?.duration || 0;
  const from = musicStart(at, toEnd ? at : null, total, len);
  const to = toEnd ? at : (at + total) % (len || Infinity);
  return (
    <div className="tap bgm-start">
      <div className="row"><b>{name(music)}</b><button className="icon" title="닫기" onClick={onClose}><Icon d="M6 6l12 12M18 6 6 18" /></button></div>
      <audio ref={audio} src={convertFileSrc(music)} preload="metadata"
        onLoadedMetadata={(e) => {
          const limit = Math.max(0, Math.floor(e.currentTarget.duration * 10) / 10);
          if (!Number.isFinite(limit)) return;
          setMax(limit);
          seek(Math.min(end ?? start, limit));
          setReady(true);
        }}
        onTimeUpdate={(e) => { if (toEnd && e.currentTarget.currentTime >= at) e.currentTarget.pause(); }}
        onPlay={() => setPlaying(true)} onPause={() => setPlaying(false)} onEnded={() => setPlaying(false)}
        onError={() => { setReady(false); setError('음악을 미리 들을 수 없습니다'); }} />
      <div className="seg" role="group" aria-label="BGM 기준">
        <button className={toEnd ? '' : 'on'} onClick={() => { setToEnd(false); audio.current?.pause(); }}>시작점</button>
        <button className={toEnd ? 'on' : ''} onClick={() => { setToEnd(true); audio.current?.pause(); }}>끝점</button>
      </div>
      <label>{toEnd ? '끝점' : '시작점'} <output>{fmt(at)}</output>
        <input aria-label={toEnd ? 'BGM 끝점' : 'BGM 시작점'} type="range" min={toEnd ? 0.1 : 0} max={toEnd ? max : Math.max(0, max - 0.1)} step={0.1} value={at} disabled={!ready} onChange={(e) => seek(e.target.valueAsNumber)} />
      </label>
      {ready && total > 0 && <span className="window">{fmt(from)} – {fmt(to)}{to < from ? ' · 반복' : ''}{toEnd ? ' · 영상 끝 맞춤' : ''}</span>}
      <div className="row">
        <button className="txt" disabled={!ready} onClick={() => {
          const a = audio.current!;
          // the end pin is heard as its last 5 s, stopping on the point
          if (playing) a.pause();
          else { a.currentTime = toEnd ? Math.max(0, at - 5) : at; void a.play().catch(() => setError('음악을 재생할 수 없습니다')); }
        }}>{playing ? '일시정지' : '미리 듣기'}</button>
        <button className="go" disabled={!ready} onClick={() => onApply(toEnd ? start : at, toEnd ? at : null)}>{toEnd ? '여기서 끝내기' : '여기부터 시작'}</button>
      </div>
      {error && <span className="err">{error}</span>}
    </div>
  );
}

// Tap along to the music with Space; the taps replace the automatic beats.
function TapPanel({ music, start, onDone, onClose }: { music: string; start: number; onDone: (b: Beats) => void; onClose: () => void }) {
  const audio = useRef<HTMLAudioElement>(null);
  const [taps, setTaps] = useState<number[]>([]);
  const tap = () => { const a = audio.current; if (a && !a.paused) setTaps((t) => [...t, a.currentTime]); };
  useEffect(() => {
    const k = (e: KeyboardEvent) => {
      if (e.code === 'Space') { e.preventDefault(); if (!e.repeat) tap(); }
      else if (e.code === 'Backspace') setTaps((t) => t.slice(0, -1));
    };
    window.addEventListener('keydown', k);
    return () => window.removeEventListener('keydown', k);
  }, []);
  async function apply() {
    const b = await invoke<Beats | null>('taps_to_beats', { taps, musicLen: audio.current?.duration || taps[taps.length - 1] + 30 });
    if (b) onDone(b);
  }
  return (
    <div className="tap">
      <audio ref={audio} src={convertFileSrc(music) + `#t=${start}`} controls autoPlay />
      <button className="pad" onMouseDown={tap}>{taps.length}</button>
      <div className="row">
        <button className="icon" title="마지막 박 지우기 (Backspace)" disabled={!taps.length} onClick={() => setTaps((t) => t.slice(0, -1))}><Icon d="M9 14 4 9l5-5M4 9h10a6 6 0 0 1 0 12h-3" /></button>
        <button className="icon" title="다시 넣기" disabled={!taps.length} onClick={() => { setTaps([]); if (audio.current) audio.current.currentTime = start; }}><Icon d="M21 12a9 9 0 1 1-3-6.7M21 3v6h-6" /></button>
        <button className="go" disabled={taps.length < 4} onClick={apply}>적용</button>
        <button className="icon" title="닫기" onClick={onClose}><Icon d="M6 6l12 12M18 6 6 18" /></button>
      </div>
    </div>
  );
}

// 취향 학습 상태: 응답 수, 모델 버전, 마지막 평가, 승인·복원·초기화
function TastePanel({ t, run, onClose }: { t: Taste; run: (cmd: string) => void; onClose: () => void }) {
  const e = t.evaluation;
  const pct = (x: number | null) => (x == null ? '-' : `${Math.round(x * 100)}%`);
  const loss = (x: number | null) => (x == null ? '-' : x.toFixed(2));
  return (
    <div className="tastepanel">
      <div className="row">
        <span className="count"><Icon d={UP} />{t.liked}</span>
        <span className="count"><Icon d={DOWN} />{t.disliked}</span>
        <b title="적용 중인 모델 버전">{t.version ? `v${t.version}` : '모델 없음'}</b>
        <button className="icon" title="닫기" onClick={onClose}><Icon d="M6 6l12 12M18 6 6 18" /></button>
      </div>
      {e && (
        <div className={'eval ' + e.verdict}>
          {e.verdict !== 'insufficient' && <span>정확도 {pct(e.baseline_accuracy)} → {pct(e.candidate_accuracy)} · 손실 {loss(e.baseline_loss)} → {loss(e.candidate_loss)}</span>}
          <span>{e.message}</span>
        </div>
      )}
      <div className="row">
        <button className="txt" onClick={() => run('taste_evaluate')}>평가</button>
        <button className="go" disabled={e?.verdict !== 'passed'} onClick={() => run('taste_approve')}>승인</button>
        <button className="txt" disabled={!t.can_rollback} onClick={() => run('taste_rollback')}>이전 모델</button>
        <button className="txt danger" onClick={() => run('taste_reset')}>초기화</button>
      </div>
    </div>
  );
}

function App() {
  const [folder, setFolder] = useState('');
  const [excluded, setExcluded] = useState<Cut[]>([]);
  const [plans, setPlans] = useState<Cut[][] | null>(null);
  const feedback = useRef(new WeakMap<Cut[], Record<string, Signal>>());
  const [cuts, setCuts] = useState<Cut[]>([]);
  const [sel, setSel] = useState(0);
  const [busy, setBusy] = useState('');
  const [prog, setProg] = useState<RenderStep | null>(null);
  const [renderAt, setRenderAt] = useState(0);
  // the rendered file on YouTube: null = not yet, 'busy' while uploading
  const [posted, setPosted] = useState<{ url: string; privacy: string; already: boolean } | 'busy' | null>(null);
  const [report, setReport] = useState<Report | null>(null);
  const [error, setError] = useState('');
  const [subs, setSubs] = useState(true);
  const [stab, setStab] = useState(false);
  const [previewing, setPreviewing] = useState(false);
  // the cut playing in the whole preview stays in view in the grid
  useEffect(() => { if (previewing) document.querySelector('.strip .cut.on')?.scrollIntoView({ block: 'nearest', behavior: 'smooth' }); }, [sel, previewing]);
  // 취향: 👍/👎로 응답한 구간(이 화면에서만 표시), 모델 상태, 패널
  const [answers, setAnswers] = useState<Record<string, boolean>>({});
  const [taste, setTaste] = useState<Taste | null>(null);
  const [tasteOpen, setTasteOpen] = useState(false);
  const spanKey = (c: Cut) => `${c.path}|${c.start.toFixed(3)}|${c.end.toFixed(3)}`;
  useEffect(() => { invoke<Taste>('taste_status').then(setTaste).catch(() => {}); }, []);
  // a press shows at once; the backend (taste.json + learning) catches up behind it, one answer at a time so the file is never
  // written twice at once, and only the latest press per span is sent. A failure puts back what the backend last took.
  const [pending, setPending] = useState<Record<string, true>>({});
  const saved = useRef<Record<string, boolean>>({});
  const queue = useRef(new Map<string, [Cut, boolean]>());
  const sending = useRef(false);
  async function answer(liked: boolean) {
    const c = cuts[sel], key = spanKey(c);
    setAnswers((a) => ({ ...a, [key]: liked }));
    setPending((p) => ({ ...p, [key]: true }));
    queue.current.set(key, [c, liked]);
    if (sending.current) return;
    sending.current = true;
    for (let next = queue.current.entries().next(); !next.done; next = queue.current.entries().next()) {
      const [key, [c, liked]] = next.value;
      queue.current.delete(key);
      if (saved.current[key] !== liked) {
        try { setTaste(await invoke<Taste>('taste_answer', { path: c.path, takenAt: c.taken_at, start: c.start, end: c.end, liked })); saved.current[key] = liked; }
        catch (e) {
          if (!queue.current.has(key)) setAnswers((a) => ({ ...a, [key]: saved.current[key] }));
          const msg = `취향 반영 실패: ${e}`;
          setError(msg); setTimeout(() => setError((x) => (x === msg ? '' : x)), 4000);
        }
      }
      if (!queue.current.has(key)) setPending((p) => { const { [key]: _, ...rest } = p; return rest; });
    }
    sending.current = false;
  }
  async function runTaste(cmd: string) {
    if (cmd === 'taste_reset' && !(await ask('취향 응답, 모델, 이전 모델을 모두 지웁니다. 원본과 저장한 컷은 그대로입니다.', { title: '취향 초기화', kind: 'warning' }))) return;
    try { setError(''); setTaste(await invoke<Taste>(cmd)); if (cmd === 'taste_reset') { setAnswers({}); saved.current = {}; feedback.current = new WeakMap(); } } catch (e) { setError(String(e)); }
  }
  // 날짜 화면의 업로드/지우기: the day is the folder name (260725)
  const day = name(folder.replace(/[\\/]+$/, '')) ?? '';
  const [sync, setSync] = useState<Record<string, any> | null>(null);
  // a YouTube upload in progress (the bar), `at` = when its current file started
  const [up, setUp] = useState<{ step: UploadStep; at: number } | null>(null);
  useEffect(() => { const p = listen<UploadStep>('upload-progress', (e) => setUp((u) => ({ step: e.payload, at: e.payload[0] === 0 || !u ? Date.now() : u.at }))); return () => { p.then((f) => f()); }; }, []);
  const cancelled = (e: unknown) => String(e).includes('업로드를 취소');
  async function runSync(what: 'photos' | 'cleanup') {
    if (what === 'cleanup' && !(await ask(`${day}: 구글포토에 올라간 export 사진을 휴지통으로 옮깁니다. 영상과 올리지 않은 사진은 그대로 둡니다.`, { title: '원본 지우기', kind: 'warning' }))) return;
    setError(''); setSync(null); setBusy(what === 'photos' ? '구글포토 올리는 중' : '정리 중');
    try { setSync({ what, ...(await invoke<Record<string, any>>('sync', { what, day })) }); } catch (e) { setError(String(e)); }
    setBusy('');
  }
  // the render just made, as an unlisted video titled after the day; the script refuses a second upload of the same file
  // also from the render history (the backend records the link there); `posted` is only the render bar's file
  async function postFinal(file: string) {
    const bar = file === report?.out;
    setError(''); if (bar) setPosted('busy'); setBusy('완성본 올리는 중'); setUp({ step: [0, 0], at: Date.now() });
    try { const r = await invoke<{ url: string; privacy: string; already: boolean }>('sync', { what: 'final', day, file, folder }); if (bar) setPosted(r); }
    catch (e) { if (!cancelled(e)) setError(String(e)); if (bar) setPosted(null); }
    setBusy(''); setUp(null); listRenders();
  }
  // this folder's renders (kept across restarts; a new render deletes the older files)
  const [renders, setRenders] = useState<Render[]>([]);
  const listRenders = (f = folder) => { if (f) invoke<Render[]>('render_list', { folder: f }).then(setRenders).catch(() => {}); else setRenders([]); };
  useEffect(() => listRenders(), [folder]);
  async function removeRender(r: Render) {
    if (!(await ask(r.gone ? '이 기록을 지웁니다. 유튜브 영상은 그대로예요.' : `${name(r.file)} 파일을 지웁니다.`, { title: '렌더 지우기', kind: 'warning' }))) return;
    try { await invoke('render_remove', { file: r.file }); if (r.file === report?.out) setReport(null); } catch (e) { setError(String(e)); }
    listRenders();
  }
  const renderRow = (r: Render) => (
    <div key={r.file} className="rrow">
      {r.thumb && <img width="64" height="36" style={{ borderRadius: 4, marginRight: 6 }} src={convertFileSrc(r.thumb)} alt="썸네일" title={r.thumb} />}
      <span title={r.gone ? '파일은 지움' : r.file}>{when(r.at)} · {clock(r.duration)}</span>
      {!r.gone && <button title="재생" onClick={() => invoke('open_out', { target: r.file, folder: false }).catch((e) => setError(String(e)))}><Icon d={PLAY} /></button>}
      {!r.gone && <button title="폴더 열기" onClick={() => invoke('open_out', { target: r.file, folder: true }).catch((e) => setError(String(e)))}><Icon d={FOLDER} /></button>}
      {r.url ? <button className="link" title={r.url} onClick={() => invoke('open_out', { target: r.url, folder: false })}><Icon d={YT} /></button>
        : <button title="유튜브 올리기" disabled={!!busy} onClick={() => { setMenu(null); void postFinal(r.file); }}><Icon d={UPLOAD} /></button>}
      <button title="지우기" className="danger" disabled={!!busy} onClick={() => { setMenu(null); void removeRender(r); }}><Icon d={TRASH} /></button>
    </div>);
  const [bgm, setBgmRaw] = useState('');
  const [bgmStart, setBgmStart] = useState(0);
  const [bgmEnd, setBgmEnd] = useState<number | null>(null); // set = the music ends with the video
  const [choosingStart, setChoosingStart] = useState(false);
  const [beats, setBeats] = useState<Beats | null>(null);
  const [tapping, setTapping] = useState(false);
  async function setBgm(f: string, start = 0, end: number | null = null) {
    setBgmRaw(f); setBgmStart(f && Number.isFinite(start) ? Math.max(0, Math.round(start * 10) / 10) : 0);
    setBgmEnd(f && end != null && Number.isFinite(end) && end > 0 ? Math.round(end * 10) / 10 : null);
    setBeats(null); setChoosingStart(false); setTapping(false);
    if (!f) return;
    setBusy('박자 분석 중');
    try { setBeats(await invoke<Beats>('analyze_beats', { music: f })); } catch (e) { setError(String(e)); }
    setBusy('');
  }
  // cut ends snapped to the beats (downbeats preferred); without regular beats, or when snapping fails, the list as it was.
  // Pinned cuts (or the ones `fixed` names) keep their span.
  async function snapped(list: Cut[], fixed = (c: Cut) => !!c.pinned) {
    if (!beats?.regular) return list;
    try {
      const r = await invoke<[number, number][]>('beat_snap', { beats, bgmStart, bgmEnd, cuts: list.map((c) => ({ video: c.kind === 'video', start: c.start, end: c.end, source: c.kind === 'video' ? c.duration : 0, onsets: c.onsets ?? [], speech: c.speech ?? [], fixed: fixed(c) })) });
      return list.map((c, i) => (fixed(c) ? c : { ...c, start: r[i][0], end: r[i][1] }));
    } catch (e) { setError(String(e)); return list; }
  }
  // undo/redo: snapshots of the cut list; a burst of edits to one cut (slider drag) collapses into one step
  const past = useRef<Cut[][]>([]);
  const future = useRef<Cut[][]>([]);
  const last = useRef({ key: '', at: 0 });
  const cutsRef = useRef<Cut[]>([]);
  cutsRef.current = cuts;
  // a short "삭제됨 [되돌리기]" / "편집안 적용됨 [되돌리기]" note (`sel`: the cut to select after undoing); any other edit or undo hides it
  const [note, setNote] = useState<{ text: string; sel: number } | null>(null);
  useEffect(() => { if (!note) return; const t = setTimeout(() => setNote(null), note.sel < 0 ? 8000 : 4000); return () => clearTimeout(t); }, [note]);
  // the open menu: a grid card's right-click menu (i = the cut), a header menu, or a start screen card's
  const [menu, setMenu] = useState<{ x: number; y: number; kind: 'cut' | 'load' | 'out' | 'more' | 'project'; i?: number; folder?: string } | null>(null);
  const menuAt = (e: React.MouseEvent, kind: 'load' | 'out' | 'more') => { e.stopPropagation(); const r = e.currentTarget.getBoundingClientRect(); setMenu(menu?.kind === kind ? null : { x: r.left, y: r.bottom + 4, kind }); };
  const edit = (next: Cut[], key = '', manual = false) => {
    if (manual || key) feedback.current.set(next, changes(feedback.current.get(cutsRef.current) ?? {}, cutsRef.current, next));
    else if (feedback.current.has(cutsRef.current)) {
      const retained = new Set(next);
      if (cutsRef.current.every(c => retained.has(c))) feedback.current.set(next, feedback.current.get(cutsRef.current)!);
    }
    const now = Date.now();
    setNote(null);
    // a boundary drag in the whole preview is one step however long it pauses
    if (!(key && last.current.key === key && (now - last.current.at < 800 || key.startsWith('edge')))) past.current.push(cutsRef.current);
    last.current = { key, at: now };
    future.current = [];
    // sources leaving the timeline stay available in the source pool, with their analysis
    const on = new Set(next.map((c) => c.path)), gone = cutsRef.current.filter((c) => !on.has(c.path));
    if (gone.length) setExcluded((p) => archive(p, gone));
    setCuts(next);
  };
  // every automatic plan (AI, compared plan, imported plan) and version lands here: the edit before it is kept as a version
  const replace = (next: Cut[], kind: string, partial = false) => {
    const before = cutsRef.current, signals = carry(feedback.current.get(before) ?? {}, before, next, partial);
    invoke('version_add', { version: { folder, at: Date.now(), kind, cuts: slim(before) } }).catch((e) => setError(`이전 편집 저장 실패: ${e}`));
    edit(next);
    if (Object.keys(signals).length) feedback.current.set(next, signals);
  };
  const pin = (i: number) => edit(cuts.map((c, k) => (k === i ? { ...c, pinned: c.pinned ? undefined : true } : c)), '', true);
  const undo = () => { setNote(null); const p = past.current.pop(); if (p) { future.current.push(cutsRef.current); last.current.key = ''; setCuts(p); setSel((s) => Math.min(s, p.length - 1)); } };
  const redo = () => { const f = future.current.pop(); if (f) { past.current.push(cutsRef.current); last.current.key = ''; setCuts(f); } };
  const move = (d: number, from = sel) => { const j = from + d; if (j < 0 || j >= cuts.length) return; const n = [...cuts]; [n[from], n[j]] = [n[j], n[from]]; edit(n); setSel(j); };
  const remove = (at = sel) => {
    if (!cuts[at]) return;
    edit(cuts.filter((_, i) => i !== at), '', true); setSel(selAfterRemove(at, cuts.length)); setNote({ text: '삭제됨', sel: at });
    if (cuts.length === 1) setPreviewing(false);
  };
  // a new cut of the same video from the play position (4 s, kept inside the video), right after the current one
  const add = (at: number) => {
    const c = cuts[sel];
    if (!c) return;
    const start = Math.max(0, Math.min(at, c.duration - VIDEO_SECS));
    edit([...cuts.slice(0, sel + 1), { ...c, id: crypto.randomUUID(), pinned: undefined, start, end: Math.min(start + VIDEO_SECS, c.duration) }, ...cuts.slice(sel + 1)]);
    setSel(sel + 1);
  };
  // drag a grid card to a new place (one undo step); the dragged card ends up selected
  const drop = (from: number, slot: number) => {
    const [n, to] = reorder(cutsRef.current, from, slot);
    if (to !== from) { edit(n); setSel(previewing ? n.indexOf(cutsRef.current[sel]) : to); }
  };
  const dropRef = useRef(drop);
  dropRef.current = drop;
  const stripRef = useRef<HTMLElement>(null);
  // pointer events, not HTML5 drag, so the window's folder drop is untouched; a press becomes a drag after 6 px
  const press = useRef<{ i: number; x: number; y: number; ghost?: HTMLElement } | null>(null);
  const clickBlocked = useRef(false);
  const [drag, setDrag] = useState<{ from: number; slot: number; left: number; top: number; height: number } | null>(null);
  const dragRef = useRef(drag);
  dragRef.current = drag;
  useEffect(() => {
    let raf = 0, px = 0, py = 0;
    const cards = () => [...stripRef.current!.querySelectorAll<HTMLElement>('.cut')];
    const aim = () => {
      const p = press.current, all = cards();
      if (!p?.ghost || !all.length) return;
      const [k, after] = dropAt(all.map((c) => c.getBoundingClientRect()), px, py), el = all[k];
      setDrag({ from: p.i, slot: k + (after ? 1 : 0), left: el.offsetLeft + (after ? el.offsetWidth + 2 : -8), top: el.offsetTop, height: el.offsetHeight });
    };
    // near the grid's top or bottom edge it scrolls, faster the closer the pointer
    const scroll = () => {
      const s = stripRef.current!, r = s.getBoundingClientRect();
      const v = py < r.top + 48 ? py - r.top - 48 : py > r.bottom - 48 ? py - r.bottom + 48 : 0;
      if (v) { s.scrollTop += v / 4; aim(); }
      raf = requestAnimationFrame(scroll);
    };
    const end = (apply: boolean) => {
      const p = press.current, d = dragRef.current;
      press.current = null;
      if (!p?.ghost) return;
      cancelAnimationFrame(raf); p.ghost.remove(); setDrag(null);
      clickBlocked.current = true; setTimeout(() => { clickBlocked.current = false; });
      if (apply && d) dropRef.current(d.from, d.slot);
    };
    const move = (e: PointerEvent) => {
      const p = press.current;
      if (!p) return;
      px = e.clientX; py = e.clientY;
      if (!p.ghost) {
        if (Math.hypot(px - p.x, py - p.y) < 6) return;
        const card = cards()[p.i];
        p.ghost = card.cloneNode(true) as HTMLElement;
        p.ghost.className = 'cut ghost';
        p.ghost.style.width = `${card.offsetWidth}px`;
        document.body.append(p.ghost);
        raf = requestAnimationFrame(scroll);
      }
      // small copy beside the pointer (down-right), so it never hides the drop line under the pointer
      p.ghost.style.left = `${px + 14}px`; p.ghost.style.top = `${py + 14}px`;
      aim();
    };
    const up = () => end(true), cancel = () => end(false);
    const esc = (e: KeyboardEvent) => { if (e.key === 'Escape') cancel(); };
    window.addEventListener('pointermove', move); window.addEventListener('pointerup', up); window.addEventListener('pointercancel', cancel); window.addEventListener('blur', cancel); window.addEventListener('keydown', esc);
    return () => { end(false); window.removeEventListener('pointermove', move); window.removeEventListener('pointerup', up); window.removeEventListener('pointercancel', cancel); window.removeEventListener('blur', cancel); window.removeEventListener('keydown', esc); };
  }, []);
  const split = (at: number) => {
    const c = cuts[sel];
    if (!c || !(at - c.start >= 0.25 && c.end - at >= 0.25)) return;
    edit([...cuts.slice(0, sel), { ...c, end: at }, { ...c, id: crypto.randomUUID(), start: at }, ...cuts.slice(sel + 1)]);
    setSel(sel + 1);
  };

  useEffect(() => {
    const k = (e: KeyboardEvent) => {
      if (document.querySelector('dialog.choices[open]')) return;
      if (e.key === 'Escape') setMenu(null);
      // Delete/Backspace removes the selected cut, unless typing in a field or a panel is open (Backspace = drop a tap while tapping)
      const t = e.target as HTMLElement;
      const free = !e.ctrlKey && !e.metaKey && !e.altKey && !tapping && !choosingStart && !tasteOpen && !home && !t.closest('input, textarea, select, [contenteditable="true"]');
      if ((e.key === 'Delete' || e.key === 'Backspace') && free) {
        e.preventDefault(); setMenu(null); remove(); return;
      }
      // Space plays/pauses the visible player (cut editor video or the whole preview), never the focused button
      if (e.code === 'Space' && free) {
        e.preventDefault();
        if (e.repeat) return;
        const v = document.querySelector<HTMLVideoElement>('video.stage');
        if (v) v.paused ? void v.play() : v.pause();
        else document.querySelector<HTMLButtonElement>('.pvbar > button')?.click();
        return;
      }
      const key = e.key.toLowerCase();
      if (home || !(e.ctrlKey || e.metaKey) || (key !== 'z' && key !== 'y')) return;
      e.preventDefault(); key === 'y' || e.shiftKey ? redo() : undo();
    };
    // a focused button fires its click on Space keyup, so stop that too
    const up = (e: KeyboardEvent) => { if (e.code === 'Space' && (e.target as HTMLElement).closest('button')) e.preventDefault(); };
    window.addEventListener('keydown', k); window.addEventListener('keyup', up);
    return () => { window.removeEventListener('keydown', k); window.removeEventListener('keyup', up); };
  });

  // the menu closes on any press outside it (and on scroll / leaving the window)
  useEffect(() => {
    if (!menu) return;
    const close = () => setMenu(null);
    window.addEventListener('pointerdown', close); window.addEventListener('blur', close); window.addEventListener('wheel', close);
    return () => { window.removeEventListener('pointerdown', close); window.removeEventListener('blur', close); window.removeEventListener('wheel', close); };
  }, [!!menu]);

  useEffect(() => { const p = listen<RenderStep>('render-progress', (e) => setProg(e.payload)); return () => { p.then((f) => f()); }; }, []);

  // a folder edited before comes back as it was left; `fresh` re-reads and re-analyzes it from scratch
  async function load(f = folder, fresh = false) {
    try { await autosave.flush(); } catch (e) { setError(`저장 실패: ${e}`); return; } // the last second's edit, before another folder replaces it
    setError(''); setReport(null); setPosted(null); setHome(false); setPreviewing(false); setPanel(null);
    if (!fresh) {
      const j = await invoke<string | null>('load_session', { folder: f }).catch(() => null);
      if (j) { await resume(j); return; }
    }
    setFolder(f); setExcluded([]); setCuts([]); setSel(0); past.current = []; future.current = []; setBusy('읽는 중');
    try {
      const media = await invoke<Media[]>('scan', { folder: f, includeExcluded: true });
      setExcluded(media.filter(m => m.excluded).map(m => ({ ...m, start: 0, end: PHOTO_SECS })));
      const list: Cut[] = media.filter(m => !m.excluded).map((m) => ({ ...m, start: 0, end: m.kind === 'photo' ? PHOTO_SECS : Math.min(VIDEO_SECS, m.duration) }));
      setCuts(list);
      const vids = list.filter((c) => c.kind === 'video');
      let done = 0;
      setBusy(`분석 0/${vids.length}`);
      // two at a time: ffmpeg already uses several cores per job
      const queue = [...vids];
      await Promise.all([0, 1].map(async () => {
        for (let c = queue.shift(); c; c = queue.shift()) {
          const id = c.id;
          try {
            const analysis = await invoke<Analysis>('analyze', { path: c.path, duration: c.duration, takenAt: c.taken_at });
            const best = analysis.candidates[0];
            setCuts((all) => all.map((x) => x.id === id ? { ...x, analysis, ...(best && !x.pinned ? { start: best.start, end: best.end } : {}) } : x));
            // speech keeps the first pick from starting/ending mid-sentence; no SenseVoice -> no speech info, cut stays
            const speech = await invoke<Seg[]>('transcribe', { path: c.path, proxy: analysis.proxy }).catch(() => [] as Seg[]);
            const [s, e] = best ? await invoke<[number, number]>('protect', { start: best.start, end: best.end, segs: speech, duration: c.duration }) : [0, 0];
            const onsets = await invoke<number[]>('clip_onsets', { path: c.path, proxy: analysis.proxy }).catch(() => [] as number[]);
            setCuts((all) => all.map((x) => x.id === id ? { ...x, speech, onsets, ...(best && !x.pinned && x.start === best.start && x.end === best.end ? { start: s, end: e } : {}) } : x));
          } catch (e) { setError(`${name(c.path)}: ${e}`); }
          setBusy(`분석 ${++done}/${vids.length}`);
        }
      }));
    } catch (e) { setError(String(e)); }
    setBusy('');
  }

  // 로컬 AI: every source once, in shooting order, on its best recommended span (kept off mid-sentence), photos at the default length
  const localPlan = (list: Cut[]) => {
    const seen = new Map<string, Cut>();
    list.forEach((c) => { if (!seen.has(c.path)) seen.set(c.path, c); });
    return Promise.all([...seen.values()].sort((a, b) => a.taken_at.localeCompare(b.taken_at)).map(async (c): Promise<Cut> => {
      const best = c.analysis?.candidates[0];
      if (c.kind === 'photo') return { ...c, start: 0, end: PHOTO_SECS, caption: undefined, reason: undefined };
      if (!best) return c;
      const [start, end] = await invoke<[number, number]>('protect', { start: best.start, end: best.end, segs: c.speech ?? [], duration: c.duration });
      return { ...c, start, end, caption: undefined, reason: undefined };
    }));
  };
  async function compare() {
    setBusy('편집안 만드는 중');
    try {
      const options = await Promise.all(styles.map(async style => {
        const list = variant(cuts, style);
        for (const c of list) {
          if (!c.speech?.length || !c.analysis?.candidates.length) continue;
          [c.start, c.end] = await invoke<[number, number]>('protect', { start: c.start, end: c.end, segs: c.speech, duration: c.duration });
        }
        return snapped(keepPinned(cuts, list));
      }));
      if (cuts === cutsRef.current) setPlans(options);
    } catch (e) { setError(String(e)); }
    finally { setBusy(''); }
  }

  async function exportEdit() {
    const d = await open({ directory: true });
    if (typeof d !== 'string') return;
    try {
      setError(''); setBusy('편집안 내보냄: ' + await invoke<string>('export_edit', { parent: d, sources: sources(cutsRef.current), timeline: timelineOf(cuts), target: total }));
    } catch (e) { setError(String(e)); }
  }
  async function importEdit() {
    const f = await open({ filters: [{ name: '편집안', extensions: ['json'] }] });
    if (typeof f !== 'string') return;
    try { setError(''); const plan = fromClips(await invoke<Clip[]>('import_edit', { file: f, sources: sources(cutsRef.current) }), cutsRef.current); replace(keepPinned(cutsRef.current, plan), '편집안 불러오기'); setSel(0); } catch (e) { setError(String(e)); }
  }
  // 구독 AI (claude / codex / agy CLI already signed in on this PC) writes the edit plan; analysis stays local
  const [engines, setEngines] = useState<[string, string, string[]][]>([]);
  const [engine, setEngineRaw] = useState(aiPick.engine ?? '');
  const [model, setModel] = useState(aiPick.model ?? '');
  const [request, setRequest] = useState('');
  const [length, setLength] = useState(LENGTHS.some(([v]) => v === aiPick.length) ? aiPick.length! : 0);
  useEffect(() => { localStorage.setItem('aiPick', JSON.stringify({ engine, model, length })); }, [engine, model, length]);
  const setEngine = (e: string) => { setEngineRaw(e); setModel(''); };
  // while the CLI runs: when it started and its latest step (ai-progress), for the elapsed time and the cancel bar
  const [aiRun, setAiRun] = useState<{ at: number; step: string } | null>(null);
  const [, tick] = useState(0);
  // a saved engine or model this PC no longer offers falls back to the default
  useEffect(() => {
    const keep = (list: [string, string, string[]][]) => {
      setEngines(list);
      const e = list.find((x) => x[0] === aiPick.engine);
      if (!e) setEngine(''); else if (!e[2].includes(aiPick.model ?? '')) setModel('');
    };
    invoke<[string, string, string[]][]>('ai_engines').then(keep).catch(() => keep([]));
  }, []);
  useEffect(() => { const p = listen<string>('ai-progress', (e) => setAiRun((r) => r && { ...r, step: e.payload || r.step })); return () => { p.then((f) => f()); }; }, []);
  useEffect(() => { if (!aiRun && !prog) return; const t = setInterval(() => tick((n) => n + 1), 1000); return () => clearInterval(t); }, [!!aiRun, !!prog]);
  // 적용: a new edit plan from the analysis already made (no re-analysis, no render), snapped to the beats; one undo step
  async function applyPlan() {
    const list = cutsRef.current;
    if (!list.length) return;
    setError(''); setBusy(engine ? `${engines.find((e) => e[0] === engine)?.[1] ?? engine} 편집 중` : '편집안 만드는 중');
    if (engine) setAiRun({ at: Date.now(), step: '' });
    const target = length || list.reduce((t, c) => t + c.end - c.start, 0);
    try {
      const plan = engine ? fromClips(await invoke<Clip[]>('ai_edit', { engine, model, sources: sources(list), timeline: timelineOf(list), brief: { target, request, pinned: pinsOf(list) } }), list) : await localPlan(list);
      const next = await snapped(keepPinned(cutsRef.current, plan));
      replace(keepPinned(cutsRef.current, next), engine ? 'AI 편집' : '로컬 편집'); setSel(0); setNote({ text: '편집안 적용됨', sel: -1 });
    } catch (e) { setError(String(e)); }
    setBusy(''); setAiRun(null);
  }
  const pinsOf = (list: Cut[]) => list.flatMap((c, i) => (c.pinned ? [i] : []));
  // only these cuts (numbers from 0, one unbroken run) go to the subscription AI; nothing changes unless its plan is valid
  async function redoCuts(indexes: number[], engine: string, request: string) {
    const r = run(indexes, cutsRef.current.length);
    if (!r) { setError('이어진 컷만 다시 편집할 수 있습니다'); return; }
    const part = cutsRef.current.slice(r[0], r[1] + 1), inside = new Set(part.map((c) => c.id));
    if (part.every((c) => c.pinned)) { setError('고른 컷이 모두 고정되어 있습니다'); return; }
    setError(''); setBusy(`${r[0] + 1}–${r[1] + 1}번 편집 중`); setAiRun({ at: Date.now(), step: '' });
    try {
      const target = part.reduce((t, c) => t + c.end - c.start, 0);
      const clips = await invoke<Clip[]>('ai_edit', { engine, model: engine === engineRef.current.engine ? engineRef.current.model : '', sources: sources(part), timeline: timelineOf(part), brief: { target, request, pinned: pinsOf(part) } });
      const put = (plan: Cut[]) => { const n = replaceRun(cutsRef.current, part, plan); if (!n) throw Error('그사이 구간이 바뀌어 적용하지 않았습니다'); return n; };
      const plan = fromClips(clips, part), fresh = new Set(plan.map((c) => c.id));
      const tuned = (await snapped(put(plan), (c) => !fresh.has(c.id))).filter((c) => fresh.has(c.id));
      const next = put(tuned);
      replace(next, '구간 편집', true); setPanel(null); setNote({ text: '구간 편집 적용됨', sel: -1 });
      setSel(Math.max(0, next.findIndex((c) => fresh.has(c.id) || inside.has(c.id))));
    } catch (e) { setError(e instanceof Error ? e.message : String(e)); }
    setBusy(''); setAiRun(null);
  }
  const engineRef = useRef({ engine, model });
  engineRef.current = { engine, model };
  // one side panel at a time: re-edit a range, the source pool, versions or the render check
  const [panel, setPanel] = useState<{ kind: 'redo' } & Range | { kind: 'bin' } | { kind: 'versions' } | { kind: 'check'; found: Problem[] } | null>(null);
  const [binBusy, setBinBusy] = useState(false);
  const [adding, setAdding] = useState('');
  async function openBin() {
    if (panel?.kind === 'bin') { setPanel(null); return; }
    setPanel({ kind: 'bin' }); setBinBusy(true);
    // the folder as it is now: also what older edits dropped and files added since
    try { const all = await invoke<Media[]>('folder_media', { folder }); setExcluded((p) => archive(p, unused(all.map((m) => ({ ...m, start: 0, end: m.kind === 'photo' ? PHOTO_SECS : 0 })), cutsRef.current))); }
    catch (e) { setError(String(e)); }
    setBinBusy(false);
  }
  // a source from the pool (or a restored photo) as a new cut before cut `slot`; without one, after the selected cut
  async function addSource(source: Cut, slot = sel + 1) {
    const next = cutsRef.current[slot]?.id, prev = cutsRef.current[slot - 1]?.id;
    try {
      if (source.kind === 'video' && !source.analysis) { setAdding(source.path); setBusy('원본 분석 중'); }
      const c = await ready(source, invoke), list = cutsRef.current;
      setExcluded((p) => archive(p, [c]));
      // analysis takes a while: the place is found again by its neighbours
      const a = list.findIndex((x) => x.id === next), b = list.findIndex((x) => x.id === prev), at = a >= 0 ? a : b >= 0 ? b + 1 : Math.min(slot, list.length);
      edit([...list.slice(0, at), { ...c, id: crypto.randomUUID() }, ...list.slice(at)]); setSel(at); setNote({ text: source.kind === 'photo' ? '사진 추가됨' : '영상 추가됨', sel: -1 });
    } catch (e) { setError(`${name(source.path)}: ${e}`); }
    if (source.kind === 'video' && !source.analysis) { setAdding(''); setBusy(''); }
  }
  const [versions, setVersions] = useState<Version[] | null>(null);
  function openVersions() {
    if (panel?.kind === 'versions') { setPanel(null); return; }
    setVersions(null); setPanel({ kind: 'versions' });
    invoke<Version[]>('version_list', { folder }).then(setVersions).catch((e) => { setVersions([]); setError(String(e)); });
  }
  async function restoreVersion(v: Version) {
    const list = hydrate(v.cuts, [...cutsRef.current, ...excluded]);
    // a source this session never analyzed (the folder was read again since) is analyzed now; one that fails stays for the render check
    const bare = new Set(list.filter((c) => c.kind === 'video' && !c.analysis).map((c) => c.path));
    if (bare.size) setBusy('원본 분석 중');
    const got: Cut[] = [];
    for (const p of bare) { try { got.push(await ready(list.find((c) => c.path === p)!, invoke)); } catch (e) { setError(`${name(p)}: ${e}`); } }
    if (bare.size) setBusy('');
    replace(got.length ? hydrate(list, got) : list, '되돌아가기'); setSel(0); setPanel(null); setNote({ text: '이전 편집으로 돌아감', sel: -1 });
  }

  // session: autosaved while there are cuts; the header button brings it back (cuts whose source is gone are dropped by the backend)
  const autosave = useAutosave(cuts.length > 0, () => JSON.stringify({ folder, bgm, bgmStart, bgmEnd, subs, stab, cuts, excluded }), [cuts, folder, bgm, bgmStart, bgmEnd, subs, stab, excluded]);
  // start screen: shown at launch and from the header's home button; a folder dropped on the window opens it
  const [batch, setBatch] = useState(false);
  const [home, setHome] = useState(true);
  const [projects, setProjects] = useState<Project[]>([]);
  const [hover, setHover] = useState(false);
  useEffect(() => { if (home && !batch) invoke<Project[]>('recent_projects').then(setProjects).catch((e) => setError(String(e))); }, [home, batch]);
  const openRef = useRef((_: string) => {});
  openRef.current = (f: string) => { if (!busy && !batch) void load(f); };
  useEffect(() => {
    const p = getCurrentWebview().onDragDropEvent((e) => {
      const t = e.payload.type;
      setHover(t === 'enter' || t === 'over');
      // a dropped file opens the folder it is in
      if (t === 'drop' && e.payload.paths[0]) openRef.current(e.payload.paths[0].replace(/[\\/][^\\/]+\.\w{2,5}$/, ''));
    });
    return () => { p.then((f) => f()); };
  }, []);
  async function pickFolder() { const d = await open({ directory: true }); if (typeof d === 'string') await load(d); }
  async function openProject(p: Project) {
    if (p.missing) { setError(`원본 폴더가 없습니다: ${p.folder}`); return; }
    await load(p.folder);
  }
  async function resume(j: string) {
    const d = JSON.parse(j);
    setError(''); setReport(null); past.current = []; future.current = [];
    // sessions saved before the single folder kept photos/videos apart; the video (cam) folder is the day's folder
    const f = d.folder ?? d.videos ?? d.photos ?? '';
    if (f) await invoke('allow_folder', { folder: f });
    setFolder(f); setSubs(d.subs ?? true); setStab(d.stab ?? false);
    setExcluded(d.excluded ?? []);
    setCuts(d.cuts); setSel(0);
    await setBgm(d.bgm ?? '', d.bgmStart ?? 0, d.bgmEnd ?? null);
  }

  if (import.meta.env.DEV) (window as any).__av = { invoke, load, setHome, setStab, setFolder, setEngine, setModel, setRequest, setLength, applyPlan, render, setBgm, setSel, plan: () => cutsRef.current, beats: () => beats, report: () => report, error: () => error };

  // a render from the button looks for problems first: missing files stop it, the rest only asks once, nothing found = straight on
  async function checkedRender(anyway = false) {
    setError(''); setBusy('점검 중');
    let found: Problem[] = [];
    try { found = anyway ? await missing(cuts, bgm, invoke) : await inspect(cuts, bgm, subs, invoke); }
    catch (e) { setError(String(e)); setBusy(''); return; }
    setBusy('');
    if (found.length) { setPanel({ kind: 'check', found }); return; }
    setPanel(null);
    await render();
  }
  const jump = (i: number) => { setSel(i); requestAnimationFrame(() => document.querySelector('.strip .cut.on')?.scrollIntoView({ block: 'nearest' })); };
  async function render() {
    setError(''); setReport(null); setPosted(null); setProg(['cut', 0, cuts.length]); setRenderAt(Date.now()); setBusy('렌더 중');
    try {
      const result = await invoke<Report>('render', { folder, bgm, bgmStart, bgmEnd, cuts: renderCuts(cuts, subs, stab) });
      setReport(result);
      if (result.decode_ok) for (const s of Object.values(feedback.current.get(cuts) ?? {})) {
        if (!s.liked && cuts.some(c => c.path === s.path && c.start < s.end && c.end > s.start)) continue;
        try {
          setTaste(await invoke<Taste>('taste_answer', { path: s.path, takenAt: s.taken_at, start: s.start, end: s.end, liked: s.liked, inferred: true }));
        } catch (e) { setError('취향 반영 실패 · ' + String(e)); }
      }
    } catch (e) { if (!String(e).includes('렌더를 취소')) setError(String(e)); } // a cancel just closes the bar
    setBusy(''); setProg(null); listRenders();
  }

  const total = useMemo(() => cuts.reduce((s, c) => s + c.end - c.start, 0), [cuts]);
  const cur = cuts[sel];
  const redoRange = panel?.kind === 'redo' && cuts.length > 0 ? { from: Math.min(panel.from, cuts.length - 1), to: Math.min(panel.to, cuts.length - 1) } : null;
  const update = (c: Cut) => edit(cuts.map((x, i) => (i === sel ? c : x)), c.id);

  return (
    <div className="app">
      {batch ? <Batch engines={engines} recent={projects.filter(p => !p.missing).map(p => p.folder)} progress={prog} reset={() => setProg(null)} close={() => setBatch(false)} />
        : home ? <Home onBatch={() => setBatch(true)} projects={projects} hover={hover} error={error} onOpen={(f) => openProject(projects.find((p) => p.folder === f)!)} onPick={pickFolder}
        onMenu={(e, p) => setMenu({ x: e.clientX, y: e.clientY, kind: 'project', folder: p.folder })} /> : <>
      <header>
        <button className="icon" title="처음 화면" disabled={!!busy} onClick={async () => {
          try {
            await autosave.flush();
            setPanel(null); setHome(true);
          } catch (e) { setError(String(e)); }
        }}><Icon d="M3 11 12 4l9 7M5 10v10h5v-6h4v6h5V10" /></button>
        {/* ① 불러오기 · ② AI 편집 · ③ 렌더·업로드 */}
        <span className="grp"><i>1</i>
          <button className="txt pick" title={folder} disabled={!!busy} onPointerDown={(e) => e.stopPropagation()} onClick={(e) => menuAt(e, 'load')}>{day || '폴더'}<Icon d={CARET} /></button>
        </span>
        <span className="grp grow"><i>2</i>
          <select title="편집안을 만들 AI" value={engine} disabled={!!busy} onChange={(e) => setEngine(e.target.value)}>
            <option value="">로컬 AI</option>
            {engines.map(([id, label]) => <option key={id} value={id}>{label}</option>)}
          </select>
          {engine && <>
            <select title="모델" value={model} disabled={!!busy} onChange={(e) => setModel(e.target.value)}>
              <option value="">기본 모델</option>
              {engines.find((e) => e[0] === engine)?.[2].map((m) => <option key={m} value={m}>{m}</option>)}
            </select>
            <select title="목표 길이" value={length} disabled={!!busy} onChange={(e) => setLength(+e.target.value)}>
              {LENGTHS.map(([v, l]) => <option key={v} value={v}>{l}</option>)}
            </select>
            <input className="ask" value={request} onChange={(e) => setRequest(e.target.value)} onKeyDown={(e) => { if (e.key === 'Enter' && !busy) void applyPlan(); }} placeholder="요청 (예: 잔잔하게, 바다 장면 위주)" spellCheck={false} disabled={!!busy} />
          </>}
          <button className="txt" title="로컬 편집안 비교 · 제외한 사진 복원" disabled={!!busy || !cuts.length} onClick={compare}>비교</button>
          <button className="go" title={engine ? '이 요청으로 편집안 만들기 (렌더는 하지 않음)' : '분석 추천 구간으로 편집안 다시 만들기'} disabled={!!busy || !cuts.length} onClick={applyPlan}>적용</button>
        </span>
        <span className="grp"><i>3</i>
          <button className="go" disabled={!!busy || !cuts.length} onClick={() => checkedRender()}>렌더</button>
          <button className="txt pick" disabled={!!busy || !day} onPointerDown={(e) => e.stopPropagation()} onClick={(e) => menuAt(e, 'out')}>내보내기/정리<Icon d={CARET} /></button>
        </span>
        <span className="tools">
          <button className={'icon' + (panel?.kind === 'bin' ? ' on' : '')} title="원본 보관함" disabled={!folder} onClick={openBin}><Icon d={ICONS.bin} /></button>
          <button className={'icon' + (panel?.kind === 'versions' ? ' on' : '')} title="이전 편집" disabled={!folder} onClick={openVersions}><Icon d={ICONS.history} /></button>
          <button className="icon" title="되돌리기 (Ctrl+Z)" disabled={!past.current.length} onClick={undo}><Icon d="M9 14 4 9l5-5M4 9h10a6 6 0 0 1 0 12h-3" /></button>
          <button className="icon" title="다시하기 (Ctrl+Shift+Z)" disabled={!future.current.length} onClick={redo}><Icon d="m15 14 5-5-5-5M20 9H10a6 6 0 0 0 0 12h3" /></button>
          <button className={'icon' + (tasteOpen ? ' on' : '')} title="더 보기" onPointerDown={(e) => e.stopPropagation()} onClick={(e) => menuAt(e, 'more')}><Icon d={MORE} /></button>
        </span>
      </header>
      {aiRun && <div className="aibar run">
        <span className="spin" />
        <b>{fmt((Date.now() - aiRun.at) / 1000).slice(0, -2)}</b>
        <span className="step">{aiRun.step || '준비 중'}</span>
        <button className="txt danger" onClick={() => invoke('ai_cancel')}>취소</button>
      </div>}
      <main>
        <section className={'strip' + (drag ? ' dragging' : '')} ref={stripRef}>
          {cuts.map((c, i) => (
            <div key={c.id} role="button" tabIndex={0} className={'cut' + (i === sel ? ' on' : '') + (drag?.from === i ? ' lift' : '') + (redoRange && i >= redoRange.from && i <= redoRange.to ? ' inrun' : '')} onClick={() => { if (!clickBlocked.current) setSel(i); }}
              onPointerDown={(e) => { if (e.button === 0) press.current = { i, x: e.clientX, y: e.clientY }; }} onContextMenu={(e) => { e.preventDefault(); setSel(i); setMenu({ x: e.clientX, y: e.clientY, kind: 'cut', i }); }}>
              {c.kind === 'photo' ? <img src={convertFileSrc(c.path)} loading="lazy" draggable={false} /> : <div className="vid">{c.analysis ? <video src={convertFileSrc(c.analysis.proxy) + `#t=${c.start}`} preload="metadata" muted /> : null}
                <span className="len"><svg width="9" height="9" viewBox="0 0 24 24" fill="currentColor"><path d={PLAY} /></svg>{(c.end - c.start).toFixed(1)}초</span>
                {/* where in the whole video this cut comes from; other cuts of the same video in a faint tone */}
                <span className="span">{cuts.filter((x) => x.path === c.path).map((x) => <i key={x.id} className={x.id === c.id ? 'on' : ''} style={{ left: `${(x.start / c.duration) * 100}%`, width: `${((x.end - x.start) / c.duration) * 100}%` }} />)}</span></div>}
              <span className="meta" title={`${c.taken_at.slice(11, 16)}${c.kind === 'video' ? ` · ${clock(c.start)}–${clock(c.end)} / ${clock(c.duration)}` : ''}`}><b>{i + 1}</b>{c.kind === 'video' ? `${clock(c.start)}–${clock(c.end)}` : c.taken_at.slice(11, 16)}{shakeOf(c) >= SHAKY && <i className="shaky" title="흔들림"><Icon d={WAVE} /></i>}{c.kind === 'photo' && <em>{(c.end - c.start).toFixed(1)}s</em>}</span>
              <PinButton on={c.pinned} toggle={() => pin(i)} />
            </div>
          ))}
          {drag && <i className="drop" style={{ left: drag.left, top: drag.top, height: drag.height }} />}
        </section>
        <section className="panel">{cur && previewing ? <FullPreview cuts={cuts} sel={sel} onCut={setSel} onEdit={(n,k) => edit(n,k,true)} onMenu={(e, i) => setMenu({ x: e.clientX, y: e.clientY, kind: 'cut', i })} subs={subs} bgm={bgm} bgmStart={bgmStart} bgmEnd={bgmEnd} onClose={() => setPreviewing(false)} /> : cur ? <Editor cut={cur} answer={answers[spanKey(cur)]} pending={!!pending[spanKey(cur)]} onAnswer={answer} onChange={update} onSplit={split} onAdd={add} /> : <p className="empty">폴더를 고르세요</p>}</section>
      </main>
      {sync && (
        <div className="sync" onClick={() => setSync(null)}>
          {sync.what === 'cleanup'
            ? <><b>휴지통 {sync.trashed.length}</b>{sync.kept.length > 0 && <span>남긴 {sync.kept.length}개: {sync.kept.map(name).join(', ')}</span>}</>
            : <b>올림 {sync.uploaded.length}</b>}
          {sync.failed?.map((f: string) => <span key={f} className="err">{f}</span>)}
        </div>
      )}
      {prog ? (() => {
        const el = (Date.now() - renderAt) / 1000, st = renderStatus(prog, el);
        return <div className="renderbar">
          <span className="spin" /><b>{st.label}</b>
          <progress value={st.frac} max={1} />
          <span className="time">{mmss(el)}{st.left != null && ` · 약 ${mmss(st.left)} 남음`}</span>
          <button className="txt danger" onClick={() => invoke('render_cancel')}>취소</button>
        </div>;
      })() : up ? (() => {
        const el = (Date.now() - up.at) / 1000, st = uploadStatus(up.step, el);
        return <div className="renderbar">
          <span className="spin" /><b>{st.label}</b>
          <progress value={st.frac} max={1} />
          <span className="time">{st.mb}{st.left != null && ` · 약 ${mmss(st.left)} 남음`}</span>
          <button className="txt danger" onClick={() => invoke('sync_cancel')}>취소</button>
        </div>;
      })() : report && (
        <div className="renderbar">
          <Icon d="M20 6 9 17l-5-5" /><code title={report.out}>{name(report.out)}</code>
          <button className="txt" onClick={() => invoke('open_out', { target: report.out, folder: false }).catch((e) => setError(String(e)))}>영상 열기</button>
          <button className="txt" onClick={() => invoke('open_out', { target: report.out, folder: true }).catch((e) => setError(String(e)))}>폴더 열기</button>
          <span className="gap" />
          {posted && posted !== 'busy' ? <button className="txt link" onClick={() => invoke('open_out', { target: posted.url, folder: false })}>{posted.url.slice(8)} · {PRIVACY[posted.privacy] ?? posted.privacy}{posted.already ? ' · 이미 올림' : ''}</button>
            : posted !== 'busy' && day && <button className="go" disabled={!!busy} onClick={() => postFinal(report.out)}>완성본 유튜브 올리기</button>}
        </div>
      )}
      <footer>
        <span className="total">{cuts.length ? `${cuts.length}컷 · ${fmt(total)}` : ''}</span>
        <SaveState {...autosave} />
        {busy && <span className="status">{busy}</span>}
        {report && (
          <span className="report">
            {fmt(report.duration)} / 계획 {fmt(report.expected)} · 디코드 {report.decode_ok ? '통과' : '오류'} · {report.lufs.toFixed(1)} LUFS · {report.true_peak.toFixed(1)} dBTP · 무음 {report.silences.length}곳{report.unexpected_silences ? ` (사진 밖 ${report.unexpected_silences})` : ''}{report.stabilized ? ` · 보정 ${report.stabilized}컷${report.gyroflow ? ` (자이로 ${report.gyroflow})` : ''}` : ''}
          </span>
        )}
        {note && <span className="resumed">{note.text}<button className="txt" onClick={() => { const at = note.sel; undo(); if (at >= 0) setSel(at); }}>되돌리기</button></span>}
        {error && <span className="err">{error}</span>}
        {beats && <span className="bpm" title={beats.regular ? '' : '박이 불규칙해 맞춤 꺼짐'}>{beats.bpm.toFixed(0)}{beats.manual ? '·수동' : ''}{beats.regular ? '' : ' !'}</span>}
        {bgm && <button className="txt" disabled={!!busy} onClick={() => { setTapping(false); setChoosingStart(true); }}>{bgmEnd == null ? `BGM 시작 ${fmt(bgmStart)}` : `BGM 끝 ${fmt(bgmEnd)}`}</button>}
        {bgm && <button className="icon" title="직접 박자 넣기" disabled={!!busy} onClick={() => { setChoosingStart(false); setTapping(true); }}><Icon d="M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM12 8v4l3 2" /></button>}
        <button className="icon" title="박자에 컷 맞추기" disabled={!!busy || !beats?.regular || !cuts.length} onClick={async () => edit(await snapped(cuts))}><Icon d="M3 12h4l3-8 4 16 3-8h4" /></button>
        <button className={'icon' + (bgm ? ' on' : '')} title={bgm ? `BGM: ${name(bgm)} (다시 누르면 해제)` : 'BGM 선택'} disabled={!!busy} onClick={async () => {
          if (bgm) return setBgm('');
          const f = await open({ filters: [{ name: '음악', extensions: ['mp3', 'wav', 'm4a', 'aac', 'flac', 'ogg'] }] });
          if (typeof f === 'string') { await setBgm(f); setChoosingStart(true); }
        }}><Icon d="M9 18V5l12-2v13M9 18a3 3 0 1 1-6 0 3 3 0 0 1 6 0zm12-2a3 3 0 1 1-6 0 3 3 0 0 1 6 0z" /></button>
        <label className="check" title="흔들린 컷만 보정합니다 (자이로가 있으면 Gyroflow, 없으면 vidstab)"><input type="checkbox" checked={stab} onChange={(e) => setStab(e.target.checked)} />손떨림</label>
        <label className="check"><input type="checkbox" checked={subs} onChange={(e) => setSubs(e.target.checked)} />자막</label>
        <button className={'txt preview' + (previewing ? ' on' : '')} disabled={!cuts.length} onClick={() => { if (!previewing) setSel(0); setPreviewing(!previewing); }}><Icon d={PLAY} />전체 미리보기</button>
      </footer>
      </>}
      {menu && (
        // placed at the pointer, then pulled back inside the window if it would spill over an edge
        <div className="menu" role="menu" style={{ left: menu.x, top: menu.y }} onPointerDown={(e) => e.stopPropagation()} onContextMenu={(e) => e.preventDefault()}
          ref={(el) => { if (el) { const r = el.getBoundingClientRect(); el.style.left = `${Math.max(4, Math.min(menu.x, innerWidth - r.width - 4))}px`; el.style.top = `${Math.max(4, Math.min(menu.y, innerHeight - r.height - 4))}px`; } }}>
          {menu.kind === 'cut' && <>
            <button role="menuitem" disabled={menu.i! < 1} onClick={() => { move(-1, menu.i); setMenu(null); }}><Icon d="m15 18-6-6 6-6" />앞으로</button>
            <button role="menuitem" disabled={menu.i! >= cuts.length - 1} onClick={() => { move(1, menu.i); setMenu(null); }}><Icon d="m9 18 6-6-6-6" />뒤로</button>
            <button role="menuitem" onClick={() => { pin(menu.i!); setMenu(null); }}><Icon d={ICONS.pin} />{cuts[menu.i!]?.pinned ? '고정 해제' : '고정'}</button>
            <button role="menuitem" disabled={!!busy || !engines.length} title={engines.length ? '' : '로그인된 Claude·Codex·Antigravity가 필요합니다'} onClick={() => { setPanel({ kind: 'redo', from: menu.i!, to: menu.i! }); setMenu(null); }}><Icon d={ICONS.redo} />구간만 다시 편집</button>
            <hr />
            <button role="menuitem" className="danger" onClick={() => { remove(menu.i); setMenu(null); }}><Icon d="M3 6h18M8 6V4h8v2M6 6l1 14h10l1-14" />삭제<kbd>Del</kbd></button>
          </>}
          {menu.kind === 'load' && <>
            <button role="menuitem" onClick={() => { setMenu(null); void pickFolder(); }}><Icon d={FOLDER} />다른 폴더 열기</button>
            <button role="menuitem" disabled={!folder} onClick={() => { setMenu(null); void load(folder, true); }}><Icon d="M21 12a9 9 0 1 1-3-6.7M21 3v6h-6" />처음부터 다시 분석</button>
          </>}
          {menu.kind === 'out' && <>
            <div className="rlist">
              <h3>렌더 기록</h3>
              {renders.some((r) => r.folder) ? renders.filter((r) => r.folder).map(renderRow) : <p className="none">아직 렌더 없음</p>}
              {renders.some((r) => !r.folder) && <><h3>이전 렌더</h3>{renders.filter((r) => !r.folder).map(renderRow)}</>}
            </div>
            <hr />
            <button role="menuitem" onClick={() => { setMenu(null); void runSync('photos'); }}>구글포토 올리기</button>
            <hr />
            <button role="menuitem" className="danger" onClick={() => { setMenu(null); void runSync('cleanup'); }}>원본 지우기</button>
          </>}
          {menu.kind === 'more' && <>
            <button role="menuitem" onClick={() => { setMenu(null); setTasteOpen((o) => !o); }}><Icon d="M20.8 4.6a5.5 5.5 0 0 0-7.8 0L12 5.7l-1-1.1a5.5 5.5 0 0 0-7.8 7.8l1 1.1L12 21.3l7.8-7.8 1-1.1a5.5 5.5 0 0 0 0-7.8z" />취향 학습</button>
            <button role="menuitem" disabled={!cuts.length} onClick={() => { setMenu(null); void exportEdit(); }}><Icon d="M12 3v12m0 0-4-4m4 4 4-4M5 21h14" />편집안 내보내기</button>
            <button role="menuitem" disabled={!cuts.length} onClick={() => { setMenu(null); void importEdit(); }}><Icon d="M12 15V3m0 0L8 7m4-4 4 4M5 21h14" />편집안 불러오기</button>
          </>}
          {menu.kind === 'project' && <button role="menuitem" onClick={() => { const f = menu.folder!; setMenu(null); invoke('forget_project', { folder: f }).then(() => setProjects((l) => l.filter((p) => p.folder !== f))).catch((e) => setError(String(e))); }}><Icon d="M6 6l12 12M18 6 6 18" />목록에서 빼기</button>}
        </div>
      )}
      {plans && <ChoicesPanel plans={plans} excluded={unused(excluded, cuts).filter(p => p.excluded)} close={() => setPlans(null)}
        choose={list => { replace(keepPinned(cutsRef.current, list), '편집안 선택'); setSel(0); setPlans(null); setNote({ text: '편집안 적용됨', sel: -1 }); }}
        restore={photo => {
          const i = cuts.findIndex(c => c.taken_at > photo.taken_at);
          setPlans(null); void addSource(photo, i < 0 ? cuts.length : i);
        }} />}
      {!home && !batch && redoRange && panel?.kind === 'redo' && <RedoPanel range={redoRange} count={cuts.length} engines={engines} engine={engine} busy={!!busy}
        setRange={(r) => setPanel({ kind: 'redo', ...r })} start={(e, q) => redoCuts(Array.from({ length: redoRange.to - redoRange.from + 1 }, (_, k) => redoRange.from + k), e, q)} close={() => setPanel(null)} />}
      {!home && !batch && panel?.kind === 'bin' && <SourceBin list={unused(excluded, cuts)} loading={binBusy} adding={adding} add={(c, slot) => { if (!busy) void addSource(c, slot); }} close={() => setPanel(null)} />}
      {!home && !batch && panel?.kind === 'versions' && <VersionsPanel list={versions} busy={!!busy} restore={restoreVersion} close={() => setPanel(null)} />}
      {!home && !batch && panel?.kind === 'check' && <CheckPanel found={panel.found} cuts={cuts} busy={!!busy} jump={jump} render={() => checkedRender(!panel.found.some((p) => p.kind === 'missing'))} close={() => setPanel(null)} />}
      {tasteOpen && taste && <TastePanel t={taste} run={runTaste} onClose={() => setTasteOpen(false)} />}
      {choosingStart && bgm && <BgmStartPanel music={bgm} start={bgmStart} end={bgmEnd} total={total} onClose={() => setChoosingStart(false)} onApply={(start, end) => { setBgmStart(start); setBgmEnd(end); setChoosingStart(false); }} />}
      {tapping && bgm && <TapPanel music={bgm} start={musicStart(bgmStart, bgmEnd, total, beats?.length ?? 0)} onDone={(b) => { setBeats(b); setTapping(false); }} onClose={() => setTapping(false)} />}
    </div>
  );
}

createRoot(document.getElementById('root')!).render(<StrictMode><App /></StrictMode>);
