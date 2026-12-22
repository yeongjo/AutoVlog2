import { useEffect, useMemo, useRef, useState } from 'react';
import { invoke, convertFileSrc } from '@tauri-apps/api/core';
import { listen } from '@tauri-apps/api/event';
import { ThemeButton } from './theme';
import { Icon, CLOSE, PREV } from './ui';
import { action, marked, nextGroup, order, stars, toOpen, type Mark, type Photo, type Scan, type Sort } from './cull';
import { reading, type Reading } from './reading';
import './cull.css';

const STAR = 'M12 2.5l2.9 6 6.6.9-4.8 4.6 1.2 6.5L12 17.4l-5.9 3.1 1.2-6.5L2.5 9.4l6.6-.9z';
const HOME = 'M3 11 12 4l9 7M5 10v10h5v-6h4v6h5V10';
const GRID = 'M4 4h7v7H4zM13 4h7v7h-7zM4 13h7v7H4zM13 13h7v7h-7z';
const BRUSH = 'M18 3l3 3-9 9-3-3zM9 12l-3 3c-2 0-3 2-3 4 2 0 4-1 4-3l3-3';
const FILM = 'M4 4h16v16H4zM8 4v16M16 4v16M4 9h4M4 15h4M16 9h4M16 15h4';
const OUT = 'M12 3v12m0 0-4-4m4 4 4-4M5 21h14';
const CROWN = 'M3 8l4 4 5-7 5 7 4-4-2 11H5z';
const name = (p: string) => p.split(/[\\/]/).pop();

type Report = { made: number; same: number; removed: number; kept: string[]; failed: string[]; dir: string };

// Stars: a person's are filled, the automatic score is outlined and labelled, so the two never look alike.
function Stars({ p, onRate }: { p: Photo; onRate?: (n: number) => void }) {
  const n = stars(p), auto = !p.mark;
  return <span className={'stars' + (auto ? ' auto' : '')} title={auto ? `자동 점수 ${p.auto}` : p.mark!.rejected ? '뺌' : `내 별점 ${n}`}>
    {[1, 2, 3, 4, 5].map((k) => <button key={k} className={k <= n ? 'on' : ''} disabled={!onRate} aria-label={`${k}점`} onClick={() => onRate?.(k)}>
      <svg viewBox="0 0 24 24"><path d={STAR} /></svg></button>)}
    {auto && <em>자동</em>}
  </span>;
}

function Badge({ p }: { p: Photo }) {
  if (p.mark?.rejected) return <i className="badge out"><Icon d={CLOSE} /></i>;
  return <i className={'badge' + (p.mark ? ' mine' : '')}><svg viewBox="0 0 24 24"><path d={STAR} /></svg>{stars(p)}</i>;
}

