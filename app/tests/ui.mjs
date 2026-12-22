// npm run test:ui [screenshot folder]: every screen test in turn, each in its own hidden Edge.
import { execFileSync } from 'node:child_process';
for (const t of ['edit-screen', 'cull-screen', 'stop-reading']) execFileSync(process.execPath, [`tests/${t}.browser.mjs`, ...process.argv.slice(2)], { stdio: 'inherit' });
