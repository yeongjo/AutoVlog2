import { useRef, useState } from 'react';
import { invoke } from '@tauri-apps/api/core';
import { open } from '@tauri-apps/plugin-dialog';
import { enqueue, runBatch, type Job } from './batch';
import { renderStatus, type RenderStep } from './preview';
import { reading, type Reading } from './reading';
import './batch.css';

export function Batch({ engines, names, initial, recent, progress, reset, close }: {
  engines: [string, string, string[]][];
  names: Record<string, string>; // of sets, whose id is no name
  initial: string[];
  recent: string[];
  progress: RenderStep | null;
  reset: () => void;
  close: () => void;
}) {
  const [jobs, setJobs] = useState<Job[]>(() => enqueue([], initial));
  const [engine, setEngine] = useState('');
  const [error, setError] = useState('');
  const [running, setRunning] = useState(false);
  const [stopping, setStopping] = useState(false);
  const controller = useRef<AbortController | null>(null);
  const job = useRef<Reading | null>(null);
  const count = (stage: Job['stage']) => jobs.filter(j => j.stage === stage).length;
  const label = (f: string) => f.startsWith('set:') ? names[f] ?? '묶음' : f;
  const done = count('완료'), failed = count('실패'), waiting = count('대기') + count('취소');
  const step = progress && count('4K 렌더') ? renderStatus(progress, 0) : null;
  async function add() {
    try {
      const paths = await open({ directory: true, multiple: true });
      if (paths) setJobs(rows => enqueue(rows, paths));
    } catch (e) { setError(String(e)); }
  }
  async function start(retry: boolean) {
    if (controller.current) return;
    const ctrl = controller.current = new AbortController();
    // every command carries the job's id, so a cancel ends a folder being read or analyzed at once
    const { id } = job.current = reading();
    setRunning(true);
    setError('');
    const rows = jobs.map((j): Job => (retry ? j.stage === '실패' : j.stage === '취소') ? { folder: j.folder, stage: '대기' } : j);
    try {
      await runBatch(rows, engine, ctrl.signal, ((cmd, args) => invoke(cmd, { ...args, job: id })) as typeof invoke, next => {
        if (!next.some(j => j.stage === '4K 렌더')) reset();
        setJobs(next);
      });
    } finally {
      controller.current = null;
      setRunning(false);
      setStopping(false);
      reset();
    }
  }
  function cancel() {
    setStopping(true);
    controller.current?.abort();
    job.current?.stop().catch(e => setError(String(e)));
    const command = count('4K 렌더') ? 'render_cancel' : count('AI 편집') ? 'ai_cancel' : '';
    if (command) invoke(command).catch(e => setError(String(e)));
  }
  return <div className="home batch">
    <section>
      <div className="batchBar">
        <strong>일괄 편집 · 4K 렌더</strong>
        {!running && <button className="txt" onClick={close}>닫기</button>}
      </div>
      <div className="batchBar">
        <button className="txt link" disabled={running} onClick={add}>+ 폴더 추가</button>
        <select className="txt" aria-label="새 프로젝트 편집" disabled={running} value={engine} onChange={e => setEngine(e.target.value)}>
          <option value="">로컬 AI</option>
          {engines.map(([id, label]) => <option key={id} value={id}>{label}</option>)}
        </select>
        <span>기존 편집은 그대로 렌더해요</span>
        {running ? <button className="txt danger" disabled={stopping} onClick={cancel}>{stopping ? '취소 중' : '전체 취소'}</button> : <>
          {!!failed && !count('대기') && <button className="txt" onClick={() => start(true)}>실패 {failed}건 재시도</button>}
          {(!!waiting || !failed) && <button className="go" disabled={!waiting} onClick={() => start(false)}>{waiting ? waiting + '개 ' : ''}시작</button>}
        </>}
      </div>
      {!!jobs.length && <>
        <progress aria-label="전체 진행률" max={jobs.length} value={done + failed + (step?.frac ?? 0)} />
        <h2 aria-live="polite">전체 {jobs.length} · 완료 {done} · 실패 {failed}</h2>
      </>}
      {error && <p role="alert">{error}</p>}
      {jobs.map(j => <div className="batchRow" key={j.folder}>
        <b title={label(j.folder)}>{label(j.folder)}</b>
        <span className={j.stage === '실패' ? 'err' : ''}>{j.stage} {j.detail} {j.stage === '4K 렌더' && step?.label}</span>
        <div className="batchActions">{j.out && <button className="txt link" title={j.out} onClick={() => invoke('open_out', { target: j.out, folder: true }).catch(e => setError(String(e)))}>결과 폴더</button>}
        {!running && <button className="txt" aria-label={label(j.folder) + ' 대기열에서 빼기'} onClick={() => setJobs(jobs.filter(row => row !== j))}>빼기</button>}</div>
      </div>)}
    </section>
    {!running && !!recent.length && <section><h2>최근 프로젝트</h2>
      <div className="batchRecent">{recent.map(f => <button key={f} title={label(f)} className="txt" disabled={enqueue(jobs, [f]).length === jobs.length} onClick={() => setJobs(enqueue(jobs, [f]))}>{names[f] ?? f.split(/[\\/]/).pop()}</button>)}</div>
    </section>}
  </div>;
}
