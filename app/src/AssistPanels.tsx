// Small panels around the edit: save state, pin button, partial AI re-edit, source pool, versions, check before a render.
import { useEffect, useRef, useState } from 'react';
import { convertFileSrc, invoke } from '@tauri-apps/api/core';
import type { Cut } from './main';
import type { Problem, Version } from './assist';
import { dropAt } from './preview';
import './assist.css';

const file = (p: string) => p.split(/[\\/]/).pop();
const clock = (s: number) => `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, '0')}`;
const when = (ms: number) => { const d = new Date(ms); return `${d.getMonth() + 1}/${d.getDate()} ${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`; };
const X = 'M6 6l12 12M18 6 6 18';
const PIN = 'M9 3h6l-1 7 4 4H6l4-4zM12 14v7';
const PATHS = { missing: 'M4 4l16 16M20 4 4 20', silent: 'M11 5 6 9H3v6h3l5 4zM16 9l5 6M21 9l-5 6', subtitle: 'M3 5h18v14H3zM7 15h5M15 15h2' };
export function Glyph({ d }: { d: string }) {
  return <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d={d} /></svg>;
}
export const ICONS = { pin: PIN, bin: 'M3 7h18v13H3zM3 7l3-4h12l3 4M9 12h6', history: 'M3 12a9 9 0 1 0 3-6.7M3 3v6h6M12 8v4l3 2', redo: 'M12 3l2 5 5 2-5 2-2 5-2-5-5-2 5-2zM19 16l1 2 2 1-2 1-1 2-1-2-2-1 2-1z' };

// ---- autosave ----
// Saves `json()` a second after the last change of `deps`. The state is the real result: 'saving' from the first unsaved
// change, 'saved' only when the newest content was written. flush() saves now and throws when it fails.
export function useAutosave(on: boolean, json: () => string, deps: unknown[]) {
  const [state, setState] = useState<'' | 'saving' | 'saved' | 'failed'>('');
  const [why, setWhy] = useState('');
  const latest = useRef(json), turn = useRef(0), timer = useRef(0), dirty = useRef(false);
  latest.current = json;
  const flush = async () => {
    clearTimeout(timer.current);
    if (!dirty.current) return;
    const mine = ++turn.current;
    setState('saving');
    try {
      await invoke('save_session', { json: latest.current() });
      if (mine === turn.current) { dirty.current = false; setState('saved'); }
    } catch (e) {
      if (mine === turn.current) { setState('failed'); setWhy(String(e)); }
      throw e;
    }
  };
  useEffect(() => {
    turn.current++; // a save still running is of older content
    dirty.current = on;
    setState(on ? 'saving' : '');
    if (!on) return;
    timer.current = window.setTimeout(() => { flush().catch(() => {}); }, 1000);
    return () => clearTimeout(timer.current);
  }, deps);
  return { state, why, flush };
}
export function SaveState({ state, why, flush }: ReturnType<typeof useAutosave>) {
  if (!state) return null;
  return <span className={'savestate ' + state} role="status" title={state === 'failed' ? why : undefined}>
    {state === 'saving' ? '저장 중' : state === 'saved' ? <><Glyph d="M20 6 9 17l-5-5" />저장됨</> : <>저장 실패<button className="txt" onClick={() => flush().catch(() => {})}>다시 시도</button></>}
  </span>;
}

// ---- pin ----
export function PinButton({ on, toggle }: { on?: boolean; toggle: () => void }) {
  return <button className={'pin' + (on ? ' on' : '')} title={on ? '고정 해제' : '고정 (AI가 바꾸지 않음)'} aria-label="고정" aria-pressed={!!on}
    onPointerDown={(e) => e.stopPropagation()} onClick={(e) => { e.stopPropagation(); toggle(); }}><Glyph d={PIN} /></button>;
}

function Panel({ title, close, children }: { title: string; close: () => void; children: React.ReactNode }) {
  return <section className="assist" aria-label={title}>
    <div className="row"><b>{title}</b><button className="icon" title="닫기" onClick={close}><Glyph d={X} /></button></div>
    {children}
  </section>;
}

