import { useEffect, useState } from 'react';
import { invoke, convertFileSrc } from '@tauri-apps/api/core';
import { open } from '@tauri-apps/plugin-dialog';
import { Icon, PLAY, STAR, YT, clock } from './ui';
import './days.css';

// one day folder under the shooting folder (overview::Day)
export type Day = { folder: string; name: string; videos: number; seconds: number; photos: number; five: number; state: 'none' | 'editing' | 'rendered' | 'uploaded'; todo: boolean; cover: string | null };
const STATE: Record<Day['state'], [string, string]> = { none: ['편집 안 함', ''], editing: ['편집 중', 'M4 20h4L19 9l-4-4L4 16z'], rendered: ['렌더함', PLAY], uploaded: ['업로드함', YT] };
const VIDEO = 'M15 10l5-3v10l-5-3zM3 6h12v12H3z';
const PHOTO = 'M4 7h3l2-2h6l2 2h3v12H4zM12 16a3 3 0 1 0 0-6 3 3 0 0 0 0 6';
const FOLDER = 'M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z';

// Start screen list of the registered shooting folder (e.g. cam): one row per day folder, read again each time the
// start screen opens, so new folders show up. The folder is kept in localStorage.
export function Days({ onOpen, onCull, onBatch }: { onOpen: (folder: string) => void; onCull: (folder: string) => void; onBatch: (folders: string[]) => void }) {
  const [root, setRoot] = useState(() => localStorage.getItem('shootRoot') ?? '');
  const [days, setDays] = useState<Day[] | null>(null);
  const [error, setError] = useState('');
  const [thumbs, setThumbs] = useState<Record<string, string>>({});
  const [todoOnly, setTodoOnly] = useState(() => localStorage.getItem('shootTodo') === '1');
  const [picked, setPicked] = useState<string[]>([]);
  useEffect(() => {
    if (!root) return;
    let off = false;
    setDays(null); setError('');
    invoke<Day[]>('shoot_days', { root }).then(async (list) => {
      if (off) return;
      setDays(list);
      // one thumbnail at a time, top first (cached ones come straight back)
      for (const d of list) {
        if (off) return;
        if (d.cover) await invoke<string>('shoot_thumb', { file: d.cover }).then((t) => { if (!off) setThumbs((m) => ({ ...m, [d.folder]: t })); }, () => {});
      }
    }, (e) => { if (!off) setError(String(e)); });
    return () => { off = true; };
  }, [root]);
  async function register() {
    const d = await open({ directory: true });
    if (typeof d !== 'string') return;
    localStorage.setItem('shootRoot', d); setRoot(d); setPicked([]);
  }
  function filter(on: boolean) { setTodoOnly(on); localStorage.setItem('shootTodo', on ? '1' : ''); }
  if (!root) return <button className="txt link" onClick={register}>촬영 폴더 등록</button>;
  const todo = days?.filter((d) => d.todo).length ?? 0;
  const shown = (days ?? []).filter((d) => !todoOnly || d.todo);
  const toggle = (f: string) => setPicked((p) => p.includes(f) ? p.filter((x) => x !== f) : [...p, f]);
  return <section className="days">
    <div className="daysBar">
      <h2>촬영 폴더</h2>
      <button className="txt pick" title={`${root} · 바꾸기`} onClick={register}><Icon d={FOLDER} />{root.split(/[\\/]/).pop()}</button>
      <span className="grow" />
      {picked.length > 0 && <button className="go" onClick={() => onBatch(picked)}>{picked.length}개 일괄 편집</button>}
      {days && <button className={'txt' + (todoOnly ? ' on' : '')} aria-pressed={todoOnly} onClick={() => filter(!todoOnly)}><i className="dot" />편집할 것 {todo}</button>}
    </div>
    {error && <p className="err">{error}</p>}
    {!days && !error && <p className="muted">읽는 중…</p>}
    {days && <div className="dayList">
      {shown.map((d) => <div key={d.folder} title={d.todo ? '편집할 것 있음' : undefined} className={'day' + (d.todo ? ' todo' : '') + (picked.includes(d.folder) ? ' on' : '')}>
        <input type="checkbox" aria-label={d.name + ' 고르기'} checked={picked.includes(d.folder)} onChange={() => toggle(d.folder)} />
        <button className="dayOpen" title={d.folder} onClick={() => onOpen(d.folder)}>
          {thumbs[d.folder] ? <img src={convertFileSrc(thumbs[d.folder])} alt="" /> : <span className="blank" />}
          <b>{d.name}</b>
          <span className={d.videos ? '' : 'zero'}><Icon d={VIDEO} />{d.videos ? `${d.videos} · ${clock(d.seconds)}` : 0}</span>
          <span className={d.photos ? '' : 'zero'}><Icon d={PHOTO} />{d.photos}</span>
          <span className={d.five ? 'five' : 'zero'}><Icon d={STAR} />{d.five}</span>
          <span className={'state ' + d.state}>{STATE[d.state][1] && <Icon d={STATE[d.state][1]} />}{STATE[d.state][0]}</span>
        </button>
        <button className="icon" title="사진 고르기" disabled={!d.photos} onClick={() => onCull(d.folder)}><Icon d={STAR} /></button>
      </div>)}
      {!shown.length && <p className="muted">{todoOnly ? '편집할 폴더가 없어요' : '날짜 폴더가 없어요'}</p>}
    </div>}
  </section>;
}
