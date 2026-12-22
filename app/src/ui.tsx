// Small pieces shared by main.tsx and the edit screen's own files (importing them from main.tsx at run time would start the app twice).
export const LOOP = 'M17 2l4 4-4 4M3 11V9a4 4 0 0 1 4-4h14M7 22l-4-4 4-4M21 13v2a4 4 0 0 1-4 4H3';
export const YT = 'M2 8a3 3 0 0 1 3-3h14a3 3 0 0 1 3 3v8a3 3 0 0 1-3 3H5a3 3 0 0 1-3-3zM10 9l5 3-5 3z';
export const STAR = 'M12 2.5l2.9 6 6.6.9-4.8 4.6 1.2 6.5L12 17.4l-5.9 3.1 1.2-6.5L2.5 9.4l6.6-.9z';
export const PLAY = 'M7 4l13 8-13 8z';
export const PAUSE = 'M8 5v14M16 5v14';
export const WAVE = 'M2 12c2-5 4-5 6 0s4 5 6 0 4-5 6 0';
export const UP = 'M7 10v12M15 5.9 14 10h5.8a2 2 0 0 1 1.9 2.6l-2.3 8a2 2 0 0 1-1.9 1.4H4a2 2 0 0 1-2-2v-8a2 2 0 0 1 2-2h2.8a2 2 0 0 0 1.8-1.1L12 2a3.1 3.1 0 0 1 3 3.9z';
export const DOWN = 'M17 14V2M9 18.1 10 14H4.2a2 2 0 0 1-1.9-2.6l2.3-8A2 2 0 0 1 6.5 2H20a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2h-2.8a2 2 0 0 0-1.8 1.1L12 22a3.1 3.1 0 0 1-3-3.9z';
export const TRASH = 'M3 6h18M8 6V4h8v2M6 6l1 14h10l1-14';
export const COPY = 'M9 9h11v11H9zM5 15H4V4h11v1';
export const CLOSE = 'M6 6l12 12M18 6 6 18';
export const PREV = 'm15 18-6-6 6-6';
export const NEXT = 'm9 18 6-6-6-6';
// hand-shake at or above this gets stabilized (same threshold as the backend's shake::THRESHOLD)
export const SHAKY = 0.35;
export const fmt = (s: number) => `${Math.floor(s / 60)}:${(s % 60).toFixed(1).padStart(4, '0')}`;
export const clock = (s: number) => `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, '0')}`;

export function Icon({ d }: { d: string }) {
  return <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round"><path d={d} /></svg>;
}
export const FOLDER = 'M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z';
export const LINK = 'M9 15l6-6M11 6l1-1a4 4 0 0 1 6 6l-1 1M13 18l-1 1a4 4 0 0 1-6-6l1-1';