// ---- partial re-edit ----
export type Range = { from: number; to: number };
export function RedoPanel({ range, count, engines, engine, busy, setRange, start, close }: {
  range: Range; count: number; engines: [string, string, string[]][]; engine: string; busy: boolean;
  setRange: (r: Range) => void; start: (engine: string, request: string) => void; close: () => void;
}) {
  const [pick, setPick] = useState(engine || engines[0]?.[0] || '');
  const [request, setRequest] = useState('');
  const cuts = Array.from({ length: count }, (_, i) => <option key={i} value={i}>{i + 1}번</option>);
  return <Panel title="구간만 다시 편집" close={close}>
    <div className="row">
      <select aria-label="시작 컷" value={range.from} disabled={busy} onChange={(e) => setRange({ from: +e.target.value, to: Math.max(+e.target.value, range.to) })}>{cuts}</select>–
      <select aria-label="끝 컷" value={range.to} disabled={busy} onChange={(e) => setRange({ from: Math.min(+e.target.value, range.from), to: +e.target.value })}>{cuts}</select>
      <select aria-label="AI" value={pick} disabled={busy} onChange={(e) => setPick(e.target.value)}>{engines.map(([id, label]) => <option key={id} value={id}>{label}</option>)}</select>
    </div>
    <div className="row">
      <input autoFocus aria-label="요청" value={request} disabled={busy} placeholder="요청 (예: 더 짧고 신나게)" spellCheck={false} onChange={(e) => setRequest(e.target.value)} onKeyDown={(e) => { if (e.key === 'Enter' && !busy && pick) start(pick, request); }} />
      <button className="go" disabled={busy || !pick} title={pick ? '' : '로그인된 Claude·Codex·Antigravity가 필요합니다'} onClick={() => start(pick, request)}>편집</button>
    </div>
  </Panel>;
}

