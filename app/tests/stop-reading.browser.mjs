// Leaving a folder while it is read: the way back, no late results, no trace in the saved edits. Hidden Edge, made-up sources and
// mock Tauri answers that the test holds back and lets go (no app window, no user files). Run through `npm run test:ui [screenshot folder]`.
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { copyFileSync, mkdtempSync, mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createServer } from 'vite';

const shots = process.argv[2] && resolve(process.argv[2]);
if (shots) mkdirSync(shots, { recursive: true });
const dir = mkdtempSync(join(tmpdir(), 'av-stop-')), at = (f) => join(dir, f).replaceAll('\\', '/');
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const ff = (...a) => execFileSync('ffmpeg', ['-v', 'error', '-y', ...a]);
ff('-f', 'lavfi', '-i', 'testsrc2=s=320x180:r=24:d=6', '-g', '12', at('v.mp4'));
[1, 2, 3].forEach((n) => ff('-f', 'lavfi', '-i', `gradients=s=1200x800:seed=${n}:n=4`, '-frames:v', '1', at(`p${n}.jpg`)));
['v1', 'v2'].forEach((v) => copyFileSync(at('v.mp4'), at(v + '.mp4')));
const [A, B, C, D] = ['260517', '260518', '260519', '260520'].map(at);
const media = (f, k, kind = 'photo') => ({ id: `${f}-${k}`, kind, path: at(kind === 'video' ? 'v.mp4' : `p${k}.jpg`), taken_at: `2026-05-1${f} 10:0${k}:00`, duration: kind === 'video' ? 6 : 2, excluded: false });
const sources = { [A]: [media(7, 1), media(7, 2), media(7, 3, 'video')], [B]: [media(8, 2)], [C]: [media(9, 3)],
  [D]: [media(9, 1), ...[1, 2].map((k) => ({ ...media(9, 1, 'video'), id: 'v' + k, path: at(`v${k}.mp4`), taken_at: `2026-05-20 11:0${k}:00` }))] };
const day = (folder) => ({ folder, folders: [folder], set: null, bundle: null, name: folder.split('/').pop(), videos: 1, seconds: 6, photos: 2, five: 0, state: 'none', todo: false, cover: at('p1.jpg') });
const cand = { start: 1, end: 3.5, score: 0.9, audio: 0.5, motion: 0.5 };

