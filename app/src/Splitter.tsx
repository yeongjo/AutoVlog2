import { useRef, useState } from 'react';

// Panel sizes of the edit screen, kept across restarts: grid width px, timeline height px, preview height % of its panel.
// CSS clamps them to the window (workspace.css), so a small window never loses a panel and the saved size comes back.
const DEFAULTS = { grid: 340, tl: 168, stage: 64 };
type Sizes = typeof DEFAULTS;

export function useSizes() {
  const [sizes, setSizes] = useState<Sizes>(() => {
    try {
      const s = JSON.parse(localStorage.getItem('panelSizes') ?? '{}') ?? {};
      return Object.fromEntries(Object.entries(DEFAULTS).map(([k, v]) => [k, Number.isFinite(s[k]) && s[k] > 0 ? s[k] : v])) as Sizes;
    } catch { return DEFAULTS; }
  });
  const set = (k: keyof Sizes, v = DEFAULTS[k]) => setSizes((s) => { const n = { ...s, [k]: v }; localStorage.setItem('panelSizes', JSON.stringify(n)); return n; });
  return [sizes, set] as const;
}

// Drag bar between two panels. `size` reads the panel's real size in px at the press (it may be clamped below the saved one).
export function Splitter({ axis, sign = 1, label, size, onSize, onReset }: { axis: 'x' | 'y'; sign?: 1 | -1; label: string; size: () => number; onSize: (px: number) => void; onReset: () => void }) {
  const from = useRef<{ p: number; size: number } | null>(null);
  const at = (e: React.PointerEvent) => (axis === 'x' ? e.clientX : e.clientY);
  return (
    <div className={`splitter ${axis}`} role="separator" aria-orientation={axis === 'x' ? 'vertical' : 'horizontal'} aria-label={label} title={`${label} (두 번 누르면 원래대로)`} tabIndex={0}
      onPointerDown={(e) => { if (e.button) return; e.currentTarget.setPointerCapture(e.pointerId); from.current = { p: at(e), size: size() }; }}
      onPointerMove={(e) => { const f = from.current; if (f) onSize(Math.max(1, f.size + (at(e) - f.p) * sign)); }}
      onPointerUp={() => { from.current = null; }} onPointerCancel={() => { from.current = null; }} onDoubleClick={onReset}
      onKeyDown={(e) => {
        const d = { ArrowLeft: -1, ArrowUp: -1, ArrowRight: 1, ArrowDown: 1 }[e.key];
        if (d && (axis === 'x') === (e.key === 'ArrowLeft' || e.key === 'ArrowRight')) { e.preventDefault(); onSize(Math.max(1, size() + d * sign * 16)); }
      }} />
  );
}
