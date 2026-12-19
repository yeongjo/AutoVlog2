import { convertFileSrc } from '@tauri-apps/api/core';
import type { Cut } from './main';
import { shakeOf } from './batch';
import { DOWN, Icon, SHAKY, UP, WAVE, fmt } from './ui';

// The original video shown over the timeline's picture: a recommendation being hovered (loops its span) or free browsing from a point
export type Peek = { start: number; end?: number };

// The playing cut's own controls: its place in the whole source video, the recommended spans, split / new cut, taste answers.
// `pos` = source second on screen. `hold` keeps playback inside this cut while a handle is dragged.
export function Inspector({ cut, pos, peek, art, hold, onPeek, onChange, onSplit, onAdd, answer, pending, onAnswer }: {
  cut: Cut; pos: number; peek: Peek | null; art?: { strip: string; wave: string }; hold: () => void; onPeek: (p: Peek | null) => void;
  onChange: (c: Cut) => void; onSplit: (at: number) => void; onAdd: (at: number) => void; answer?: boolean; pending: boolean; onAnswer: (liked: boolean) => void;
}) {
  const a = cut.analysis, max = cut.duration, len = cut.end - cut.start;
  if (cut.kind === 'photo') {
    return (
      <div className="editor">
        <label className="range" onPointerDown={hold}><span>{len.toFixed(1)}초</span>
          <input type="range" aria-label="사진 길이" min={1} max={6} step={0.5} value={len} onChange={(e) => onChange({ ...cut, end: cut.start + +e.target.value })} />
        </label>
      </div>
    );
  }
  const span = peek?.end != null ? { start: peek.start, end: peek.end } : cut;
  const aes = a?.candidates.find((c) => Math.abs(c.start - cut.start) < 0.05)?.aesthetic ?? 0;
  // pushing one handle past the other drags the other along, keeping the length
  const setStart = (s: number) => onChange({ ...cut, start: s, end: s > cut.end - 0.5 ? Math.min(s + len, max) : cut.end });
  const setEnd = (e: number) => onChange({ ...cut, end: e, start: e < cut.start + 0.5 ? Math.max(e - len, 0) : cut.start });
  const seek = (e: React.PointerEvent<HTMLDivElement>) => {
    if (e.target instanceof HTMLInputElement) return hold();
    if (!a || e.button) return;
    const r = e.currentTarget.getBoundingClientRect();
    onPeek({ start: Math.max(0, Math.min(1, (e.clientX - r.left) / r.width)) * max });
  };
  const pct = (s: number) => `${(s / max) * 100}%`;
  return (
    <div className="editor">
      <div className="track" onPointerDown={seek} title="눌러서 원본을 그 위치부터 보기">
        {art?.strip && <img className="thumbs" src={convertFileSrc(art.strip)} alt="" />}
        {art?.wave && <img className="wave" src={convertFileSrc(art.wave)} alt="" />}
        {a?.candidates.map((c, i) => <i key={i} className="mark" style={{ left: pct(c.start), width: pct(c.end - c.start), opacity: 0.25 + 0.5 * c.score }} />)}
        <i className="sel" style={{ left: pct(span.start), width: pct(span.end - span.start) }} />
        {a && <i className="head" style={{ left: pct(pos) }} />}
        <input type="range" aria-label="시작" min={0} max={max} step={0.1} value={cut.start} onChange={(e) => setStart(+e.target.value)} />
        <input type="range" aria-label="끝" min={0} max={max} step={0.1} value={cut.end} onChange={(e) => setEnd(+e.target.value)} />
      </div>
      <div className="times"><b>{fmt(cut.start)}</b><span>{len.toFixed(1)}초</span><b>{fmt(cut.end)}</b></div>
      <div className="taste">
        <button className="icon" title="재생 위치에서 새 컷" disabled={!a} onClick={() => onAdd(pos)}><Icon d="M12 5v14M5 12h14" /></button>
        <button className="chip" title="재생 위치에서 나누기" disabled={!a} onClick={() => onSplit(pos)}>나누기</button>
        <button className={'icon' + (answer === true ? ' on' : '')} title="취향에 맞음" disabled={!a} onClick={() => onAnswer(true)}><Icon d={UP} /></button>
        <button className={'icon' + (answer === false ? ' on' : '')} title="취향에 안 맞음" disabled={!a} onClick={() => onAnswer(false)}><Icon d={DOWN} /></button>
        {pending && <span className="dots" role="status" aria-label="반영 중" title="반영 중"><i /><i /><i /></span>}
        {aes > 0 && <span title="CLIP 미적 점수 (이 구간 가운데 프레임)">미적 {Math.round(aes * 100)}</span>}
        {shakeOf(cut) >= SHAKY && <span className="shaky" title={a?.gyro ? '흔들림 · Gyroflow로 보정' : '흔들림 · vidstab으로 보정'}><Icon d={WAVE} /></span>}
      </div>
      <div className="chips">
        {a?.candidates.map((c, i) => {
          const on = Math.abs(c.start - cut.start) < 0.05 && Math.abs(c.end - cut.end) < 0.05;
          const show = () => onPeek({ start: c.start, end: c.end }), hide = () => onPeek(null);
          return <button key={i} className={'chip' + (on ? ' on' : '')} onClick={() => { hide(); onChange({ ...cut, start: c.start, end: c.end }); }} onMouseEnter={show} onMouseLeave={hide}>
            <b>{i + 1}</b><span>{fmt(c.start)}</span><em style={{ width: `${c.score * 100}%` }} />
          </button>;
        })}
      </div>
      {cut.caption && <p className="caption" title="AI가 고친 자막">{cut.caption}</p>}
      {cut.reason && <p className="reason" title="AI가 이 구간을 고른 이유">{cut.reason}</p>}
    </div>
  );
}
