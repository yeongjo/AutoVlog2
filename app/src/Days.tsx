import { useEffect, useState } from 'react';
import { invoke, convertFileSrc } from '@tauri-apps/api/core';
import { open } from '@tauri-apps/plugin-dialog';
import { FOLDER, Icon, LINK, PLAY, STAR, YT, clock } from './ui';
import './days.css';

// one day under the shooting folder (overview::Day): usually one folder, or every folder of that date. `set` = the set it is
// edited in, `bundle` = that set's name when it spans several days
export type Day = { folder: string; folders: string[]; set: string | null; bundle: string | null; name: string; videos: number; seconds: number; photos: number; five: number; state: 'none' | 'editing' | 'rendered' | 'uploaded'; todo: boolean; cover: string | null };
const STATE: Record<Day['state'], [string, string]> = { none: ['편집 안 함', ''], editing: ['편집 중', 'M4 20h4L19 9l-4-4L4 16z'], rendered: ['렌더함', PLAY], uploaded: ['업로드함', YT] };
const VIDEO = 'M15 10l5-3v10l-5-3zM3 6h12v12H3z';
const PHOTO = 'M4 7h3l2-2h6l2 2h3v12H4zM12 16a3 3 0 1 0 0-6 3 3 0 0 0 0 6';

// What a row stands for by itself: its folder, or the set of its folders (made the first time).
const own = async (d: Day) => d.folders.length > 1 ? (await invoke<{ id: string }>('set_open', { folders: d.folders })).id : d.folder;
// What a row opens: the set over several days it was tied into, else itself.
const target = async (d: Day) => d.bundle ? d.set! : d.folders.length > 1 ? own(d) : d.set ?? d.folder;

// Start screen list of the registered shooting folder (e.g. cam): one row per day folder, read again each time the
// start screen opens, so new folders show up. The folder is kept in localStorage.
export function Days({ onOpen, onCull, onBatch }: { onOpen: (folder: string) => void; onCull: (what: { folder: string; name: string; edit: string }) => void; onBatch: (rows: [string, string][]) => void }) {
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
  const chosen = (days ?? []).filter((d) => picked.includes(d.folder));
  const go = (f: () => Promise<void>) => { setError(''); f().catch((e) => setError(String(e))); };
  const tie = () => go(async () => onOpen((await invoke<{ id: string }>('set_open', { folders: chosen.flatMap((d) => d.folders) })).id));
  const batch = () => go(async () => { const rows: [string, string][] = []; for (const d of chosen) rows.push([await own(d), d.name]); onBatch(rows); });
  return <section className="days">
    <div className="daysBar">
      <h2>촬영 폴더</h2>
      <button className="txt pick" title={`${root} · 바꾸기`} onClick={register}><Icon d={FOLDER} />{root.split(/[\\/]/).pop()}</button>
      <span className="grow" />
      {chosen.length > 0 && <button className="txt" title="폴더마다 영상 하나씩" onClick={batch}>{chosen.length > 1 ? `${chosen.length}개 따로 일괄 편집` : '1개 일괄 편집'}</button>}
      {chosen.length > 1 && <button className="go" title="고른 폴더를 모두 이어 영상 하나로" onClick={tie}><Icon d={LINK} />한 영상으로 묶기</button>}
      {days && <button className={'txt' + (todoOnly ? ' on' : '')} aria-pressed={todoOnly} onClick={() => filter(!todoOnly)}><i className="dot" />편집할 것 {todo}</button>}
    </div>
    {error && <p className="err">{error}</p>}
    {!days && !error && <p className="muted">읽는 중…</p>}
    {days && <div className="dayList">
      {shown.map((d) => <div key={d.folder} title={d.todo ? '편집할 것 있음' : undefined} className={'day' + (d.todo ? ' todo' : '') + (picked.includes(d.folder) ? ' on' : '')}>
        <input type="checkbox" aria-label={d.name + ' 고르기'} checked={picked.includes(d.folder)} onChange={() => toggle(d.folder)} />
        <button className="dayOpen" title={d.folders.join('\n')} onClick={() => go(async () => onOpen(await target(d)))}>
          {thumbs[d.folder] ? <img src={convertFileSrc(thumbs[d.folder])} alt="" /> : <span className="blank" />}
          <b>{d.name}{d.folders.length > 1 && <em title="같은 날 폴더"><Icon d={FOLDER} />{d.folders.length}</em>}{d.bundle && <em className="tie" title="한 영상으로 묶임"><Icon d={LINK} />{d.bundle}</em>}</b>
          <span className={d.videos ? '' : 'zero'}><Icon d={VIDEO} />{d.videos ? `${d.videos} · ${clock(d.seconds)}` : 0}</span>
          <span className={d.photos ? '' : 'zero'}><Icon d={PHOTO} />{d.photos}</span>
          <span className={d.five ? 'five' : 'zero'}><Icon d={STAR} />{d.five}</span>
          <span className={'state ' + d.state}>{STATE[d.state][1] && <Icon d={STATE[d.state][1]} />}{STATE[d.state][0]}</span>
        </button>
        <button className="icon" title="사진 고르기" disabled={!d.photos} onClick={() => go(async () => { const f = await own(d); onCull({ folder: f, name: d.name, edit: d.bundle ? d.set! : f }); })}><Icon d={STAR} /></button>
      </div>)}
      {!shown.length && <p className="muted">{todoOnly ? '편집할 폴더가 없어요' : '날짜 폴더가 없어요'}</p>}
    </div>}
  </section>;
}
