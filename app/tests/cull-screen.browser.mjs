// The start screen's shooting folder list and the photo culling screen in a hidden Edge with made-up photos and mock Tauri answers (no app window, no user files).
// Run through `npm run test:ui [screenshot folder]`. Needs ffmpeg on PATH and Edge (or EDGE=path).
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { mkdtempSync, mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createServer } from 'vite';

const shots = process.argv[2] && resolve(process.argv[2]);
if (shots) mkdirSync(shots, { recursive: true });
const dir = mkdtempSync(join(tmpdir(), 'av-cull-')), at = (f) => join(dir, f).replaceAll('\\', '/');
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// six photos: a group of three (2 is the pick), a junk photo, two singles
const looks = ['gradients=s=1200x800:seed=1:n=4', 'gradients=s=1200x800:seed=2:n=4', 'gradients=s=1200x800:seed=3:n=4', 'color=c=0x101010:s=1200x800', 'testsrc2=s=1200x800', 'gradients=s=800x1200:seed=9:n=3'];
looks.forEach((l, n) => execFileSync('ffmpeg', ['-v', 'error', '-y', '-f', 'lavfi', '-i', l, '-frames:v', '1', at(`DSC${n}.JPG`)]));
const photo = (n, auto, group, size, best, why = '', reasons = []) => ({ key: at(`DSC${n}.JPG`), files: n === 4 ? [at(`DSC${n}.ARW`), at(`DSC${n}.JPG`)] : [at(`DSC${n}.JPG`)], view: at(`DSC${n}.JPG`), thumb: at(`DSC${n}.JPG`), taken_at: `2026-05-17 10:0${n}:00`, auto, reasons, mark: null, group, size, best, why, edited: false, exported: false });
// the shooting folder's day folders as overview::list gives them; the first one is the folder whose photos are picked
const day = (folder, name, videos, seconds, photos, five, state, todo) => ({ folder, name, videos, seconds, photos, five, state, todo, cover: at('DSC0.JPG') });
const days = [day(dir, '260517', 3, 754, 6, 2, 'editing', true), day(at('260516'), '260516', 0, 0, 40, 0, 'none', false), day(at('2026-05-10'), '2026-05-10', 2, 95, 12, 1, 'uploaded', false), day(at('260509'), '260509', 1, 30, 0, 0, 'rendered', true)];
const scan = { photos: [photo(0, 4, 0, 3, false), photo(1, 3, 0, 3, false), photo(2, 5, 0, 3, true, '가장 선명 · 구도·색 점수 최고'), photo(3, 1, 1, 1, true, '', ['실수로 찍힘', '너무 어두움']), photo(4, 4, 2, 1, true), photo(5, 3, 3, 1, true)], learned: 0, taste: false, export: at('export') };

