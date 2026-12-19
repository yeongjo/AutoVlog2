import { useEffect, useRef } from 'react';
import { convertFileSrc } from '@tauri-apps/api/core';
import type { Cut } from './main';
import { styles } from './choices';
import './choices.css';

export function ChoicesPanel({ plans, excluded, choose, restore, close }: {
  plans: Cut[][]; excluded: Cut[]; choose: (list: Cut[]) => void; restore: (c: Cut) => void; close: () => void;
}) {
  const dialog = useRef<HTMLDialogElement>(null);
  useEffect(() => { dialog.current?.showModal(); }, []);
  return <dialog ref={dialog} className="choices" onCancel={close}>
    <header><strong>편집안 비교</strong><button className="txt" onClick={close}>닫기</button></header>
    {plans.map((list, i) => <section key={styles[i]}>
      <div><b>{styles[i]}</b><small>{list.length}컷 · {list.reduce((t,c) => t+c.end-c.start,0).toFixed(1)}초</small>
        <button className="go" onClick={() => choose(list)}>선택</button></div>
      <div className="film">{list.map(c => <figure key={c.id}>
        {c.kind === 'photo' ? <img loading="lazy" src={convertFileSrc(c.path)} /> :
          <video muted controls preload="metadata" src={convertFileSrc(c.analysis?.proxy || c.path) + '#t=' + c.start + ',' + c.end} />}
        <figcaption>{c.kind === 'video' ? c.start.toFixed(1) + '–' : ''}{c.end.toFixed(1)}초</figcaption>
      </figure>)}</div>
    </section>)}
    {!!excluded.length && <section><b>제외한 사진 {excluded.length}장</b>
      <div className="film">{excluded.map(c => <button className="txt" key={c.id} onClick={() => restore(c)}>
        <img loading="lazy" src={convertFileSrc(c.path)} />복원</button>)}</div>
    </section>}
  </dialog>;
}