export function CullScreen({ folder, name: title, onHome, onEdit }: { folder: string; name: string; onHome: () => void; onEdit: () => void }) {
  const [scan, setScan] = useState<Scan | null>(null);
  const [prog, setProg] = useState<[number, number] | null>(null);
  const [sort, setSort] = useState<Sort>(() => (localStorage.getItem('cullSort') as Sort) || 'score');
  const [at, setAt] = useState(0); // position in `ord`
  const [compare, setCompare] = useState(false);
  const [busy, setBusy] = useState('');
  const [error, setError] = useState('');
  const [report, setReport] = useState<Report | null>(null);
  const [ver, setVer] = useState(0); // a new scan re-sorts
  const list = scan?.photos ?? [];
  // the order is fixed while rating, so a rated photo does not jump away; it changes with the sort button or a new scan
  const ord = useMemo(() => order(list, sort), [ver, sort]); // eslint-disable-line
  const cur = list[ord[at]];
  const group = cur ? list.filter((p) => p.group === cur.group) : [];

  const job = useRef<Reading | null>(null); // the scoring under way
  const open = useRef(true);
  const stop = () => { void job.current?.stop().catch(() => {}); job.current = null; };
  async function load() {
    if (!open.current) return;
    stop();
    const r = job.current = reading();
    setError(''); setProg([0, 0]);
    try { setScan(await r.call<Scan>('cull_scan', { folder })); setVer((v) => v + 1); setAt(0); }
    catch (e) { setError(String(e)); }
    job.current = null; setProg(null);
  }
  useEffect(() => {
    open.current = true;
    // [done, total, job]: an export has no job
    const off = listen<[number, number, string | null]>('cull-progress', (e) => { if (e.payload[2] === (job.current?.id ?? null)) setProg([e.payload[0], e.payload[1]]); });
    void load();
    return () => { open.current = false; stop(); off.then((f) => f()); };
  }, [folder]); // eslint-disable-line

  // stars changed in RapidRAW come back by themselves: on returning to the window and every few seconds
  const listRef = useRef(list); listRef.current = list;
  useEffect(() => {
    if (!scan) return;
    const sync = async () => {
      const now = listRef.current;
      try {
        const got = await invoke<[Mark | null, boolean][]>('cull_marks', { shots: now.map((p) => p.files) });
        if (got.some(([m, e], i) => JSON.stringify(m) !== JSON.stringify(now[i].mark) || e !== now[i].edited))
          setScan((s) => s && s.photos === now ? { ...s, photos: now.map((p, i) => ({ ...p, mark: got[i][0], edited: got[i][1] })) } : s);
      } catch { /* the next round tries again */ }
    };
    const t = setInterval(() => { if (document.visibilityState === 'visible') void sync(); }, 3000);
    addEventListener('focus', sync);
    return () => { clearInterval(t); removeEventListener('focus', sync); };
  }, [!!scan]); // eslint-disable-line

  async function rate(p: Photo, mark: Mark | null) {
    const before = p.mark;
    const put = (m: Mark | null) => setScan((s) => s && { ...s, photos: s.photos.map((x) => x.key === p.key ? { ...x, mark: m } : x) });
    put(mark);
    try { await invoke('cull_rate', { folder, files: p.files, rating: mark?.rating ?? 0, rejected: !!mark?.rejected }); }
    catch (e) { put(before); setError('별점 저장 실패 · ' + String(e)); }
  }
  const go = (k: number) => setAt(Math.max(0, Math.min(ord.length - 1, k)));
  // compare mode walks inside the group
  const inGroup = (d: number) => { const k = group.indexOf(cur) + d; if (group[k]) setAt(ord.indexOf(list.indexOf(group[k]))); };

  async function openInRapidRaw(files: string[]) {
    if (!files.length) return;
    setError('');
    try {
      const n = await invoke<number>('cull_open', { folder, files });
      if (n < files.length) setError(`RapidRAW에 ${n}장만 보냈어요 (명령줄 길이 제한)`);
    } catch (e) { setError(String(e)); }
  }
  async function exportFive() {
    setError(''); setReport(null); setBusy('내보내는 중'); setProg([0, 0]);
    try { setReport(await invoke<Report>('cull_export', { folder })); }
    catch (e) { setError(String(e)); }
    setBusy(''); setProg(null);
    void load();
  }

  const keyRef = useRef<(e: KeyboardEvent) => void>(() => {});
  const scanning = !!prog && !busy;
  keyRef.current = (e) => {
    if (e.key === 'Escape' && scanning) { onHome(); return; }
    if (!cur || busy || e.ctrlKey || e.metaKey || e.altKey || (e.target as HTMLElement).closest('input, select, textarea')) return;
    const a = action(e.key);
    if (!a) return;
    e.preventDefault();
    if ('rate' in a || 'reject' in a) {
      void rate(cur, marked(cur, a));
      if (compare) inGroup(1); else go(at + 1);
    } else if ('move' in a) compare ? inGroup(a.move) : go(at + a.move);
    else if ('group' in a) go(nextGroup(list, ord, at, a.group));
    else if ('compare' in a) setCompare((c) => !c);
    else void openInRapidRaw(toOpen([], cur));
  };
  useEffect(() => { const f = (e: KeyboardEvent) => keyRef.current(e); addEventListener('keydown', f); return () => removeEventListener('keydown', f); }, []);
  // keep the selected thumbnail in view
  useEffect(() => { document.querySelector('.film .on')?.scrollIntoView({ block: 'nearest', inline: 'nearest' }); }, [at, sort]);

  const count = (f: (p: Photo) => boolean) => list.filter(f).length;
  const five = count((p) => stars(p) === 5), out = count((p) => !!p.mark?.rejected), mine = count((p) => !!p.mark);
  const sendable = toOpen(list, cur);

  return <div className="app cull">
    <header>
      {scanning ? <button className="txt back" title="멈추고 처음 화면으로 (Esc)" onClick={onHome}><Icon d={PREV} />뒤로</button>
        : <button className="icon" title="처음 화면" onClick={onHome}><Icon d={HOME} /></button>}
      <b className="day" title={title}>{title}</b>
      {scan && <span className="counts">
        <span title="5점 (채택)"><svg viewBox="0 0 24 24"><path d={STAR} /></svg>{five}</span>
        <span title="내가 별점 준 사진">평가 {mine}/{list.length}</span>
        {out > 0 && <span title="뺀 사진">뺌 {out}</span>}
      </span>}
      <span className="seg" role="group" aria-label="정렬">
        {(['score', 'time'] as Sort[]).map((s) => <button key={s} className={sort === s ? 'on' : ''} onClick={() => { setSort(s); localStorage.setItem('cullSort', s); setAt(cur ? order(list, s).indexOf(list.indexOf(cur)) : 0); }}>{s === 'score' ? '점수순' : '시간순'}</button>)}
      </span>
      <button className={'icon' + (compare ? ' on' : '')} title="비슷한 사진 나란히 보기 (C)" disabled={!cur || cur.size < 2} onClick={() => setCompare((c) => !c)}><Icon d={GRID} /></button>
      <span className="gap" />
      <button className="txt" title={sendable.length > 1 ? `5점 ${sendable.length}장을 RapidRAW에서 열기` : '이 사진을 RapidRAW에서 열기 (E)'} disabled={!sendable.length || !!busy} onClick={() => openInRapidRaw(sendable)}><Icon d={BRUSH} />RapidRAW로 편집</button>
      <button className="go" title={scan ? `5점 사진을 ${scan.export}에 JPG로` : ''} disabled={!scan || !!busy} onClick={exportFive}><Icon d={OUT} />내보내기 {five}</button>
      <button className="txt" title="이 폴더로 영상 편집" disabled={!!busy} onClick={onEdit}><Icon d={FILM} />영상 만들기</button>
      <ThemeButton />
    </header>
    {prog && <div className="renderbar"><span className="spin" /><b>{busy || '사진 분석 중'}</b><progress value={prog[1] ? prog[0] / prog[1] : undefined} max={1} /><span className="time">{prog[1] ? `${prog[0]}/${prog[1]}` : ''}</span></div>}
    {report && <div className="sync" onClick={() => setReport(null)} title={report.dir}>
      <b>내보냄 {report.made}</b>{report.same > 0 && <span>그대로 {report.same}</span>}{report.removed > 0 && <span>뺌 {report.removed}</span>}
      {report.kept.length > 0 && <span title={report.kept.join('\n')}>직접 둔 파일 {report.kept.length}개는 그대로</span>}
      {report.failed.map((f) => <span key={f} className="err">{f}</span>)}
    </div>}
    <main className="cullmain">
      {!cur ? <p className="empty">{prog ? '' : scan ? '사진이 없어요' : ''}</p> : compare && group.length > 1
        ? <div className="compare" style={{ gridTemplateColumns: `repeat(${Math.min(group.length, group.length > 4 ? 3 : group.length)}, 1fr)`, '--rows': group.length > 4 ? 2 : 1 } as React.CSSProperties}>
          {group.map((p) => <figure key={p.key} className={(p === cur ? 'on' : '') + (p.mark?.rejected ? ' rejected' : '')} onClick={() => setAt(ord.indexOf(list.indexOf(p)))}>
            <img src={convertFileSrc(p.view)} alt="" draggable={false} />
            <figcaption>{p.best && <i className="crown" title={p.why}><Icon d={CROWN} /></i>}<Stars p={p} /></figcaption>
          </figure>)}
        </div>
        : <div className={'viewer' + (cur.mark?.rejected ? ' rejected' : '')}><img key={cur.key} src={convertFileSrc(cur.view)} alt="" draggable={false} /></div>}
      {cur && <aside className="info">
        <Stars p={cur} onRate={(k) => rate(cur, marked(cur, { rate: k === stars(cur) && cur.mark ? 0 : k }))} />
        <div className="row">
          <button className={'txt' + (cur.mark?.rejected ? ' on' : '')} title="빼기 (X)" onClick={() => rate(cur, marked(cur, { reject: true }))}><Icon d={CLOSE} />뺌</button>
          {cur.mark && <button className="txt" title="내 별점 지우기 (0)" onClick={() => rate(cur, null)}>자동으로</button>}
        </div>
        {cur.mark && cur.mark.rating !== cur.auto && !cur.mark.rejected && <p className="sub">자동 점수 {cur.auto}</p>}
        {cur.reasons.length > 0 && <div className="chips">{cur.reasons.map((r) => <span key={r} className="chip">{r}</span>)}</div>}
        {cur.size > 1 && <p className={'why' + (cur.best ? ' best' : '')}>
          {cur.best ? <><Icon d={CROWN} /><b>추천</b> · 비슷한 {cur.size}장 중{cur.why && <><br /><span>{cur.why}</span></>}</> : <>비슷한 {cur.size}장 중 하나</>}
        </p>}
        <dl>
          <dt>{cur.taken_at.slice(11, 16)}</dt><dd title={cur.files.join('\n')}>{cur.files.map((f) => name(f)!.split('.').pop()).join(' + ')} · {name(cur.files[0])!.replace(/\.[^.]+$/, '')}</dd>
          {cur.edited && <><dt><Icon d={BRUSH} /></dt><dd>RapidRAW 보정</dd></>}
          {cur.exported && <><dt><Icon d={OUT} /></dt><dd>내보냄</dd></>}
        </dl>
        {scan?.taste && <p className="sub" title={`내 별점 ${scan.learned}장으로 학습`}>내 취향 반영 중</p>}
        <p className="keys"><kbd>1</kbd>–<kbd>5</kbd> 별점 <kbd>0</kbd> 지움 <kbd>X</kbd> 뺌<br /><kbd>←</kbd><kbd>→</kbd> 넘기기 <kbd>↑</kbd><kbd>↓</kbd> 묶음 <kbd>C</kbd> 비교 <kbd>E</kbd> RapidRAW</p>
      </aside>}
    </main>
    <nav className="film" aria-label="사진 목록">
      {ord.map((i, k) => { const p = list[i]; const first = k === 0 || list[ord[k - 1]].group !== p.group; return (
        <button key={p.key} className={(k === at ? 'on' : '') + (p.mark?.rejected ? ' rejected' : '') + (sort === 'time' && first && k ? ' newgroup' : '')} title={p.reasons.join(', ') || p.why} onClick={() => setAt(k)}>
          <img src={convertFileSrc(p.thumb)} loading="lazy" alt="" draggable={false} />
          <Badge p={p} />
          {p.best && p.size > 1 && <i className="crown"><Icon d={CROWN} /></i>}
        </button>); })}
    </nav>
    {error && <footer><span className="err">{error}</span></footer>}
  </div>;
}
