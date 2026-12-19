import { useEffect, useLayoutEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import { invoke, convertFileSrc } from '@tauri-apps/api/core';
import type { Cut } from './main';
import type { Peek } from './Inspector';
import { CutActions, type CutAction } from './CutActions';
import { Splitter, useSizes } from './Splitter';
import { musicStart, starts, locate, musicAt, talkSpans, bgmGain, subtitleAt, trimAt, dragEdge, follow, artSlice, tiles, zoomAt, keepInView } from './preview';
import { resize } from './multi';
import { CLOSE, Icon, LOOP, NEXT, PAUSE, PLAY, PREV, TRASH, clock } from './ui';
import './workspace.css';

// most zoom of the timeline: this many px per second
const PX_PER_SEC = 80;
// analysis::THUMBS, the source strip's frame count
const THUMBS = 14;

// a source's 14-frame strip and waveform (or the denser `frames` strip)
export type Art = { strip: string; img: string; n: number; ar: number; wave: string };

// The edit screen: cut grid, player and the playing cut's controls (inspector) on top, the whole timeline along the bottom.
// Every cut plays in order. Video cuts alternate between two <video> slots, so the next one is already
// loaded and parked on its start when the cut changes; photos run on the wall clock with the render's blur + zoom.
// Editing goes on while it plays: any edit keeps the frame on screen (follow). `picked` = the multi-selection (cut ids).
export function Workspace({ cuts, sel, picked, keys, grid, inspector, quick, gone, onCut, onEdit, onPick, onUnpick, onMove, onRemove, extra, onMenu, subs, bgm, bgmStart, bgmEnd }: {
  cuts: Cut[]; sel: number; picked: string[]; keys: boolean; grid: ReactNode;
  inspector: (p: { pos: number; peek: Peek | null; art?: Art; hold: () => void; onPeek: (p: Peek | null) => void }) => ReactNode;
  quick: (i: number) => CutAction[]; gone: Set<string>; onCut: (i: number) => void; onEdit: (next: Cut[], key?: string) => void;
  onPick: (i: number, e: React.PointerEvent) => void; onUnpick: () => void; onMove: (d: -1 | 1) => void; onRemove: () => void; extra?: ReactNode;
  onMenu: (e: React.MouseEvent, i: number) => void; subs: boolean; bgm: string; bgmStart: number; bgmEnd: number | null;
}) {
  const [sizes, setSize] = useSizes();
  const root = useRef<HTMLElement>(null), panel = useRef<HTMLElement>(null), bottom = useRef<HTMLElement>(null);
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
  // set when the time was moved from outside the clock; the clock waits until the players have been sent there
  const stale = useRef(false);
  if (prevCuts.current !== cuts) { tRef.current = follow(prevCuts.current, cuts, tRef.current); prevCuts.current = cuts; stale.current = true; }
  const t = tRef.current;
  const [playing, setPlaying] = useState(false);
  const [nonce, setNonce] = useState(0);
  const [i, off] = locate(durs, Math.min(t, total));
  const c = cuts[i];
  // each slot holds the first video cut from here on that belongs to it: the current one and the next one
  const holds = [0, 1].map((s) => cuts.findIndex((_, k) => k >= i && slotOf[k] === s));
  const jump = (to: number) => { tRef.current = Math.max(0, Math.min(to, total)); stale.current = true; setPeek(null); setT(tRef.current); setNonce((n) => n + 1); };
  // looping one cut: by the button, or while one of its handles is dragged (so the cut under the pointer never changes)
  const [loop, setLoop] = useState(false);
  const held = useRef(false);
  const looping = useRef(false);
  looping.current = loop;
  const hold = () => { held.current = true; window.addEventListener('pointerup', () => { held.current = false; }, { once: true }); };
  const [peek, setPeek] = useState<Peek | null>(null);
  const peekEl = useRef<HTMLVideoElement>(null);
  const [peekPos, setPeekPos] = useState(0);
  const peeking = peek && c?.analysis ? peek : null;
  const pos = peeking ? peekPos : (c?.start ?? 0) + off;
  const run = playing && !peeking && cuts.length > 0;
  useEffect(() => { setPeek(null); }, [c?.id]);
  useEffect(() => {
    const el = peekEl.current;
    if (!peeking || !el) return;
    el.currentTime = peeking.start; setPeekPos(peeking.start);
    el.play().catch(() => {});
  }, [peeking]);
  const toggle = () => {
    const el = peekEl.current;
    if (peeking && el) { el.paused ? void el.play().catch(() => {}) : el.pause(); return; }
    if (!playing && t >= total) jump(0);
    setPlaying(!playing);
  };
  // the selected cut and the playing one are the same: a newly selected cut moves the time, otherwise the time moves the selection
  const seen = useRef(sel);
  useEffect(() => {
    if (sel !== seen.current) { seen.current = sel; if (sel !== i && sel < cuts.length) jump(at[sel]); }
    else if (i !== sel && cuts.length) { seen.current = i; onCut(i); }
  }, [i, sel, cuts]);
  // park/seek/play the slots and the BGM whenever the cut, play state or position jumps
  useEffect(() => {
    stale.current = false;
    [0, 1].forEach((s) => {
      const el = slots[s].current, k = holds[s];
      if (!el) return;
      if (k < 0 || !cuts[k].analysis) { el.pause(); return; } // no cut left for it: its last one must not play on, unseen but heard
      const want = cuts[k].start + (k === i ? off : 0);
      if (Math.abs(el.currentTime - want) > 0.05) el.currentTime = want;
      if (k === i && run) el.play().catch(() => {}); else el.pause();
    });
    const a = audio.current;
    if (a && len) {
      const want = musicAt(tRef.current, ms, len);
      if (Math.abs(a.currentTime - want) > 0.1) a.currentTime = want;
      a.volume = bgmGain(talk, tRef.current, total);
      if (run) a.play().catch(() => {}); else a.pause();
    }
  }, [i, holds[0], holds[1], run, nonce, len, ms, cuts]);
  // the clock: a playing video cut drives the time (so a stall waits), anything else runs on the wall clock
  useEffect(() => {
    if (!run) return;
    let last = performance.now(), id = 0;
    const step = (now: number) => {
      const dt = (now - last) / 1000;
      last = now;
      if (stale.current) { id = requestAnimationFrame(step); return; }
      const [k] = locate(durs, tRef.current);
      const c = cuts[k], el = c?.kind === 'video' && c.analysis ? slots[slotOf[k]].current : null;
      let nt = tRef.current;
      if (!el || el.error) nt += dt; // a proxy that cannot play must not hold up the rest
      else if (el.ended) nt = at[k + 1];
      else if (!el.paused && !el.seeking && el.readyState >= 2) nt = Math.max(nt, at[k] + el.currentTime - c.start);
      nt = Math.min(nt, at[k + 1]);
      if (nt >= at[k + 1] && (looping.current || held.current)) { nt = at[k]; if (el) el.currentTime = c.start; }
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
  }, [run, cuts, len, ms]);
  // Q: the play position becomes the cut's start, W: its end (by key position, so a Korean layout works too)
  const live = useRef({ cuts, i, pos, keys });
  live.current = { cuts, i, pos, keys };
  useEffect(() => {
    const k = (e: KeyboardEvent) => {
      if (!live.current.keys) return;
      if (e.key === 'Escape') setPeek(null);
      if ((e.code !== 'KeyQ' && e.code !== 'KeyW') || e.ctrlKey || e.metaKey || e.altKey || (e.target as HTMLElement).closest('input:not([type=range]), textarea, select')) return;
      const { cuts, i, pos } = live.current, span = cuts[i] && trimAt(cuts[i], pos - cuts[i].start, e.code === 'KeyQ' ? 'in' : 'out');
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
  // the cut under the pointer (its quick buttons show), -1 = none
  const [hover, setHover] = useState(-1);
  const cutAt = (e: React.MouseEvent<HTMLDivElement>) => { const r = e.currentTarget.getBoundingClientRect(); return locate(durs, ((e.clientX - r.left) / r.width) * total)[0]; };
  const barDown = (e: React.PointerEvent<HTMLDivElement>) => {
    if (e.button || !cuts.length) return;
    if (e.ctrlKey || e.metaKey || e.shiftKey) return onPick(cutAt(e), e);
    e.currentTarget.setPointerCapture(e.pointerId);
    const b = edgeAt(e);
    if (b < 0) return scrub(e);
    setEdge(b);
    grab.current = { b, x: e.clientX, w: e.currentTarget.getBoundingClientRect().width, total, base: cuts, key: `edge${Date.now()}` };
  };
  const barMove = (e: React.PointerEvent<HTMLDivElement>) => {
    const g = grab.current;
    if (g && e.buttons) { const [n, d] = dragEdge(g.base, g.b, ((e.clientX - g.x) / g.w) * g.total); if (d) onEdit(n, g.key); }
    else if (e.buttons & 1 && e.currentTarget.hasPointerCapture(e.pointerId)) scrub(e);
    else if (!g) { setEdge(edgeAt(e)); setHover(cuts.length ? cutAt(e) : -1); }
  };
  const pct = (x: number) => `${(x / (total || 1)) * 100}%`;
  // zoom: Ctrl+wheel at the pointer or −/+ at the play head; the bar scrolls sideways and follows the head
  const view = useRef<HTMLDivElement>(null);
  const [zoom, setZoom] = useState(1);
  const zoomRef = useRef(1);
  zoomRef.current = zoom;
  const [[vw, vh], setView] = useState([0, 0]);
  const fh = Math.max(24, Math.round((vh * 2) / 3)); // a cell's frame row; its waveform takes the rest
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
    const ro = new ResizeObserver(() => setView([el.clientWidth, el.clientHeight]));
    ro.observe(el);
    return () => { el.removeEventListener('wheel', wheel); ro.disconnect(); };
  }, []);
  // each video cut's cell: frames at their own aspect, left to right from the cut's start (the last one cropped), over its waveform.
  // Frames come from the editor track's 14-frame strip; once zoomed in so far that strip would repeat a frame, a denser one
  // (`frames`, ~2 a second, made once per video and cached) replaces it. One request at a time.
  const [arts, setArts] = useState<Record<string, Art>>({});
  const asked = useRef(new Set<string>());
  const chain = useRef(Promise.resolve());
  const load = (cmd: 'strip' | 'frames', p: string, duration: number) => {
    if (asked.current.has(cmd + p)) return;
    asked.current.add(cmd + p);
    chain.current = chain.current.then(async () => {
      const [img, x] = await invoke<[string, string | number]>(cmd, { proxy: p, duration });
      const n = cmd === 'strip' ? THUMBS : (x as number), el = new Image();
      if (img) { el.src = convertFileSrc(img); await el.decode(); }
      setArts((m) => (img ? { ...m, [p]: { strip: cmd === 'strip' ? img : m[p].strip, img, n, ar: el.naturalWidth / n / el.naturalHeight, wave: cmd === 'strip' ? (x as string) : m[p].wave } } : cmd === 'strip' ? { ...m, [p]: { strip: img, img, n: 0, ar: 0, wave: x as string } } : m));
    }).catch(() => {});
  };
  useEffect(() => { cuts.forEach((c) => c.analysis && load('strip', c.analysis.proxy, c.duration)); }, [cuts]);
  useEffect(() => {
    cuts.forEach((c) => { const a = c.analysis && arts[c.analysis.proxy]; if (a?.n && (pps * c.duration) / a.n > 1.5 * fh * a.ar) load('frames', c.analysis!.proxy, c.duration); });
  }, [arts, pps, fh]);
  const cells = useMemo(() => cuts.map((c, k) => {
    const css: React.CSSProperties = { left: pct(at[k]), width: pct(durs[k]) };
    if (c.kind === 'photo') return <i key={c.id} className="cell" style={gone.has(c.path) ? css : { ...css, backgroundImage: `url("${convertFileSrc(c.path)}")`, backgroundSize: `auto ${fh}px`, backgroundRepeat: 'repeat-x' }} />;
    const a = c.analysis && arts[c.analysis.proxy], tw = fh * (a?.ar || 16 / 9);
    const wave = a?.wave ? artSlice(c.start, c.end, c.duration) : null;
    const src = a?.img && `url("${convertFileSrc(a.img)}")`;
    return (
      <i key={c.id} className="cell" style={css}>
        {src && tiles(c.start, c.duration, a.n, durs[k] * pps, tw, pps).map((f, j) => <span key={j} style={{ width: tw, backgroundImage: src, backgroundSize: `${a.n * tw}px ${fh}px`, backgroundPosition: `${-f * tw}px 0` }} />)}
        {wave && <b className="wv" style={{ height: vh - fh, backgroundImage: `url("${convertFileSrc(a!.wave)}")`, backgroundSize: `${wave.size} 100%`, backgroundPosition: `${wave.pos} 0` }} />}
      </i>
    );
  }), [cuts, arts, at, pps, vh, gone]);
  useEffect(() => {
    const el = view.current;
    if (!el || zoom === 1) return;
    const s = keepInView((t / (total || 1)) * el.scrollWidth, el.scrollLeft, el.clientWidth);
    if (s !== el.scrollLeft) el.scrollLeft = s;
  }, [t]);
  const p = durs[i] ? off / durs[i] : 0;
  const shown = (x: Cut) => (x.kind === 'video' ? !!x.analysis : !gone.has(x.path)); // a video plays from its proxy, with or without the original
  const kb = 1 + (0.05 / 3) * (i % 2 === 0 ? p : 1 - p); // render.rs PHOTO_ZOOM: even cuts zoom in, odd out
  const next = cuts[i + 1];
  const sub = subs && c ? subtitleAt(c, off) : '';
  const on = new Set(picked), chosen = cuts.filter((x) => on.has(x.id));
  const same = chosen.every((x) => Math.abs(x.end - x.start - (chosen[0].end - chosen[0].start)) < 0.05);
  const stretch = (want: (len: number) => number) => { const n = resize(cuts, picked, want); if (n !== cuts) onEdit(n); };
  const commit = (e: { currentTarget: HTMLInputElement }) => { const v = e.currentTarget.valueAsNumber; if (Number.isFinite(v)) stretch(() => v); };
  const quickAt = edge < 0 && !grab.current && hover >= 0 && cuts[hover] && durs[hover] * pps >= 84 ? hover : -1;
  return <>
    <main ref={root} style={{ '--grid': `${sizes.grid}px`, '--stage': `${sizes.stage}%` } as React.CSSProperties}>
      {grid}
      <Splitter axis="x" label="목록 너비" size={() => root.current!.firstElementChild!.getBoundingClientRect().width} onSize={(v) => setSize('grid', v)} onReset={() => setSize('grid')} />
      <section className="panel" ref={panel}>
        {!cuts.length ? <p className="empty">컷 없음</p> : <>
          <div className="screen">
            <div className="stage pv" onContextMenu={(e) => { e.preventDefault(); onMenu(e, i); }}>
              {[0, 1].map((s) => {
                const k = holds[s], a = k >= 0 ? cuts[k].analysis : undefined;
                return <video key={s} ref={slots[s]} src={a ? convertFileSrc(a.proxy) : undefined} preload="auto" className={k === i ? 'on' : ''} />;
              })}
              {c?.kind === 'photo' && shown(c) && <div className="photo" style={{ transform: `scale(${kb})` }}><img className="blur" src={convertFileSrc(c.path)} alt="" /><img src={convertFileSrc(c.path)} alt="" /></div>}
              {c && !shown(c) && <span className="wait">{gone.has(c.path) ? '원본 없음' : '분석 중'}</span>}
              {next?.kind === 'photo' && shown(next) && <img hidden src={convertFileSrc(next.path)} alt="" />}
              {sub && !peeking && <p className="pv-sub">{sub}</p>}
              {peeking && <>
                <video className="peek" ref={peekEl} src={convertFileSrc(c.analysis!.proxy)} preload="auto" onTimeUpdate={(e) => {
                  const v = e.currentTarget;
                  if (peeking.end != null && v.currentTime >= peeking.end) v.currentTime = peeking.start;
                  setPeekPos(v.currentTime);
                }} />
                <button className="peekoff" title="컷으로 돌아가기 (Esc)" onClick={() => setPeek(null)}>원본<Icon d={CLOSE} /></button>
              </>}
            </div>
          </div>
          <Splitter axis="y" label="미리보기 크기" size={() => panel.current!.firstElementChild!.getBoundingClientRect().height} onSize={(v) => setSize('stage', (v / panel.current!.clientHeight) * 100)} onReset={() => setSize('stage')} />
          <div className="inspect">{inspector({ pos, peek: peeking, art: c?.analysis && arts[c.analysis.proxy], hold, onPeek: setPeek })}</div>
        </>}
      </section>
    </main>
    {bgm && <audio ref={audio} src={convertFileSrc(bgm)} loop preload="auto" onLoadedMetadata={(e) => setLen(e.currentTarget.duration || 0)} />}
    <section className="timeline" ref={bottom} style={{ '--tl': `${sizes.tl}px` } as React.CSSProperties}>
      <Splitter axis="y" sign={-1} label="타임라인 높이" size={() => bottom.current!.getBoundingClientRect().height} onSize={(v) => setSize('tl', v)} onReset={() => setSize('tl')} />
      <div className="pvbar">
        <button className="icon" title={(peeking ? '원본 ' : '') + (run ? '일시정지 (Space)' : '재생 (Space)')} disabled={!cuts.length} onClick={toggle}><Icon d={run ? PAUSE : PLAY} /></button>
        <button className={'icon' + (loop ? ' on' : '')} title="이 컷만 반복" aria-pressed={loop} disabled={!cuts.length} onClick={() => setLoop(!loop)}><Icon d={LOOP} /></button>
        <span className="clock">{clock(t)} / {clock(total)}</span>
        {chosen.length > 0 && <span className="picks" role="group" aria-label="선택한 컷">
          <b>{chosen.length}개 선택</b>
          <button className="icon" title="앞으로" onClick={() => onMove(-1)}><Icon d={PREV} /></button>
          <button className="icon" title="뒤로" onClick={() => onMove(1)}><Icon d={NEXT} /></button>
          <span className="lens" title="선택한 컷의 길이 (원본이 짧으면 가능한 만큼)">
            <button className="icon" title="0.5초씩 짧게" onClick={() => stretch((l) => l - 0.5)}><Icon d="M5 12h14" /></button>
            <input key={picked.join() + chosen.map((x) => x.end - x.start).join()} type="number" aria-label="길이(초)" min={0.5} max={60} step={0.5} placeholder="길이" defaultValue={same ? +(chosen[0].end - chosen[0].start).toFixed(1) : undefined}
              onKeyDown={(e) => { if (e.key === 'Enter') e.currentTarget.blur(); }} onBlur={(e) => { if (e.currentTarget.value !== e.currentTarget.defaultValue) commit(e); }} />초
            <button className="icon" title="0.5초씩 길게" onClick={() => stretch((l) => l + 0.5)}><Icon d="M12 5v14M5 12h14" /></button>
          </span>
          {extra}
          <button className="icon danger" title="선택한 컷 삭제 (Del)" onClick={onRemove}><Icon d={TRASH} /></button>
          <button className="icon" title="선택 해제 (Esc)" onClick={onUnpick}><Icon d={CLOSE} /></button>
        </span>}
        <span className="zoom">
          <button className="icon" title="축소 (Ctrl+휠)" disabled={zoom <= 1} onClick={() => zoomTo(zoom / 2)}><Icon d="M5 12h14" /></button>
          <button className="icon" title="확대 (Ctrl+휠)" disabled={!cuts.length} onClick={() => zoomTo(zoom * 2)}><Icon d="M12 5v14M5 12h14" /></button>
        </span>
      </div>
      <div className="tlw" ref={view}>
        <div className={'tl' + (edge >= 0 || grab.current ? ' edge' : '')} style={{ width: `${zoom * 100}%`, '--fh': `${fh}px` } as React.CSSProperties} onPointerDown={barDown} onPointerMove={barMove}
          onPointerUp={(e) => { grab.current = null; setEdge(edgeAt(e)); }} onPointerCancel={() => { grab.current = null; setEdge(-1); }} onPointerLeave={() => { setEdge(-1); setHover(-1); }}
          onContextMenu={(e) => { e.preventDefault(); if (cuts.length) onMenu(e, cutAt(e)); }}>
          {cells}
          {cuts.map((x, k) => gone.has(x.path) && <i key={x.id} className="lost" style={{ left: pct(at[k]), width: pct(durs[k]) }} />)}
          {cuts.map((x, k) => on.has(x.id) && <i key={x.id} className="pick" style={{ left: pct(at[k]), width: pct(durs[k]) }} />)}
          {cuts.length > 0 && <i className="cur" style={{ left: pct(at[i]), width: pct(durs[i] ?? 0) }} />}
          {edge > 0 && edge < at.length - 1 && <i className="tick" style={{ left: pct(at[edge]) }} />}
          <i className="head" style={{ left: pct(t) }} />
          {quickAt >= 0 && <div className="over" style={{ right: `calc(${100 - (at[quickAt + 1] / total) * 100}% + 8px)` }}><CutActions items={quick(quickAt)} /></div>}
        </div>
      </div>
    </section>
  </>;
}
