import { Icon } from './ui';

// Quick buttons over a hovered cut (grid card and timeline). To add one, add an entry to `quick` in main.tsx.
// `on` = a state that is set (stays visible without hovering).
export type CutAction = { title: string; icon: string; run: () => void; on?: boolean; danger?: boolean };

export function CutActions({ items }: { items: CutAction[] }) {
  return (
    <span className="cutacts" onPointerDown={(e) => e.stopPropagation()} onClick={(e) => e.stopPropagation()}>
      {items.map((a) => <button key={a.title} className={(a.danger ? 'danger' : '') + (a.on ? ' on' : '')} title={a.title} aria-label={a.title} aria-pressed={a.on} onClick={a.run}><Icon d={a.icon} /></button>)}
    </span>
  );
}