// ---- sources not on the timeline ----
// Drag one onto the timeline, or click it to add it after the selected cut. `adding` = the source being analyzed.
export function SourceBin({ list, loading, adding, add, close }: { list: Cut[]; loading: boolean; adding: string; add: (c: Cut, slot?: number) => void; close: () => void }) {
  const press = useRef<{ c: Cut; x: number; y: number; moved: boolean } | null>(null);
  const [drag, setDrag] = useState<{ c: Cut; x: number; y: number; line: { slot: number; left: number; top: number; height: number } | null } | null>(null);
  const aim = (x: number, y: number) => {
    const strip = document.querySelector('.strip'), r = strip?.getBoundingClientRect();
    if (!strip || !r || x < r.left || x > r.right || y < r.top || y > r.bottom) return null;
    const all = [...strip.querySelectorAll('.cut')].map((e) => e.getBoundingClientRect());
    if (!all.length) return { slot: 0, left: r.left + 8, top: r.top + 12, height: 80 };
    const [k, after] = dropAt(all, x, y);
    return { slot: k + (after ? 1 : 0), left: after ? all[k].right + 2 : all[k].left - 8, top: all[k].top, height: all[k].height };
  };
  const last = useRef(drag);
  last.current = drag;
  useEffect(() => {
    const move = (e: PointerEvent) => {
      const p = press.current;
      if (!p || (!p.moved && Math.hypot(e.clientX - p.x, e.clientY - p.y) < 6)) return;
      p.moved = true;
      const r = document.querySelector('.strip')?.getBoundingClientRect();
      // near the timeline's top or bottom edge it scrolls along
      if (r && e.clientX >= r.left && e.clientX <= r.right) document.querySelector('.strip')!.scrollTop += e.clientY < r.top + 40 ? -12 : e.clientY > r.bottom - 40 ? 12 : 0;
      setDrag({ c: p.c, x: e.clientX, y: e.clientY, line: aim(e.clientX, e.clientY) });
    };
    const end = (drop: boolean) => {
      const p = press.current, d = last.current;
      if (drop && p?.moved && d?.line) add(p.c, d.line.slot);
      setDrag(null);
      // the click that follows a drag is not an add
      setTimeout(() => { press.current = null; });
    };
    const up = () => end(true), cancel = () => end(false), esc = (e: KeyboardEvent) => { if (e.key === 'Escape' && press.current) cancel(); };
    window.addEventListener('pointermove', move); window.addEventListener('pointerup', up); window.addEventListener('pointercancel', cancel); window.addEventListener('blur', cancel); window.addEventListener('keydown', esc);
    return () => { window.removeEventListener('pointermove', move); window.removeEventListener('pointerup', up); window.removeEventListener('pointercancel', cancel); window.removeEventListener('blur', cancel); window.removeEventListener('keydown', esc); };
  });
  return <Panel title="원본 보관함" close={close}>
    {loading ? <p className="none">읽는 중</p> : !list.length && <p className="none">모두 타임라인에 있음</p>}
    <div className="bin">{list.map((c) => <button key={c.path} className={adding === c.path ? 'adding' : ''} disabled={!!adding} title={`${file(c.path)} · 끌어다 놓거나 눌러서 추가`}
      onPointerDown={(e) => { if (e.button === 0) press.current = { c, x: e.clientX, y: e.clientY, moved: false }; }}
      onClick={() => { if (!press.current?.moved) add(c); }}>
      <Thumb c={c} /><span>{adding === c.path ? '분석 중' : c.kind === 'video' ? clock(c.duration) : c.taken_at.slice(11, 16)}</span>
    </button>)}</div>
    {drag && <div className="binghost" style={{ left: drag.x + 12, top: drag.y + 12 }}><Thumb c={drag.c} /></div>}
    {drag?.line && <i className="bindrop" style={{ left: drag.line.left, top: drag.line.top, height: drag.line.height }} />}
  </Panel>;
}
const Thumb = ({ c }: { c: Cut }) => c.kind === 'photo' ? <img src={convertFileSrc(c.path)} loading="lazy" draggable={false} alt="" />
  : c.analysis ? <video src={convertFileSrc(c.analysis.proxy) + `#t=${c.start}`} preload="metadata" muted /> : <i className="noart"><Glyph d="M7 4l13 8-13 8z" /></i>;

// ---- versions ----
export function VersionsPanel({ list, busy, restore, close }: { list: Version[] | null; busy: boolean; restore: (v: Version) => void; close: () => void }) {
  return <Panel title="이전 편집" close={close}>
    {!list?.length && <p className="none">{list ? '아직 없음' : '읽는 중'}</p>}
    <div className="list">{[...(list ?? [])].reverse().map((v) => <button key={v.at} disabled={busy} title="이 편집으로 돌아가기" onClick={() => restore(v)}>
      <span>{when(v.at)}</span><b>{v.kind} 전</b><em>{v.cuts.length}컷 · {clock(v.cuts.reduce((t, c) => t + c.end - c.start, 0))}</em>
    </button>)}</div>
  </Panel>;
}

// ---- check before a render ----
export function CheckPanel({ found, cuts, busy, jump, render, close }: { found: Problem[]; cuts: Cut[]; busy: boolean; jump: (i: number) => void; render: () => void; close: () => void }) {
  const rows = found.map((p) => ({ ...p, i: cuts.findIndex((c) => c.id === p.id) })).filter((p) => !p.id || p.i >= 0); // a cut deleted since is no problem any more
  const stop = rows.some((p) => p.kind === 'missing');
  return <Panel title="렌더 전 점검" close={close}>
    <div className="list">{rows.map((p, k) => <button key={k} className={p.kind} disabled={p.i < 0} onClick={() => jump(p.i)}>
      <Glyph d={PATHS[p.kind]} />{p.i >= 0 && <b>{p.i + 1}번</b>}<span>{p.text}</span>
    </button>)}</div>
    <button className="go" disabled={busy} onClick={render}>{stop ? '다시 점검' : rows.length ? '그대로 렌더' : '렌더'}</button>
  </Panel>;
}
