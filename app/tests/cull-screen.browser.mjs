// The start screen's shooting folder list and the photo culling screen in a hidden Edge with made-up photos and mock Tauri answers (no app window, no user files).
// Run through `npm run test:ui [screenshot folder]`. Needs ffmpeg on PATH and Edge (or EDGE=path).
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { copyFileSync, mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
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
// 2026-05-10 is one row for two folders; the last two days are tied into one video
const day = (folder, name, videos, seconds, photos, five, state, todo, more = {}) => ({ folder, folders: [folder], set: null, bundle: null, name, videos, seconds, photos, five, state, todo, cover: at('DSC0.JPG'), ...more });
const tied = { set: 'set:7', bundle: '260508–260509' };
const days = [day(dir, '260517', 3, 754, 6, 2, 'editing', true), day(at('260516'), '260516', 0, 0, 40, 0, 'none', false), day(at('2026-05-10'), '260510 제주', 2, 95, 12, 1, 'uploaded', false, { folders: [at('2026-05-10'), at('260510 제주')] }), day(at('260509'), '260509', 1, 30, 0, 0, 'rendered', true, tied), day(at('260508'), '260508', 2, 61, 9, 0, 'rendered', false, tied)];
// photos of two folders that share a file name, as the backend's scan gives them in time order
mkdirSync(at('b')); copyFileSync(at('DSC4.JPG'), at('b/DSC0.JPG')); copyFileSync(at('DSC5.JPG'), at('b/DSC9.JPG'));
const media = (f, minute) => ({ id: at(f), kind: 'photo', path: at(f), taken_at: `2026-05-17 10:${String(minute).padStart(2, '0')}:00`, duration: 2, excluded: false });
const shotBy = { a: [media('DSC0.JPG', 0), media('DSC1.JPG', 10), media('DSC2.JPG', 20)], b: [media('b/DSC0.JPG', 5), media('b/DSC9.JPG', 30)] };
const scan = { photos: [photo(0, 4, 0, 3, false), photo(1, 3, 0, 3, false), photo(2, 5, 0, 3, true, '가장 선명 · 구도·색 점수 최고'), photo(3, 1, 1, 1, true, '', ['실수로 찍힘', '너무 어두움']), photo(4, 4, 2, 1, true), photo(5, 3, 3, 1, true)], learned: 0, taste: false, export: at('export') };

// upright photos larger than their area: 2:3, 9:16, and one stored lying down that its EXIF orientation (6) turns upright; tied in groups of 2, 6 and 7
[['P23', '1200x1800'], ['P916', '1080x1920'], ['lying', '1800x1200']].forEach(([f, s]) => execFileSync('ffmpeg', ['-v', 'error', '-y', '-f', 'lavfi', '-i', `testsrc2=s=${s}`, '-vf', 'drawbox=t=30:c=red', '-frames:v', '1', at(f + '.JPG')]));
const jpg = readFileSync(at('lying.JPG')), exif = Buffer.from('ffe1002245786966000049492a00080000000100120103000100000006000000' + '00000000', 'hex');
writeFileSync(at('PEXIF.JPG'), Buffer.concat([jpg.subarray(0, 2), exif, jpg.subarray(2)]));
const upright = ['P23', 'P916', 'PEXIF'];
const portraits = { ...scan, photos: [2, 6, 7].flatMap((size, group) => Array.from({ length: size }, (_, k) => ({ ...photo(0, 4, group, size, !k), key: `${group}-${k}`, files: [at(`${group}-${k}.JPG`)], view: at(upright[k % 3] + '.JPG'), thumb: at(upright[k % 3] + '.JPG') }))) };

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
  const wait = async (expr, what = expr) => { for (let k = 0; k < 100; k++) { if (await js(expr).catch(() => false)) return sleep(150); await sleep(100); } throw Error('waited 10 s for ' + what + (errors.length ? '; page errors: ' + errors.join(' | ').slice(0, 1500) : '')); };
  const press = (text) => js(`[...document.querySelectorAll('button')].find(b=>b.textContent.trim().startsWith(${JSON.stringify(text)})).click()`);
  const on = () => js(`[...document.querySelectorAll('.film button')].findIndex(b=>b.classList.contains('on'))`);
  const badges = () => js(`[...document.querySelectorAll('.film .badge')].map(b=>(b.classList.contains('out')?'x':b.classList.contains('mine')?'m':'a')+b.textContent).join(' ')`);
  const calls = (c) => js(`window.__calls.filter(x=>x[0]===${JSON.stringify(c)}).map(x=>x[1])`);

  await cdp('Runtime.enable'); await cdp('Page.enable');
  await cdp('Page.addScriptToEvaluateOnNewDocument', { source: `(()=>{
    const scan=${JSON.stringify(scan)};
    // the sidecars as RapidRAW and this app see them: key -> mark
    window.__side={}; window.__calls=[];
    // two sets: set:7 as the list has it, others as set_open makes them; media of a folder outside the test's own is empty
    const by={[${JSON.stringify(dir)}]:${JSON.stringify(shotBy.a)},[${JSON.stringify(at('b'))}]:${JSON.stringify(shotBy.b)}};
    const kept=(k,v)=>{const s=JSON.parse(localStorage.getItem('sets')??'{}');if(v){s[k]=v;localStorage.setItem('sets',JSON.stringify(s))}return s[k]};
    const info=(k)=>{const s=kept(k);return s?{name:s.name,set:true,folders:s.folders,missing:s.folders.filter(f=>f.endsWith('/gone'))}:{name:k.split(/[\\\\/]/).pop(),set:false,folders:[k],missing:[]}};
    const answers={set_open:(a)=>{const id='set:'+a.folders.length;if(!kept(id))kept(id,{name:'260516–260517',folders:a.folders});return {id}}, project_info:(a)=>info(a.folder),
      set_update:(a)=>{kept(a.folder,{name:a.name||'260516–260517',folders:a.folders});return info(a.folder)}, outside:(a)=>a.paths.filter(p=>!a.folders.some(f=>(by[f]??[]).some(m=>m.path===p))), missing_files:()=>[],
      scan:(a)=>(a.only??info(a.folder).folders).flatMap(f=>by[f]??[]).sort((x,y)=>x.taken_at.localeCompare(y.taken_at)), save_session:(a)=>localStorage.setItem('saved '+JSON.parse(a.json).folder,a.json), load_session:(a)=>localStorage.getItem('saved '+a.folder),
      recent_projects:()=>Object.keys(localStorage).filter(k=>k.startsWith('saved ')).map(k=>{const d=JSON.parse(localStorage.getItem(k)),i=info(d.folder);return {folder:d.folder,name:i.name,folders:i.folders,cuts:d.cuts.length,duration:9,modified:1766000000000,missing:false,thumb:['photo',d.cuts[0].path,0],rendered:false,uploaded:false}}), shoot_days:()=>${JSON.stringify(days)}, shoot_thumb:(a)=>a.file, ai_engines:()=>[], render_list:()=>[], taste_status:()=>({liked:0,disliked:0,version:0,can_rollback:false,evaluation:null}),
      'plugin:dialog|open':(a)=>a.options.multiple?window.__TAURI_INTERNALS__.pick:${JSON.stringify(dir)}, 'plugin:dialog|ask':()=>true, 'plugin:dialog|message':()=>'Yes',
      cull_scan:(a)=>a.folder===${JSON.stringify(at('260516'))}?${JSON.stringify(portraits)}:({...scan,photos:scan.photos.map(p=>({...p,mark:__side[p.key]??null}))}),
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
  await wait(`document.querySelectorAll('.day').length===5`, 'the day folders');
  assert.deepEqual(await js(`[...document.querySelectorAll('.day')].map(r=>r.querySelector('b').textContent+(r.classList.contains('todo')?'*':'')+' '+[...r.querySelectorAll('.dayOpen span')].map(s=>s.textContent).join('|'))`),
    ['260517* 3 · 12:34|6|2|편집 중', '260516 0|40|0|편집 안 함', '260510 제주2 2 · 1:35|12|1|업로드함', '260509260508–260509* 1 · 0:30|0|0|렌더함', '260508260508–260509 2 · 1:01|9|0|렌더함']);
  assert.equal(await js(`localStorage.getItem('shootRoot')`), dir, 'kept for the next start');
  await wait(`document.querySelectorAll('.day img').length===5`, 'the thumbnails');
  await shot('home-days-light');
  await press('편집할 것 2'); assert.equal(await js(`document.querySelectorAll('.day').length`), 2, 'only the folders to edit');
  await js(`document.querySelector('.home > .theme').click()`); await shot('home-days-dark');
  await js(`document.querySelector('.home > .theme').click()`);
  await press('편집할 것 2'); assert.equal(await js(`document.querySelectorAll('.day').length`), 5);
  // several folders → the batch screen starts with them
  await js(`document.querySelectorAll('.day input')[0].click()`); await js(`document.querySelectorAll('.day input')[3].click()`);
  assert.ok(await js(`[...document.querySelectorAll('.daysBar button')].some(b=>b.textContent==='한 영상으로 묶기')`), 'one video or one each');
  await shot('home-days-pick');
  await press('2개 따로 일괄 편집'); await wait(`document.querySelectorAll('.batchRow').length===2`, 'the batch queue');
  assert.deepEqual(await js(`[...document.querySelectorAll('.batchRow b')].map(b=>b.title)`), [dir, at('260509')]);
  await press('닫기'); await wait(`document.querySelectorAll('.day').length===5`, 'back to the list');

  // upright photos: whole inside their area, nothing covered or pushed out, in both window sizes and with the report bar open
  const size = (width, height) => cdp('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false });
  const fits = async (what) => {
    await js(`Promise.all([...document.images].map(i=>{i.loading='eager';return i.decode()}))`);
    const bad = await js(`(()=>{const bad=[],box=(e)=>e.getBoundingClientRect(),out=(a,b)=>a.left<b.left-1||a.top<b.top-1||a.right>b.right+1||a.bottom>b.bottom+1;
      const area=document.querySelector('.viewer, .compare'),a=box(area),many=document.querySelectorAll('.compare figure').length>6; area.scrollTop=0;
      if(out(a,box(document.querySelector('.cullmain')))||box(document.querySelector('.film')).bottom>innerHeight+1) bad.push('the area itself');
      const pics=[...area.querySelectorAll('img')]; if(!pics.length) bad.push('no photo');
      pics.forEach((i,k)=>{const r=box(i); if(i.naturalWidth>=i.naturalHeight) bad.push(k+' not upright'); if(getComputedStyle(i).objectFit!=='contain'||r.height<100) bad.push(k+' cropped or tiny');
        if(many?r.top<a.top||r.height>a.height||out(r,box(i.parentElement)):out(r,a)) bad.push(k+' outside: '+[r.top,r.bottom]+' in '+[a.top,a.bottom]);
        const c=i.parentElement.querySelector('figcaption'); if(c&&(box(c).top<r.bottom-1||!many&&out(box(c),a))) bad.push(k+' stars covered or outside')});
      for(const b of document.querySelectorAll('.info .stars button, .info .row button, .film .on')){const r=box(b),h=document.elementFromPoint(r.x+r.width/2,r.y+r.height/2); if(!b.contains(h)) bad.push('covered: '+(b.title||b.ariaLabel))}
      for(const i of document.querySelectorAll('.film img')) if(getComputedStyle(i).objectFit!=='contain'||out(box(i),box(i.parentElement))) {bad.push('thumbnail cropped');break}
      return bad})()`);
    if (bad.length) misfits.push(what + ': ' + bad.join('; '));
  };
  const misfits = [];
  await js(`document.querySelectorAll('.day .icon')[1].click()`); await wait(`document.querySelectorAll('.film button').length===15`, 'the upright photos'); await press('시간순');
  const pick = (k) => js(`document.querySelectorAll('.film button')[${k}].click()`);
  for (const [w, h] of [[1360, 860], [1000, 640]]) {
    await size(w, h);
    for (const theme of ['light', 'dark']) {
      if (await js(`(document.documentElement.dataset.theme??'light')!=='${theme}'`)) await js(`document.querySelector('header .theme').click()`);
      for (const [k, f] of [[0, 'P23'], [1, 'P916'], [4, 'PEXIF']]) { await pick(k); await wait(`document.querySelector('.viewer img').src.endsWith('${f}.JPG')`); await fits(`${w}x${h} ${theme} ${f}`); await shot(`cull-portrait-${f}-${theme}-${w}`); }
      for (const k of [0, 2, 8]) { await pick(k); await key('c'); await fits(`${w}x${h} ${theme} compare from ${k}`); await shot(`cull-portrait-compare${k}-${theme}-${w}`); await key('c'); }
    }
    await press('내보내기'); await wait(`!!document.querySelector('.sync')&&!document.querySelector('.renderbar')`, 'the report bar');
    await fits(`${w}x${h} report`); await pick(2); await key('c'); await fits(`${w}x${h} report compare`); await key('c');
    await js(`document.querySelector('.sync').click()`);
  }
  assert.deepEqual(misfits, []);
  await size(1360, 860); await press('점수순'); await js(`document.querySelector('header .theme').click()`);
  await js(`document.querySelector('header .icon').click()`); await wait(`document.querySelectorAll('.day').length===5`, 'back to the list');
  await js(`window.__calls.length=0`);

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

  // several days as one video: tie two rows, one timeline by capture time, equal file names kept apart
  const cuts = () => js(`__av.plan().map(c=>c.path.split('/').slice(-2).join('/').replace(/^av-cull-[^/]*\\//,''))`);
  const menu = async () => { await js(`document.querySelector('header .pick').click()`); await wait(`!!document.querySelector('.setMenu')`, 'the set menu'); };
  const openSaved = async () => { await cdp('Page.reload'); await wait(`document.querySelectorAll('.day').length===5&&!!document.querySelector('.project')`, 'the start screen again'); await js(`document.querySelector('.project').click()`); await wait(`__av.plan().length>0&&!!document.querySelector('.strip')`, 'the saved set'); };
  await js(`localStorage.setItem('sets','{}');Object.keys(localStorage).filter(k=>k.startsWith('saved ')).forEach(k=>localStorage.removeItem(k))`);
  await cdp('Page.reload'); await wait(`document.querySelectorAll('.day').length===5`, 'the list');
  await js(`document.querySelectorAll('.day input')[0].click();document.querySelectorAll('.day input')[1].click()`);
  await press('한 영상으로 묶기'); await wait(`__av.plan().length===3`, 'the tied days');
  assert.deepEqual((await calls('set_open')).at(-1).folders, [dir, at('260516')]);
  assert.ok(await js(`document.querySelector('header .pick').textContent.startsWith('260516–260517')`), 'named after the dates');
  // an edit, then another folder: the edited cuts stay, the new ones go where their time says
  await js(`document.querySelectorAll('.strip .cut')[1].querySelector('.cutacts button[title="고정"]').click()`);
  await js(`window.__TAURI_INTERNALS__.pick=${JSON.stringify([at('b')])}`); await menu(); await shot('set-menu-dark'); await press('폴더 추가');
  await wait(`__av.plan().length===5`, 'the added folder');
  assert.deepEqual(await cuts(), ['DSC0.JPG', 'b/DSC0.JPG', 'DSC1.JPG', 'DSC2.JPG', 'b/DSC9.JPG']);
  assert.equal(await js(`__av.plan()[2].pinned`), true, 'the edit made before');
  // renamed, saved, and there again after a restart
  await menu(); await js(`(()=>{const e=document.querySelector('.setMenu input');e.focus();Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set.call(e,'제주 여행');e.dispatchEvent(new Event('input',{bubbles:true}))})()`);
  await js(`window.dispatchEvent(new Event('pointerdown'))`); await wait(`document.querySelector('header .pick').textContent.startsWith('제주 여행')`, 'the new name');
  await wait(`Object.keys(localStorage).some(k=>k.startsWith('saved set:')&&JSON.parse(localStorage.getItem(k)).cuts.length===5)`, 'the autosave');
  await openSaved(); assert.equal((await cuts()).length, 5); assert.ok(await js(`document.querySelector('header .pick').textContent.startsWith('제주 여행')`));
  await js(`document.querySelector('header .theme').click()`); await menu(); await shot('set-menu-light');
  // a folder taken out takes only its own cuts along
  await js(`document.querySelector('.setMenu [aria-label^="b "]').click()`); await wait(`__av.plan().length===3`, 'the folder taken out');
  assert.deepEqual(await cuts(), ['DSC0.JPG', 'DSC1.JPG', 'DSC2.JPG']); assert.equal(await js(`__av.plan()[1].pinned`), true);
  // rows: a tied day opens its set, one date in two folders opens as their set
  await js(`document.querySelector('header .icon').click()`); await wait(`document.querySelectorAll('.day').length===5`, 'the list');
  await js(`localStorage.setItem('sets',JSON.stringify({...JSON.parse(localStorage.getItem('sets')),'set:7':{name:'260508–260509',folders:[${JSON.stringify(dir)}]}}))`);
  await js(`document.querySelectorAll('.dayOpen')[3].click()`); await wait(`__av.plan().length===3`, 'the set of a tied day');
  assert.equal((await calls('load_session')).at(-1).folder, 'set:7');
  await js(`document.querySelector('header .icon').click()`); await wait(`document.querySelectorAll('.day').length===5`, 'the list');
  await js(`document.querySelectorAll('.dayOpen')[2].click()`); await wait(`__calls.some(c=>c[0]==='set_open'&&c[1].folders.join()===${JSON.stringify([at('2026-05-10'), at('260510 제주')].join())})`, 'the two folders of a day');
  assert.deepEqual(errors, []);
  console.log('cull screen ok');
} finally {
  ws?.send(JSON.stringify({ id: 1e9, method: 'Browser.close' }));
  await Promise.race([new Promise((r) => edge.on('exit', r)), sleep(5000)]); edge.kill(); await server.close();
  try { rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 300 }); } catch { console.warn('left behind: ' + dir); }
}
process.exit(process.exitCode ?? 0);
