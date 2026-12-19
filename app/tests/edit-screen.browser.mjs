// npm run test:ui — the edit screen in a hidden Edge with made-up media and mock Tauri answers (no app window, no user files).
// Screenshots go to the folder given as the first argument. Needs ffmpeg on PATH and Edge (or EDGE=path).
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { mkdtempSync, mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createServer } from 'vite';

const shots = process.argv[2] && resolve(process.argv[2]);
if (shots) mkdirSync(shots, { recursive: true });
const dir = mkdtempSync(join(tmpdir(), 'av-ui-')), at = (f) => join(dir, f).replaceAll('\\', '/');
const ff = (...a) => execFileSync('ffmpeg', ['-v', 'error', '-y', ...a]);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// two 20 s videos and four photos
const looks = ['testsrc2=s=640x360:r=30', 'gradients=s=640x360:r=30:speed=0.05:seed=4'];
looks.forEach((src, n) => {
  ff('-f', 'lavfi', '-i', src, '-f', 'lavfi', '-i', 'sine=f=300:b=2', '-t', '20', '-c:v', 'libx264', '-g', '15', '-pix_fmt', 'yuv420p', '-c:a', 'aac', at(`v${n}.mp4`));
  ff('-i', at(`v${n}.mp4`), '-vf', 'fps=14/20,scale=-2:60,tile=14x1', '-frames:v', '1', at(`v${n}.jpg`));
  ff('-i', at(`v${n}.mp4`), '-filter_complex', 'showwavespic=s=1200x80:colors=0x55554f', '-frames:v', '1', at(`v${n}.png`));
});
[0, 1, 2, 3].forEach((n) => ff('-f', 'lavfi', '-i', `gradients=s=${n === 2 ? '600x900' : '1200x800'}:seed=${n + 10}:n=4`, '-frames:v', '1', at(`p${n}.jpg`)));
const cand = (start, score) => ({ start, end: start + 2.5, score, audio: 0.5, motion: 0.5, aesthetic: 0.6 });
const video = (id, n, start, end) => ({ id, kind: 'video', path: at(`v${n}.mp4`), taken_at: '2026-05-17T10:0' + n + ':00', duration: 20, start, end, analysis: { proxy: at(`v${n}.mp4`), candidates: [cand(2, 0.9), cand(8, 0.6), cand(15, 0.4)], shake: Array(20).fill(n * 0.6) } });
const photo = (id, n) => ({ id, kind: 'photo', path: at(`p${n}.jpg`), taken_at: '2026-05-17T11:0' + n + ':00', duration: 0, start: 0, end: 1.5 });
// an old session: no fields this version added
const session = { folder: dir, cuts: [video('A', 0, 2, 6), photo('B', 0), video('C', 1, 5, 9), photo('D', 1), photo('E', 2), video('F', 0, 12, 15), photo('G', 3)] };