const server = await createServer({ server: { port: 14243, strictPort: false, hmr: false, fs: { allow: [process.cwd(), dir] } }, logLevel: 'error' });
await server.listen();
await server.warmupRequest('/src/main.tsx'); await server.waitForRequestsIdle();
// --guest: see edit-screen.browser.mjs (a signed-in profile opens tabs over the page under test)
const edge = spawn(process.env.EDGE ?? 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe', ['--headless=new', '--guest', '--remote-debugging-port=0', '--no-first-run', `--user-data-dir=${at('edge')}`, 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
let ws;
try {
  const port = await new Promise((ok, no) => { let s = ''; edge.stderr.on('data', (d) => { const m = (s += d).match(/127\.0\.0\.1:(\d+)/); if (m) ok(m[1]); }); edge.on('error', no); setTimeout(() => no(Error('Edge did not start')), 20000).unref(); });
  const page = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).find((p) => p.type === 'page');
  ws = new WebSocket(page.webSocketDebuggerUrl);
  await new Promise((r) => ws.addEventListener('open', r));
  let n = 0;
  const waits = new Map(), errors = [];
  ws.addEventListener('message', (e) => { const m = JSON.parse(e.data); if (m.id) waits.get(m.id)?.(m); else if (m.method === 'Runtime.exceptionThrown') errors.push(m.params.exceptionDetails.exception?.description); else if (m.method === 'Runtime.consoleAPICalled' && m.params.type === 'error') errors.push(m.params.args.map((a) => a.value ?? a.description).join(' ')); });
  const cdp = (method, params = {}) => new Promise((ok, no) => { const t = setTimeout(() => no(Error(`no answer in 15 s: ${method}`)), 15000); waits.set(++n, (m) => { clearTimeout(t); m.error ? no(Error(m.error.message)) : ok(m.result); }); ws.send(JSON.stringify({ id: n, method, params })); });
  const js = async (expression) => { const r = await cdp('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }); if (r.exceptionDetails) throw Error(r.exceptionDetails.exception?.description); return r.result.value; };
  const shot = async (name) => { if (shots) { await js(`Promise.all([...document.images].map(i=>i.decode().catch(()=>{})))`); await sleep(300); writeFileSync(join(shots, name + '.png'), Buffer.from((await cdp('Page.captureScreenshot')).data, 'base64')); } };
  const key = async (key, code = key) => { const windowsVirtualKeyCode = { ArrowRight: 39, ArrowLeft: 37, ArrowDown: 40, ArrowUp: 38 }[key] ?? key.toUpperCase().charCodeAt(0); await cdp('Input.dispatchKeyEvent', { type: 'rawKeyDown', key, code, windowsVirtualKeyCode }); await cdp('Input.dispatchKeyEvent', { type: 'keyUp', key, code, windowsVirtualKeyCode }); await sleep(80); };
  const wait = async (expr, what = expr) => { for (let k = 0; k < 100; k++) { if (await js(expr).catch(() => false)) return sleep(150); await sleep(100); } throw Error('waited 10 s for ' + what); };
  const press = (text) => js(`[...document.querySelectorAll('button')].find(b=>b.textContent.trim().startsWith(${JSON.stringify(text)})).click()`);
  const on = () => js(`[...document.querySelectorAll('.film button')].findIndex(b=>b.classList.contains('on'))`);
  const badges = () => js(`[...document.querySelectorAll('.film .badge')].map(b=>(b.classList.contains('out')?'x':b.classList.contains('mine')?'m':'a')+b.textContent).join(' ')`);
  const calls = (c) => js(`window.__calls.filter(x=>x[0]===${JSON.stringify(c)}).map(x=>x[1])`);

  await cdp('Runtime.enable'); await cdp('Page.enable');
  await cdp('Page.addScriptToEvaluateOnNewDocument', { source: `(()=>{
    const scan=${JSON.stringify(scan)};
    // the sidecars as RapidRAW and this app see them: key -> mark
    window.__side={}; window.__calls=[];
    const answers={recent_projects:()=>[], shoot_days:()=>${JSON.stringify(days)}, shoot_thumb:(a)=>a.file, ai_engines:()=>[], render_list:()=>[], taste_status:()=>({liked:0,disliked:0,version:0,can_rollback:false,evaluation:null}),
      'plugin:dialog|open':()=>${JSON.stringify(dir)},
      cull_scan:()=>({...scan,photos:scan.photos.map(p=>({...p,mark:__side[p.key]??null}))}),
      cull_rate:(a)=>{const m=a.rating||a.rejected?{rating:a.rating,rejected:a.rejected}:null; if(m)__side[a.files[0]]=m; else delete __side[a.files[0]]},
      cull_marks:(a)=>a.shots.map(f=>[__side[f[0]]??null,false]),
      cull_open:(a)=>a.files.length,
      cull_export:()=>({made:2,same:0,removed:0,kept:[],failed:[],dir:scan.export})};
    let id=0;
    window.__TAURI_INTERNALS__={metadata:{currentWindow:{label:'main'},currentWebview:{label:'main',windowLabel:'main'}},transformCallback:()=>++id,unregisterCallback(){},convertFileSrc:(p)=>'/@fs/'+p.replaceAll('\\\\','/'),
      invoke:async(c,a)=>{__calls.push([c,a]);return answers[c]?answers[c](a):c.startsWith('plugin:event')?1:null}};
    window.__TAURI_EVENT_PLUGIN_INTERNALS__={unregisterListener(){}};
  })()` });
  await cdp('Emulation.setDeviceMetricsOverride', { width: 1360, height: 860, deviceScaleFactor: 1, mobile: false });
  await cdp('Emulation.setFocusEmulationEnabled', { enabled: true });
  await js(`localStorage.setItem('theme','light')`).catch(() => {});
  await cdp('Page.navigate', { url: server.resolvedUrls.local[0] });
  await wait(`!!document.querySelector('.home .row')`, 'the start screen');
  await js(`localStorage.setItem('theme','light');localStorage.removeItem('cullSort')`); await cdp('Page.reload'); await wait(`!!document.querySelector('.home .row')`);

  // start screen: register the shooting folder → its day folders, the ones to edit marked
  await press('촬영 폴더 등록');
  await wait(`document.querySelectorAll('.day').length===4`, 'the day folders');
  assert.deepEqual(await js(`[...document.querySelectorAll('.day')].map(r=>r.querySelector('b').textContent+(r.classList.contains('todo')?'*':'')+' '+[...r.querySelectorAll('.dayOpen span')].map(s=>s.textContent).join('|'))`),
    ['260517* 3 · 12:34|6|2|편집 중', '260516 0|40|0|편집 안 함', '2026-05-10 2 · 1:35|12|1|업로드함', '260509* 1 · 0:30|0|0|렌더함']);
  assert.equal(await js(`localStorage.getItem('shootRoot')`), dir, 'kept for the next start');
  await wait(`document.querySelectorAll('.day img').length===4`, 'the thumbnails');
  await shot('home-days-light');
  await press('편집할 것 2'); assert.equal(await js(`document.querySelectorAll('.day').length`), 2, 'only the folders to edit');
  await js(`document.querySelector('.home > .theme').click()`); await shot('home-days-dark');
  await js(`document.querySelector('.home > .theme').click()`);
  await press('편집할 것 2'); assert.equal(await js(`document.querySelectorAll('.day').length`), 4);
  // several folders → the batch screen starts with them
  await js(`document.querySelectorAll('.day input')[0].click()`); await js(`document.querySelectorAll('.day input')[3].click()`);
  await press('2개 일괄 편집'); await wait(`document.querySelectorAll('.batchRow').length===2`, 'the batch queue');
  assert.deepEqual(await js(`[...document.querySelectorAll('.batchRow b')].map(b=>b.title)`), [dir, at('260509')]);
  await press('닫기'); await wait(`document.querySelectorAll('.day').length===4`, 'back to the list');

  // a day folder's star button → its photos, best first
  await js(`document.querySelector('.day .icon').click()`);
  await wait(`document.querySelectorAll('.film button').length===6`, 'the photos');
  assert.equal(await badges(), 'a5 a4 a4 a3 a3 a1', 'score order, automatic stars outlined');
  assert.equal(await js(`document.querySelector('.info .stars').classList.contains('auto')&&document.querySelector('.info .stars em').textContent`), '자동');
  assert.ok(await js(`document.querySelector('.info .why.best').textContent.includes('가장 선명')`), 'why it is the pick');
  await shot('cull-light');

  // keys: 5 stars it (a person's: filled) and moves on; X rejects; 0 hands it back to the automatic score
  await key('5'); assert.equal(await on(), 1);
  assert.deepEqual(await calls('cull_rate'), [{ folder: dir, files: [at('DSC2.JPG')], rating: 5, rejected: false }]);
  await key('x'); assert.equal(await badges(), 'm5 x a4 a3 a3 a1');
  await key('ArrowLeft'); await key('ArrowLeft'); await key('2'); assert.equal(await badges(), 'm2 x a4 a3 a3 a1', 'a person\'s 2 beats the automatic 5');
  await key('ArrowLeft'); await key('ArrowLeft'); await key('0'); assert.equal(await badges(), 'a5 x a4 a3 a3 a1');
  assert.equal((await calls('cull_rate')).at(-1).rating, 0);

  // stars given in RapidRAW come back by themselves
  await js(`__side[${JSON.stringify(at('DSC5.JPG'))}]={rating:5,rejected:false}`);
  await wait(`document.querySelectorAll('.film .badge')[3].classList.contains('mine')`, 'the RapidRAW star');

  // the group side by side, keys still rate
  await key('ArrowLeft'); await key('ArrowLeft'); await key('ArrowLeft'); await key('ArrowLeft'); await key('ArrowLeft');
  assert.equal(await on(), 0);
  await key('c'); await wait(`document.querySelectorAll('.compare figure').length===3`, 'compare');
  await shot('cull-compare');
  await key('c'); await wait(`!document.querySelector('.compare')`);

  // RapidRAW gets the 5-star photos; export reports
  await key('5');
  await press('RapidRAW로 편집');
  assert.deepEqual((await calls('cull_open')).at(-1).files, [at('DSC2.JPG'), at('DSC5.JPG')]);
  await press('내보내기'); await wait(`!!document.querySelector('.sync')`, 'the export report');
  assert.ok(await js(`document.querySelector('.sync').textContent.includes('내보냄 2')`));
  await js(`document.querySelector('.sync').click()`);

  // time order and the dark theme
  await press('시간순'); assert.equal(await js(`document.querySelectorAll('.film .newgroup').length`), 3, 'gaps between groups');
  await js(`document.querySelector('header .theme').click()`); await shot('cull-dark');
  assert.equal(await js(`document.documentElement.dataset.theme`), 'dark');
  // the editor takes over the folder
  await press('영상 만들기'); await wait(`!document.querySelector('.cull')`, 'the editor');
  assert.deepEqual(errors, []);
  console.log('cull screen ok');
} finally {
  ws?.send(JSON.stringify({ id: 1e9, method: 'Browser.close' }));
  await Promise.race([new Promise((r) => edge.on('exit', r)), sleep(5000)]); edge.kill(); await server.close();
  try { rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 300 }); } catch { console.warn('left behind: ' + dir); }
}
process.exit(process.exitCode ?? 0);
