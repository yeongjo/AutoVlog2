import { useState } from 'react';
import { Icon } from './ui';
import './theme.css';

// Light/dark: follows Windows until the button is pressed, then the choice is kept.
const saved = localStorage.getItem('theme');
document.documentElement.dataset.theme = saved === 'dark' || saved === 'light' ? saved : matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';

const SUN = 'M12 8a4 4 0 1 0 0 8 4 4 0 0 0 0-8zM12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4';
const MOON = 'M21 12.8A9 9 0 1 1 11.2 3a7 7 0 0 0 9.8 9.8z';

export function ThemeButton() {
  const [dark, setDark] = useState(document.documentElement.dataset.theme === 'dark');
  return (
    <button className="icon theme" title={dark ? '밝은 화면' : '어두운 화면'} onClick={() => {
      const t = dark ? 'light' : 'dark';
      document.documentElement.dataset.theme = t;
      localStorage.setItem('theme', t);
      setDark(!dark);
    }}><Icon d={dark ? SUN : MOON} /></button>
  );
}
