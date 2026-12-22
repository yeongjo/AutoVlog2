import { useEffect, useRef, useState } from 'react';
import { CLOSE, FOLDER, Icon } from './ui';

// name and real folders of the open project (sets::Info); `set` = several folders edited as one video
export type Info = { name: string; set: boolean; folders: string[]; missing: string[] };

// The part of the header's folder menu that is about a set: its name and its folders. The name is saved when the menu closes.
export function SetMenu({ info, busy, rename, add, remove }: { info: Info; busy: boolean; rename: (name: string) => void; add: () => void; remove: (folder: string) => void }) {
  const [text, setText] = useState(info.name);
  const now = useRef({ text, rename });
  now.current = { text, rename };
  useEffect(() => () => { if (now.current.text.trim() !== info.name) now.current.rename(now.current.text.trim()); }, [info.name]);
  return <div className="setMenu">
    <input aria-label="묶음 이름" title="묶음 이름 (비우면 날짜로)" value={text} spellCheck={false} disabled={busy} onChange={(e) => setText(e.target.value)} onKeyDown={(e) => { if (e.key === 'Enter' && !e.nativeEvent.isComposing) rename(text.trim()); }} />
    <div className="rlist">{info.folders.map((f) => <div key={f} className="rrow">
      <span title={f}>{f.split(/[\\/]/).pop()}{info.missing.includes(f) && <em>없음</em>}</span>
      <button title="묶음에서 빼기" aria-label={f.split(/[\\/]/).pop() + ' 묶음에서 빼기'} disabled={busy || info.folders.length < 2} onClick={() => remove(f)}><Icon d={CLOSE} /></button>
    </div>)}</div>
    <button role="menuitem" disabled={busy} onClick={add}><Icon d={FOLDER} />폴더 추가</button>
    <hr />
  </div>;
}