const server = await createServer({ server: { port: 14253, strictPort: false, hmr: false, fs: { allow: [process.cwd(), dir] } }, logLevel: 'error' });
await server.listen();
await server.warmupRequest('/src/main.tsx'); await server.waitForRequestsIdle();
// --guest: see edit-screen.browser.mjs
const edge = spawn(process.env.EDGE ?? 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe', ['--headless=new', '--guest', '--remote-debugging-port=0', '--mute-audio', '--no-first-run', `--user-data-dir=${at('edge')}`, 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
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
  const shot = async (name) => { if (shots) { await sleep(500); writeFileSync(join(shots, name + '.png'), Buffer.from((await cdp('Page.captureScreenshot')).data, 'base64')); } };
  const esc = async () => { for (const type of ['rawKeyDown', 'keyUp']) await cdp('Input.dispatchKeyEvent', { type, key: 'Escape', code: 'Escape', windowsVirtualKeyCode: 27 }); };
  const wait = async (expr, what = expr, tries = 100) => { let seen = ''; for (let k = 0; k < tries; k++) { if (await js(expr).catch((e) => { seen = e.message; })) return sleep(100); await sleep(100); } throw Error('waited too long for ' + what + ' ' + seen + ' ' + await js('document.body.innerText.slice(0,300)') + (errors.length ? '; page errors: ' + errors.join(' | ').slice(0, 1500) : '')); };
  const press = (text) => js(`(()=>{const b=[...document.querySelectorAll('button')].find(b=>b.textContent.trim().startsWith(${JSON.stringify(text)}));if(!b)throw Error('no button '+${JSON.stringify(text)});if(b.disabled)throw Error('disabled');b.click()})()`);
  const calls = (c) => js(`__calls.filter(x=>x[0]===${JSON.stringify(c)}).map(x=>x[1])`);
  const home = () => wait(`document.querySelectorAll('.day').length===4&&!document.querySelector('header')`, 'the start screen');
  const openDay = (k) => js(`document.querySelectorAll('.dayOpen')[${k}].click()`);
  const plan = () => js(`__av.plan().map(c=>c.id).join()`);
  const saved = () => js(`Object.keys(localStorage).filter(k=>k.startsWith('saved ')).map(k=>k.slice(6)).join()`);
  // hold back a command's answers (`path`: only about that file); `release` lets them come (late), as results or as errors
  const hold = (c, path) => js(`(__hold[${JSON.stringify(c)}]=${path ? JSON.stringify(path) : true},0)`);
  const release = (c, error = false) => js(`(()=>{__hold[${JSON.stringify(c)}]=false;const l=__held.filter(h=>h.c===${JSON.stringify(c)});__held=__held.filter(h=>h.c!==${JSON.stringify(c)});l.forEach(h=>${error}?h.no('늦은 오류'):h.ok());return l.length})()`);
  const held = (c) => wait(`__held.some(h=>h.c===${JSON.stringify(c)})`, c + ' under way');
  // the job of the last call of `c` is the one `read_cancel` named
  const stopped = async (c) => { const job = (await calls(c)).at(-1).job, last = (await calls('read_cancel')).at(-1); assert.ok(job); assert.equal(last?.job, job, `${c} is told to stop`); return last; };

  await cdp('Runtime.enable'); await cdp('Page.enable');
  await cdp('Page.addScriptToEvaluateOnNewDocument', { source: `(()=>{
    window.__calls=[]; window.__hold={}; window.__held=[]; window.__heard={}; window.__sets={}; window.__say='Yes';
    const sources=${JSON.stringify(sources)}, name=(k)=>k.split('/').pop();
    const info=(k)=>{const s=__sets[k];if(k.startsWith('set:')&&!s)throw '묶음을 찾지 못했어요';return s?{name:'묶음',set:true,folders:s,missing:[]}:{name:name(k),set:false,folders:[k],missing:[]}};
    const saved=(f)=>localStorage.getItem('saved '+f);
    const answers={set_open:(a)=>{__sets['set:1']=a.folders;return {id:'set:1'}}, project_info:(a)=>info(a.folder), set_update:(a)=>{__sets[a.folder]=a.folders;return info(a.folder)}, missing_files:()=>[], outside:()=>[],
      read_cancel:(a)=>{if(a.opened?.startsWith('set:')&&!saved(a.opened))delete __sets[a.opened]},
      scan:(a)=>(a.only??info(a.folder).folders).flatMap(f=>sources[f]), save_session:(a)=>localStorage.setItem('saved '+JSON.parse(a.json).folder,a.json), load_session:(a)=>saved(a.folder), batch_session:(a)=>null,
      analyze:()=>({proxy:${JSON.stringify(at('v.mp4'))},candidates:[${JSON.stringify(cand)}],shake:[]}), transcribe:()=>[], clip_onsets:()=>[], protect:(a)=>[a.start,a.end], analyze_beats:()=>({beats:[],downbeats:[],bpm:90,regular:false,manual:false,length:60}), strip:()=>['',''], frames:()=>['',14],
      recent_projects:()=>Object.keys(localStorage).filter(k=>k.startsWith('saved ')).map(k=>{const d=JSON.parse(localStorage.getItem(k));return {folder:d.folder,name:name(d.folder),folders:[d.folder],cuts:d.cuts.length,duration:9,modified:1766000000000,missing:false,thumb:null,rendered:false,uploaded:false}}),
      shoot_days:()=>${JSON.stringify([A, B, C, D].map(day))}, shoot_thumb:(a)=>a.file, ai_engines:()=>[], render_list:()=>[], taste_status:()=>({liked:0,disliked:0,version:0,can_rollback:false,evaluation:null}),
      'plugin:dialog|open':()=>window.__pick, 'plugin:dialog|message':()=>__say, forget_project:(a)=>localStorage.removeItem('saved '+a.folder),
      cull_scan:(a)=>({photos:sources[a.folder].filter(m=>m.kind==='photo').map((m,k)=>({key:m.path+k,files:[m.path],view:m.path,thumb:m.path,taken_at:m.taken_at,auto:3,reasons:[],mark:null,group:k,size:1,best:true,why:'',edited:false,exported:false})),learned:0,taste:false,export:''}), cull_marks:(a)=>a.shots.map(()=>[null,false])};
    let id=0; const cbs={};
    window.__emit=(e,payload)=>(__heard[e]??[]).forEach(h=>cbs[h]?.({event:e,id:0,payload}));
    window.__TAURI_INTERNALS__={metadata:{currentWindow:{label:'main'},currentWebview:{label:'main',windowLabel:'main'}},transformCallback:(f)=>{cbs[++id]=f;return id},unregisterCallback(k){delete cbs[k]},convertFileSrc:(p)=>'/@fs/'+p.replaceAll('\\\\','/'),
      invoke:async(c,a)=>{__calls.push([c,a]);if(c==='plugin:event|listen'){(__heard[a.event]??=[]).push(a.handler);return a.handler}
        if(__hold[c]===true||(__hold[c]&&__hold[c]===a.path))await new Promise((ok,no)=>__held.push({c,ok,no})); return answers[c]?answers[c](a):null}};
    window.__TAURI_EVENT_PLUGIN_INTERNALS__={unregisterListener(){}};
  })()` });
  await cdp('Emulation.setDeviceMetricsOverride', { width: 1360, height: 860, deviceScaleFactor: 1, mobile: false });
  await cdp('Emulation.setFocusEmulationEnabled', { enabled: true });
  await cdp('Page.navigate', { url: server.resolvedUrls.local[0] });
  await wait(`!!document.querySelector('.home .row')`, 'the first start', 400);
  await js(`localStorage.clear();localStorage.setItem('theme','light');localStorage.setItem('shootRoot',${JSON.stringify(dir)})`);
  await cdp('Page.reload'); await home();

  // the folder is being read: the back button is there; it leads straight to the start screen and tells the backend
  await hold('scan'); await openDay(0); await held('scan'); await wait(`!!document.querySelector('.reading')`);
  await shot('reading-light'); await js(`document.querySelector('header .theme').click()`); await shot('reading-dark'); await js(`document.querySelector('header .theme').click()`);
  await press('뒤로'); await home();
  assert.equal((await stopped('scan')).opened, A);
  // another folder at once, while the first one's answer is still out: only the second one shows, also after the late answer
  await js(`__hold.scan=false`); await openDay(1); await wait(`__av.plan().length===1`, 'the second folder');
  assert.equal(await release('scan'), 1); await sleep(300);
  assert.equal(await plan(), '8-2'); assert.ok(await js(`document.querySelector('header .pick').textContent.startsWith('260518')`));
  await wait(`!!localStorage.getItem(${JSON.stringify('saved ' + B)})`, 'its autosave');
  await js(`document.querySelector('header .icon').click()`); await home();

  // while it is analyzed (the photos already show): Esc leaves too, nothing was saved, and late results and errors stay out
  await hold('analyze'); await openDay(0); await held('analyze'); await wait(`document.querySelectorAll('.strip .cut').length===3`, 'the photos');
  assert.ok(await js(`document.querySelector('.status').textContent.startsWith('분석 0/1')`));
  await shot('analyzing-light'); await js(`document.querySelector('header .theme').click()`); await shot('analyzing-dark'); await js(`document.querySelector('header .theme').click()`);
  await sleep(1300); // longer than the autosave waits
  await esc(); await home(); await stopped('analyze');
  assert.equal(await saved(), B, 'no saved edit of the stopped folder');
  assert.equal(await js(`document.querySelectorAll('.project').length`), 1);
  const before = (await calls('transcribe')).length;
  await release('analyze', true); await sleep(300);
  assert.equal(await js(`document.querySelector('.home .err')`), null, 'no late error on the start screen');
  assert.equal((await calls('transcribe')).length, before, 'nothing goes on behind it');

  // the very last answer of a folder comes late, with another folder open: that one is not touched (a busy left on would lock it)
  await release('analyze'); await hold('clip_onsets'); await openDay(0); await held('clip_onsets'); await press('뒤로'); await home();
  await openDay(1); await wait(`!document.querySelector('.back')&&__av.plan().length===1`, 'the second folder again');
  assert.equal(await release('clip_onsets'), 1); await sleep(300);
  assert.deepEqual([await plan(), await js(`!document.querySelector('.status')&&!document.querySelector('header .icon').disabled`)], ['8-2', true]);
  await js(`document.querySelector('header .icon').click()`); await home();

  // analyzing a saved edit from scratch, stopped: the edit is as it was, and opens again
  await release('analyze'); await openDay(0); await wait(`!document.querySelector('.back')&&__av.plan().length===3`, 'the whole folder');
  await js(`document.querySelectorAll('.strip .cut')[1].querySelector('.cutacts button[title="삭제"]').click()`); await wait(`!!document.querySelector('.savestate.saved')`, 'the save');
  const edit = await js(`localStorage.getItem(${JSON.stringify('saved ' + A)})`);
  const fresh = async () => { await js(`document.querySelector('header .pick').click()`); await sleep(100); await press('처음부터 다시 분석'); };
  await hold('analyze'); await fresh(); await held('analyze'); await sleep(1300);
  // a cut changed meanwhile is saved over it, the edit before kept as a version. Leaving asks: stay, or put the earlier edit back
  await js(`document.querySelectorAll('.strip .cut')[0].querySelector('.cutacts button[title="삭제"]').click()`);
  await wait(`localStorage.getItem(${JSON.stringify('saved ' + A)})!==${JSON.stringify(edit)}`, 'the save while reading');
  const kept = (await calls('version_add')).at(-1).version; assert.deepEqual([kept.folder, kept.cuts.map((c) => c.id)], [A, JSON.parse(edit).cuts.map((c) => c.id)]);
  await js(`__say='계속 편집'`); await press('뒤로'); await sleep(300); assert.ok(await js(`!!document.querySelector('.back')`), 'stays');
  await js(`__say='버리기'`); await press('뒤로'); await home(); await sleep(1300);
  assert.equal(await js(`localStorage.getItem(${JSON.stringify('saved ' + A)})`), edit, 'the saved edit is untouched');
  await release('analyze'); await openDay(0); await wait(`!document.querySelector('.back')&&__av.plan().length===2`, 'the edit again');
  assert.equal(await plan(), JSON.parse(edit).cuts.map((c) => c.id).join());

  await js(`document.querySelector('header .icon').click()`); await home();

  // cuts changed while the folder is still read. Merely opened, it saves nothing; from the first change on it does
  const doc = () => js(`JSON.parse(localStorage.getItem(${JSON.stringify('saved ' + D)}))`), spans = (d) => d.cuts.map((c) => [c.path.slice(-6, -4), c.start, c.end, !!c.onsets]);
  const reads = async () => (await calls('analyze')).map((a) => a.path.slice(-6, -4)).join();
  const cut = (k, title) => js(`document.querySelectorAll('.strip .cut')[${k}].querySelector('.cutacts button[title="${title}"]').click()`);
  const done = () => wait(`!document.querySelector('.back')&&!!document.querySelector('.savestate.saved')`, 'the reading and the save');
  await hold('analyze', at('v2.mp4')); await openDay(3); await held('analyze'); await wait(`!!__av.plan()[1]?.onsets`, 'the first video');
  await sleep(1300); assert.equal(await doc(), null, 'only opened: not saved');
  // the video not read yet: copied, and the copy cut shorter (Q at the play position is for played videos, so by its slider)
  await cut(0, '삭제'); await cut(0, '고정'); await cut(1, '복제'); await js(`__av.setSel(2)`); await sleep(100);
  await js(`(()=>{const s=[...document.querySelectorAll('.inspect input[type=range]')].at(-1);Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set.call(s,'2');s.dispatchEvent(new Event('input',{bubbles:true}))})()`);
  await wait(`!!document.querySelector('.savestate.saved')`, 'the save while reading');
  const half = await doc();
  assert.deepEqual([spans(half), half.todo], [[['v1', 1, 3.5, true], ['v2', 0, 2.5, false], ['v2', 0, 2, false]], [at('v2.mp4')]]);
  // the app is closed right there. Opened again it reads on, with that one video; one that fails is still left to read
  await cdp('Page.reload'); await home(); await hold('analyze'); await openDay(3); await held('analyze');
  assert.equal(await release('analyze', true), 1); await done(); assert.deepEqual(await doc(), half);
  await js(`document.querySelector('header .icon').click()`); await home();
  await openDay(3); await wait(`__av.plan().every(c=>c.onsets)&&__av.plan().length===3`, 'the rest'); await done();
  assert.equal(await reads(), 'v2,v2', 'the video read before is not read again');
  const whole = await doc();
  assert.deepEqual([spans(whole), whole.cuts[0].pinned, whole.todo], [[['v1', 1, 3.5, true], ['v2', 1, 3.5, true], ['v2', 0, 2, true]], true, undefined]);
  await js(`document.querySelector('header .icon').click()`); await home();
  // no edit before: discarding leaves none. Kept instead, it goes on later; a deleted video comes back read when that is undone
  await js(`localStorage.removeItem(${JSON.stringify('saved ' + D)})`);
  await hold('analyze'); await openDay(3); await held('analyze'); await cut(0, '삭제'); await wait(`!!document.querySelector('.savestate.saved')`);
  await js(`__say='버리기'`); await press('뒤로'); await home(); await sleep(1300); assert.equal(await doc(), null, 'no edit, as before');
  await release('analyze'); await hold('analyze'); await openDay(3); await held('analyze'); await cut(0, '삭제');
  await js(`__say='저장하고 나가기'`); await press('뒤로'); await home();
  assert.deepEqual((await doc()).todo, [at('v1.mp4'), at('v2.mp4')]);
  await release('analyze'); await hold('analyze'); await openDay(3); await held('analyze'); await cut(1, '삭제'); await release('analyze'); await done();
  assert.ok((await doc()).excluded.find((c) => c.id === 'v2').onsets, 'the deleted one is read too');
  await js(`document.querySelector('header button[title^="되돌리기"]').click()`); await wait(`__av.plan().length===2&&__av.plan().every(c=>c.onsets&&c.start===1)`, 'the undone video, read');
  await js(`document.querySelector('header .icon').click()`); await home(); await js(`__say='Yes'`);

  // two days tied into one video: stopping the first reading unties them
  await js(`document.querySelectorAll('.day input')[1].click();document.querySelectorAll('.day input')[2].click()`);
  await hold('scan'); await press('한 영상으로 묶기'); await held('scan'); await press('뒤로'); await home();
  assert.deepEqual([(await stopped('scan')).opened, await js(`Object.keys(__sets).length`)], ['set:1', 0]);
  await release('scan'); await js(`document.querySelectorAll('.day input')[1].click();document.querySelectorAll('.day input')[2].click()`);
  await press('한 영상으로 묶기'); await wait(`!document.querySelector('.back')&&__av.plan().length===2`, 'the set'); await wait(`!!document.querySelector('.savestate.saved')`);
  // adding a folder to it, stopped while analyzing: the set and the edit are as before
  await hold('analyze'); await js(`window.__pick=[${JSON.stringify(A)}];document.querySelector('header .pick').click()`); await sleep(100); await press('폴더 추가'); await held('analyze');
  assert.equal(await js(`__sets['set:1'].length`), 3); await shot('adding-light');
  await press('취소'); await wait(`!document.querySelector('.aibar')&&__sets['set:1'].length===2`, 'the set as before'); await stopped('analyze');
  await release('analyze'); await sleep(300);
  assert.equal(await js(`__av.plan().length`), 2); assert.ok(await js(`!document.querySelector('header .icon').disabled`), 'the way home is open');
  await js(`document.querySelector('header .icon').click()`); await home();

  // a saved edit whose music is analyzed again (its cache is gone), from the recent projects
  await js(`(()=>{const k=${JSON.stringify('saved ' + A)},d=JSON.parse(localStorage.getItem(k));d.bgm=${JSON.stringify(at('m.mp3'))};localStorage.setItem(k,JSON.stringify(d))})()`);
  const music = await js(`localStorage.getItem(${JSON.stringify('saved ' + A)})`);
  await hold('analyze_beats'); await js(`[...document.querySelectorAll('.project')].find(p=>p.textContent.startsWith('260517')).click()`); await held('analyze_beats'); await sleep(1300);
  await press('뒤로'); await home(); await stopped('analyze_beats'); await release('analyze_beats');
  assert.equal(await js(`localStorage.getItem(${JSON.stringify('saved ' + A)})`), music);

  // picking photos: back while they are scored, and the old folder's progress does not reach the next one
  await hold('cull_scan'); await js(`document.querySelectorAll('.day .icon')[0].click()`); await held('cull_scan');
  const old = (await calls('cull_scan')).at(-1).job;
  await js(`__emit('cull-progress',[3,40,${JSON.stringify(old)}])`); await wait(`document.querySelector('.renderbar .time').textContent==='3/40'`, 'the progress'); await shot('cull-scoring-light');
  await press('뒤로'); await home(); await stopped('cull_scan');
  await js(`document.querySelectorAll('.day .icon')[1].click()`); await wait(`!!document.querySelector('.cull .back')`);
  await js(`__emit('cull-progress',[7,40,${JSON.stringify(old)}])`); await sleep(200);
  assert.equal(await js(`document.querySelector('.renderbar .time').textContent`), '');
  await release('cull_scan'); await wait(`document.querySelectorAll('.film button').length===1`, 'the second folder\'s photo');
  await js(`document.querySelector('.cull header .icon').click()`); await home();
  await hold('cull_scan'); await js(`document.querySelectorAll('.day .icon')[0].click()`); await held('cull_scan'); await esc(); await home(); await stopped('cull_scan'); await release('cull_scan');

  // the batch: a cancel reaches the folder being analyzed
  await js(`document.querySelectorAll('.day input')[0].click()`); await press('1개 일괄 편집'); await wait(`!!document.querySelector('.batchRow')`);
  await hold('analyze'); await press('1개 시작'); await held('analyze'); await press('전체 취소'); await sleep(200); await stopped('analyze');
  await release('analyze', true); await wait(`document.querySelector('.batchRow span').textContent.startsWith('취소')`); await press('닫기'); await home();
  assert.deepEqual(errors, []);
  console.log('stop reading ok');
} finally {
  ws?.send(JSON.stringify({ id: 1e9, method: 'Browser.close' }));
  await Promise.race([new Promise((r) => edge.on('exit', r)), sleep(5000)]); edge.kill(); await server.close();
  try { rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 300 }); } catch { console.warn('left behind: ' + dir); }
}
process.exit(process.exitCode ?? 0);