const server = await createServer({ server: { port: 14233, strictPort: false, hmr: false, fs: { allow: [process.cwd(), dir] } }, logLevel: 'error' });
await server.listen();
const url = server.resolvedUrls.local[0];
const edge = spawn(process.env.EDGE ?? 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe', ['--headless=new', '--remote-debugging-port=0', '--mute-audio', '--autoplay-policy=no-user-gesture-required', '--no-first-run', `--user-data-dir=${at('edge')}`, 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
let ws;
try {
  const port = await new Promise((ok, no) => { let s = ''; edge.stderr.on('data', (d) => { const m = (s += d).match(/127\.0\.0\.1:(\d+)/); if (m) ok(m[1]); }); edge.on('error', no); setTimeout(() => no(Error('Edge did not start')), 20000).unref(); });
  const page = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).find((p) => p.type === 'page');
  ws = new WebSocket(page.webSocketDebuggerUrl);
  await new Promise((r) => ws.addEventListener('open', r));
  let n = 0;
  const waits = new Map(), errors = [];
  ws.addEventListener('message', (e) => { const m = JSON.parse(e.data); if (m.id) waits.get(m.id)?.(m); else if (m.method === 'Runtime.exceptionThrown') errors.push(m.params.exceptionDetails.exception?.description); else if (m.method === 'Runtime.consoleAPICalled' && m.params.type === 'error') errors.push(m.params.args.map((a) => a.value ?? a.description).join(' ')); });
  const cdp = (method, params = {}) => new Promise((ok, no) => { const t = setTimeout(() => no(Error(`no answer in 15 s: ${method} ${JSON.stringify(params).slice(0, 200)}`)), 15000); waits.set(++n, (m) => { clearTimeout(t); m.error ? no(Error(m.error.message)) : ok(m.result); }); ws.send(JSON.stringify({ id: n, method, params })); });
  const js = async (expression) => { const r = await cdp('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }); if (r.exceptionDetails) throw Error(r.exceptionDetails.exception?.description); return r.result.value; };
  const size = (width, height) => cdp('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false });
  const shot = async (name) => { if (shots) { await sleep(350); writeFileSync(join(shots, name + '.png'), Buffer.from((await cdp('Page.captureScreenshot')).data, 'base64')); } };
  const mouse = (type, [x, y], o = {}) => cdp('Input.dispatchMouseEvent', { type, x, y, button: type === 'mouseMoved' && !o.buttons ? 'none' : 'left', clickCount: 1, ...o });
  const mid = async (sel, i = 0) => { const p = await js(`(()=>{const r=document.querySelectorAll(${JSON.stringify(sel)})[${i}]?.getBoundingClientRect();return r&&[r.x+r.width/2,r.y+r.height/2]})()`); assert.ok(p, 'not on screen: ' + sel); return p; };
  const click = async (p, modifiers = 0) => { if (typeof p === 'string') p = await mid(p); await mouse('mouseMoved', p); await mouse('mousePressed', p, { modifiers }); await mouse('mouseReleased', p, { modifiers }); await sleep(80); };
  const drag = async (from, to) => { await mouse('mouseMoved', from); await mouse('mousePressed', from); for (let k = 1; k <= 8; k++) { await mouse('mouseMoved', from.map((v, j) => v + ((to[j] - v) * k) / 8), { buttons: 1 }); await sleep(16); } await mouse('mouseReleased', to); await sleep(120); };
  const key = async (key, code = key, modifiers = 0) => { const windowsVirtualKeyCode = { Delete: 46, Escape: 27, ' ': 32 }[key] ?? key.toUpperCase().charCodeAt(0); await cdp('Input.dispatchKeyEvent', { type: 'rawKeyDown', key, code, modifiers, windowsVirtualKeyCode }); await cdp('Input.dispatchKeyEvent', { type: 'keyUp', key, code, modifiers, windowsVirtualKeyCode }); await sleep(80); };
  const wait = async (expr, what = expr) => { for (let k = 0; k < 100; k++) { if (await js(expr).catch(() => false)) return sleep(250); await sleep(100); } throw Error('waited 10 s for ' + what); };
  const seen = (sel) => wait(`!!document.querySelector(${JSON.stringify(sel)})`, sel);
  const reload = async () => { await js('window.__old=1'); await cdp('Page.reload'); await wait(`!window.__old&&!!document.querySelector('.project')`, 'reload'); };
  const openProject = async () => { await click('.project'); await wait(`document.querySelectorAll('.strip .cut').length===7&&[...document.querySelectorAll('.pv > video')].every(v=>v.readyState>=2)&&!!document.querySelector('.thumbs')`, 'the session'); };
  const undo = () => key('z', 'KeyZ', 2);
  const ids = () => js(`__av.plan().map(c=>c.id.length>1?'+':c.id).join('')`);
  const lens = () => js(`__av.plan().map(c=>+(c.end-c.start).toFixed(2))`);
  const cur = () => js(`[...document.querySelectorAll('.strip .cut')].findIndex(c=>c.classList.contains('on'))`);
  const head = () => js(`parseFloat(document.querySelector('.tl .head').style.left)/100*__av.plan().reduce((s,c)=>s+c.end-c.start,0)`);
  const rect = (sel) => js(`(()=>{const r=document.querySelector(${JSON.stringify(sel)}).getBoundingClientRect();return {x:r.x,y:r.y,w:r.width,h:r.height}})()`);
  const toPlay = async (want) => { if ((await js(`document.querySelector('.pvbar > button').title.includes('일시정지')`)) !== want) await key(' ', 'Space'); };
  const near = (a, b, d, what) => assert.ok(Math.abs(a - b) <= d, `${what}: ${a} is not ${b} ±${d}`);

  await cdp('Runtime.enable'); await cdp('Page.enable');
  await cdp('Page.addScriptToEvaluateOnNewDocument', { source: `(()=>{
    const session=${JSON.stringify(JSON.stringify(session))};
    const answers={recent_projects:()=>[{folder:${JSON.stringify(dir)},cuts:7,duration:17,modified:1766000000000,missing:false,thumb:['photo',${JSON.stringify(at('p0.jpg'))},0],rendered:true,uploaded:false}],
      load_session:()=>session, save_session:(a)=>{window.__saved=a.json}, ai_engines:()=>[['claude','Claude',['sonnet']]], render_list:()=>[],
      taste_status:()=>({liked:3,disliked:1,version:1,can_rollback:false,evaluation:null}), strip:(a)=>[a.proxy.replace('.mp4','.jpg'),a.proxy.replace('.mp4','.png')], frames:(a)=>[a.proxy.replace('.mp4','.jpg'),14]};
    let id=0;
    window.__TAURI_INTERNALS__={metadata:{currentWindow:{label:'main'},currentWebview:{label:'main',windowLabel:'main'}},transformCallback:()=>++id,unregisterCallback(){},convertFileSrc:(p)=>'/@fs/'+p.replaceAll('\\\\','/'),
      invoke:async(c,a)=>answers[c]?answers[c](a):c.startsWith('plugin:event')?1:null};
    window.__TAURI_EVENT_PLUGIN_INTERNALS__={unregisterListener(){}};
  })()` });
  await size(1360, 860);
  await cdp('Page.navigate', { url });
  await seen('.project');

  // theme: the button switches and the choice survives a restart
  await js(`localStorage.setItem('theme','light')`); await reload();
  await shot('home-light');
  await click('.theme');
  await reload();
  assert.equal(await js(`document.documentElement.dataset.theme`), 'dark');
  await shot('home-dark');
  await click('.home > .link'); await shot('batch-dark');
  await js(`[...document.querySelectorAll('button')].find(b=>b.textContent==='닫기').click()`); await sleep(200);

  // an old session opens; the timeline spans the window along the bottom
  await openProject();
  assert.equal(await ids(), 'ABCDEFG');
  const tl = await rect('.timeline');
  assert.deepEqual([tl.x, tl.w], [0, 1360]);
  await shot('edit-dark');

  // text contrast in the dark theme (WCAG AA), and pure gray surfaces
  const colors = await js(`(()=>{const s=getComputedStyle(document.documentElement);return Object.fromEntries(['bg','card','line','soft','ink','sub','acc','red','green','amber','fill'].map(k=>[k,s.getPropertyValue('--'+k).trim()]))})()`);
  const rgb = (h) => (h.length === 4 ? [...h.slice(1)].map((x) => parseInt(x + x, 16)) : h.match(/\w\w/g).map((x) => parseInt(x, 16)));
  const lum = (h) => rgb(h).map((v) => ((v /= 255) <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4)).reduce((s, v, k) => s + v * [0.2126, 0.7152, 0.0722][k], 0);
  const ratio = (a, b) => { const [x, y] = [lum(a), lum(b)].sort((p, q) => q - p); return (x + 0.05) / (y + 0.05); };
  for (const g of ['bg', 'card', 'line', 'soft']) assert.equal(new Set(rgb(colors[g])).size, 1, g + ' is not gray');
  for (const t of ['ink', 'sub', 'acc', 'red', 'green', 'amber']) for (const b of ['bg', 'card']) assert.ok(ratio(colors[t], colors[b]) >= 4.5, `${t} on ${b}: ${ratio(colors[t], colors[b])}`);
  assert.ok(ratio('#ffffff', colors.fill) >= 4.5);

  // editing while the whole video plays: the frame on screen stays
  await click(await mid('.strip .cut', 2)); await toPlay(true); await sleep(900);
  assert.equal(await cur(), 2);
  let h = await head();
  assert.ok(h > 5.6, 'it plays: ' + h);
  const quick = async (card, what) => { const p = await mid('.strip .cut', card); await mouse('mouseMoved', p); await sleep(60); await click(await mid(`.strip .cut:nth-child(${card + 1}) .cutacts button[title="${what}"]`)); };
  h = await head(); await quick(0, '삭제'); // a 4 s cut before the playing one
  assert.equal(await ids(), 'BCDEFG'); assert.equal(await cur(), 1); near(await head(), h - 4, 1, 'head after deleting an earlier cut');
  h = await head(); await undo(); assert.equal(await ids(), 'ABCDEFG'); near(await head(), h + 4, 1, 'head after undo');
  await toPlay(false); await click(await mid('.strip .cut', 2)); await click(await mid('.strip .cut', 1)); await click(await mid('.strip .cut', 2)); await toPlay(true);
  h = await head(); await drag(await mid('.strip .cut', 2), (await mid('.strip .cut', 0)).map((v, k) => v - (k ? 0 : 50)));
  assert.equal(await ids(), 'CABDEFG'); assert.equal(await cur(), 0); near(await head(), h - 5.5, 1.2, 'head after moving the playing cut');
  assert.ok(await js(`document.querySelector('.pvbar > button').title.includes('일시정지')`), 'still playing');
  await undo(); await toPlay(false);
  await click(await mid('.strip .cut', 2)); await quick(2, '복제');
  assert.equal(await ids(), 'ABC+DEFG'); assert.equal(await cur(), 2); await undo();
  // trimming while it plays: the cut gets shorter, the picture does not jump
  await click(await mid('.strip .cut', 1)); await click(await mid('.strip .cut', 2)); await toPlay(true); await sleep(1200);
  h = await head(); await key('w', 'KeyW'); const cut = (await lens())[2]; assert.ok(cut >= 0.5 && cut < 3.9, 'trimmed to ' + cut); near(await head(), h, 1, 'head after W'); await toPlay(false); await undo();
  // the source bar of a video shows the original without leaving the screen
  await click(await mid('.strip .cut', 1)); await click(await mid('.strip .cut', 2)); await click('.track'); await sleep(500);
  assert.ok(await js(`!!document.querySelector('.peek')`)); await shot('source-peek');
  await key('Escape'); assert.ok(await js(`!document.querySelector('.peek')`)); near(await head(), 5.5, 0.2, 'head after the peek');
  await key('w', 'KeyW'); assert.equal((await lens())[2], 4, 'W at the first frame is refused');

  // multi-select: Ctrl, Shift; one undo per batch edit
  await click(await mid('.strip .cut', 0)); await click(await mid('.strip .cut', 2), 2); await click(await mid('.strip .cut', 5), 2);
  assert.equal(await js(`document.querySelectorAll('.strip .cut.pick').length`), 3);
  await mouse('mouseMoved', [700, 300]); await shot('multi-select');
  await js(`(()=>{const e=document.querySelector('.lens input');e.focus();Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set.call(e,'9')})()`); await key('Enter');
  assert.deepEqual(await lens(), [9, 1.5, 9, 1.5, 1.5, 8, 1.5], 'F can only reach its source end'); await js(`document.activeElement.blur()`);
  await undo(); assert.deepEqual(await lens(), [4, 1.5, 4, 1.5, 1.5, 3, 1.5]);
  await click('.picks button[title="뒤로"]'); assert.equal(await ids(), 'BADCEGF'); await undo(); assert.equal(await ids(), 'ABCDEFG');
  await drag(await mid('.strip .cut', 2), (await mid('.strip .cut', 1)).map((v, k) => v + (k ? 0 : 50))); assert.equal(await ids(), 'BACFDEG'); await undo();
  await key('Delete'); assert.equal(await ids(), 'BDEG'); await undo(); assert.equal(await ids(), 'ABCDEFG');
  await key('Escape'); await click(await mid('.strip .cut', 1)); await click(await mid('.strip .cut', 3), 8);
  assert.equal(await js(`[...document.querySelectorAll('.strip .cut')].map(c=>+c.classList.contains('pick')).join('')`), '0111000');
  await key('Escape');
  const bar = await rect('.tl'); await click([bar.x + bar.w * 0.1, bar.y + 20], 2); // Ctrl on the timeline picks too
  assert.equal(await js(`document.querySelectorAll('.tl .pick').length`), 2, 'with the cut clicked before'); await key('Escape');
  // the timeline's own quick buttons, and a boundary drag
  await mouse('mouseMoved', [bar.x + bar.w * 0.1, bar.y + 40]); await sleep(60); await shot('timeline-hover');
  await click('.tl .cutacts button[title="복제"]'); assert.equal(await ids(), 'A+BCDEFG'); await undo();
  const edgeX = bar.x + (bar.w * 4) / 17; await drag([edgeX, bar.y + 30], [edgeX - 60, bar.y + 30]);
  assert.ok((await lens())[0] < 3.5); await undo(); assert.equal((await lens())[0], 4);

  // panel sizes: drag, keep over a restart, hold in the smallest window
  const before = { grid: (await rect('.strip')).w, tl: tl.h, stage: (await rect('.screen')).h };
  const s0 = await mid('.splitter.x'); await drag(s0, [s0[0] + 120, s0[1]]);
  const s1 = await mid('.timeline .splitter'); await drag(s1, [s1[0], s1[1] - 70]);
  const s2 = await mid('.panel .splitter'); await drag(s2, [s2[0], s2[1] - 60]);
  const sizes = async () => [(await rect('.strip')).w, (await rect('.timeline')).h, (await rect('.screen')).h];
  const after = await sizes();
  near(after[0], before.grid + 120, 3, 'grid'); near(after[1], before.tl + 70, 3, 'timeline'); assert.ok(after[2] < before.stage - 60);
  await shot('edit-resized');
  await reload(); await openProject();
  (await sizes()).forEach((v, k) => near(v, after[k], 2, 'kept size ' + k));
  await size(1000, 640); await sleep(300);
  const box = await js(`(()=>{const q=(s)=>document.querySelector(s).getBoundingClientRect();const f=q('footer'),p=q('.panel'),s=q('.stage'),t=q('.timeline');return {w:document.documentElement.scrollWidth,foot:f.bottom,panel:p.width,stage:s.height,over:p.bottom-t.top}})()`);
  assert.ok(box.w <= 1000 && box.foot <= 641 && box.panel > 400 && box.stage > 80 && box.over <= 1, JSON.stringify(box));
  await shot('edit-small');
  await size(1360, 860); await click('header .theme'); await shot('edit-light');
  await click('header .tools button[title="더 보기"]'); await shot('menu-light'); await key('Escape'); await click('header .theme');
  await click('header .tools button[title="더 보기"]'); await shot('menu-dark'); await key('Escape');
  await js(`[...document.querySelectorAll('header button')].find(b=>b.textContent==='비교').click()`); await seen('dialog.choices'); await shot('choices-dark');
  assert.deepEqual(errors, []);
  console.log('edit screen ok');
} finally {
  ws?.send(JSON.stringify({ id: 1e9, method: 'Browser.close' }));
  await Promise.race([new Promise((r) => edge.on('exit', r)), sleep(5000)]); edge.kill(); await server.close();
  try { rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 300 }); } catch { console.warn('left behind: ' + dir); }
}
process.exit(process.exitCode ?? 0);
