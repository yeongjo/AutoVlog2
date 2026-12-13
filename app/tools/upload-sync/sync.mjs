// 원본 main 7d23d26 tools/upload-sync 를 AutoVlog(Tauri) 버튼용으로 줄인 것. 매일 자동 실행·30일 규칙은 없다.
// 사용: node sync.mjs auth | photos <날짜> | videos <날짜> | cleanup <날짜> | final <날짜> <완성본.mp4>   (결과는 JSON 한 줄)
// UPSYNC_DRY=1: 구글에 아무것도 보내지 않고 가짜 id로 흐름만 돈다(UPSYNC_HOME을 임시 폴더로 같이 쓴다).
//   UPSYNC_YT_UPLOAD를 같이 주면 영상은 그 주소(가짜 서버, tests/fake-youtube.mjs)로 조각 업로드한다.
// 영상을 올리는 동안 조각마다 {"progress":[보낸 바이트, 파일 크기, 몇 번째 영상, 올릴 영상 수]} 줄을 찍고, 마지막 줄이 결과다.
// 의존성 없음(Node 20+). 토큰·기록은 저장소 밖 ~/.autovlog-sync/ 에 둔다.
import { createServer } from 'node:http';
import { createHash, randomBytes } from 'node:crypto';
import { createReadStream } from 'node:fs';
import { readFile, writeFile, readdir, stat, open, mkdir, rename } from 'node:fs/promises';
import { spawnSync } from 'node:child_process';
import { homedir } from 'node:os';
import { join, extname } from 'node:path';
import { fileURLToPath } from 'node:url';

const HOME = process.env.UPSYNC_HOME || join(homedir(), '.autovlog-sync');
const CLIENT = process.env.UPSYNC_CLIENT || 'C:/Users/syj24/projects/AutoYoutubeCozy/secrets/client_secret.json';
const CAM = process.env.UPSYNC_CAM || 'C:/Users/syj24/Pictures/cam';
const EXPORT = process.env.UPSYNC_EXPORT || 'C:/Users/syj24/Pictures/export';
const CHANNEL_NAME = 'yenjo';
const DRY = process.env.UPSYNC_DRY === '1';
const YT_UPLOAD = process.env.UPSYNC_YT_UPLOAD;
const PHOTO = { '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg' }; // RAW(ARW 등)는 절대 올리지 않는다
const VIDEO = { '.mp4': 'video/mp4' };
const SCOPES = ['photoslibrary.appendonly', 'youtube.upload', 'youtube.readonly'].map(s => 'https://www.googleapis.com/auth/' + s).join(' ');
const fname = p => p.split(/[\\/]/).pop();

// ---- 순수 판정 로직 (check.mjs가 검사) ----
// 구글포토 batchCreate 응답에서 항목 id를 뽑는다. 성공이 응답으로 확인될 때만 id를 돌려준다.
export function photoResultId(resp) {
  const r = resp?.newMediaItemResults?.[0];
  return r?.mediaItem?.id && r.status?.message === 'Success' ? r.mediaItem.id : null;
}
// 사진은 기록에 구글포토 id가 있을 때만 지운다.
export const photoTrashable = rec => !!rec?.photoId;
// 영상은 유튜브 처리완료 확인(ytProcessed)된 것만 업로드 확인으로 친다.
export const videoConfirmed = rec => !!rec?.videoId && rec.ytProcessed === true;
// 어디 폴더의 어떤 파일을 올릴 수 있나: 사진은 export 폴더의 JPG만, 영상은 cam 폴더의 MP4만. 그 밖(ARW, cam 사진 등)은 null.
// 앱이 렌더한 완성본(autovlog-*.mp4)은 cam에 옮겨 놔도 원본으로 치지 않는다(원본 백업·지우기 대상 아님).
export function classify(role, name) {
  const ext = extname(name).toLowerCase();
  if (/^autovlog-/i.test(name)) return null;
  if (role === 'export' && PHOTO[ext]) return { kind: 'photo', mime: PHOTO[ext] };
  if (role === 'cam' && VIDEO[ext]) return { kind: 'video', mime: VIDEO[ext] };
  return null;
}
// 지우기 계획: 업로드가 확인된 원본만 휴지통, 나머지(완성본 기록과 같은 파일 포함)는 남기고 목록으로 알린다.
export function trashPlan(files, db) {
  const ok = f => (f.kind === 'photo' ? photoTrashable : videoConfirmed)(db.files[f.path]) && db.files[f.path].size === f.size && !db.files[f.path].final;
  return { trash: files.filter(ok), keep: files.filter(f => !ok(f)) };
}

// 완성본 제목: 날짜 폴더 이름 + 브이로그 (260725 브이로그)
export const finalTitle = day => `${day} 브이로그`;
// 같은 파일(해시가 같은 기록)에 영상 id가 있으면 다시 올리지 않는다.
export const finalAction = rec => (rec?.videoId ? 'already' : 'upload');

// ---- 기록 ----
const dbFile = join(HOME, 'uploads.json');
const tokFile = join(HOME, 'token.json');
const readJson = async (f, d) => { try { return JSON.parse(await readFile(f, 'utf8')); } catch { return d; } };
async function saveJson(f, v) { await mkdir(HOME, { recursive: true }); await writeFile(f + '.tmp', JSON.stringify(v, null, 1)); await rename(f + '.tmp', f); }
const sha256 = f => new Promise((ok, no) => { const h = createHash('sha256'); createReadStream(f).on('data', d => h.update(d)).on('end', () => ok(h.digest('hex'))).on('error', no); });

// ---- 인증 ----
async function client() {
  const c = JSON.parse(await readFile(CLIENT, 'utf8')).installed;
  if (!c?.client_secret) throw new Error('데스크톱 OAuth 클라이언트 JSON 필요');
  return c;
}
async function tokenPost(body) {
  const c = await client();
  const r = await fetch('https://oauth2.googleapis.com/token', { method: 'POST', body: new URLSearchParams({ client_id: c.client_id, client_secret: c.client_secret, ...body }) });
  const j = await r.json();
  if (!r.ok) throw new Error('토큰 오류: ' + (j.error_description || j.error));
  return j;
}
async function auth() {
  const c = await client(), state = randomBytes(16).toString('hex'), verifier = randomBytes(48).toString('base64url');
  let redirect;
  const code = await new Promise((ok, no) => {
    const srv = createServer((q, s) => {
      const u = new URL(q.url, 'http://127.0.0.1');
      if (u.searchParams.get('state') !== state) return s.writeHead(400).end('bad state');
      s.end('OK. 창을 닫아도 됩니다.'); srv.close();
      u.searchParams.get('code') ? ok(u.searchParams.get('code')) : no(new Error('거부됨'));
    }).listen(0, '127.0.0.1', () => {
      redirect = `http://127.0.0.1:${srv.address().port}/`;
      console.log(`브라우저에서 열고 유튜브 채널 '${CHANNEL_NAME}' 계정으로 로그인:\n` + 'https://accounts.google.com/o/oauth2/v2/auth?' + new URLSearchParams({
        client_id: c.client_id, redirect_uri: redirect, response_type: 'code', scope: SCOPES, access_type: 'offline', prompt: 'consent select_account', state,
        code_challenge: createHash('sha256').update(verifier).digest('base64url'), code_challenge_method: 'S256' }));
    });
  });
  const t = await tokenPost({ code, redirect_uri: redirect, grant_type: 'authorization_code', code_verifier: verifier });
  if (!t.refresh_token) throw new Error('refresh_token 없음');
  const ch = await (await fetch('https://www.googleapis.com/youtube/v3/channels?part=snippet&mine=true', { headers: { Authorization: 'Bearer ' + t.access_token } })).json();
  const title = ch.items?.[0]?.snippet?.title;
  console.log('로그인된 채널:', title);
  if (title?.toLowerCase() !== CHANNEL_NAME) throw new Error(`채널이 '${CHANNEL_NAME}'가 아님: ${title}. 저장 안 함`);
  await saveJson(tokFile, { refresh_token: t.refresh_token, channelId: ch.items[0].id });
  console.log('저장 완료');
}
async function accessToken() {
  if (DRY) return 'dry';
  const t = await readJson(tokFile);
  if (!t) throw new Error('먼저 node sync.mjs auth');
  return (await tokenPost({ refresh_token: t.refresh_token, grant_type: 'refresh_token' })).access_token;
}

// ---- 구글포토 ----
async function uploadPhoto(tok, file, mime) {
  const bytes = await readFile(file); // ponytail: 통째로 메모리에. 포토 한도 200MB라 충분
  const up = await fetch('https://photoslibrary.googleapis.com/v1/uploads', { method: 'POST', headers: { Authorization: 'Bearer ' + tok, 'Content-Type': 'application/octet-stream', 'X-Goog-Upload-Content-Type': mime, 'X-Goog-Upload-Protocol': 'raw' }, body: bytes });
  if (!up.ok) throw new Error('포토 업로드 ' + up.status + ' ' + (await up.text()).slice(0, 200));
  const r = await fetch('https://photoslibrary.googleapis.com/v1/mediaItems:batchCreate', { method: 'POST', headers: { Authorization: 'Bearer ' + tok, 'Content-Type': 'application/json' }, body: JSON.stringify({ newMediaItems: [{ simpleMediaItem: { uploadToken: await up.text(), fileName: fname(file) } }] }) });
  const j = await r.json(), id = photoResultId(j);
  if (!id) throw new Error('포토 등록 실패 ' + JSON.stringify(j).slice(0, 300));
  return id;
}

// ---- 유튜브 (이어받기) ----
// onSent(보낸 바이트): 시작할 때 0, 서버가 조각을 받을 때마다, 끝나면 size.
export async function uploadVideo(tok, file, size, title = fname(file).replace(/\.[^.]+$/, ''), onSent = () => {}) {
  if (DRY && !YT_UPLOAD) return 'dry' + randomBytes(4).toString('hex');
  const init = await fetch((YT_UPLOAD || 'https://www.googleapis.com/upload/youtube/v3/videos') + '?uploadType=resumable&part=snippet,status', { method: 'POST', headers: { Authorization: 'Bearer ' + tok, 'Content-Type': 'application/json', 'X-Upload-Content-Type': 'video/*', 'X-Upload-Content-Length': String(size) }, body: JSON.stringify({ snippet: { title }, status: { privacyStatus: 'unlisted', selfDeclaredMadeForKids: false } }) });
  if (!init.ok) throw Object.assign(new Error('유튜브 시작 ' + init.status + ' ' + (await init.text()).slice(0, 300)), { quota: init.status === 403 });
  const loc = init.headers.get('location'), CH = 8 * 1024 * 1024, fh = await open(file, 'r'); // 256KB의 배수여야 한다
  const next = r => +(r.headers.get('range')?.split('-')[1] ?? -1) + 1;
  let pos = 0, fails = 0;
  onSent(0);
  try {
    while (true) {
      const n = Math.min(CH, size - pos), buf = Buffer.alloc(n);
      await fh.read(buf, 0, n, pos);
      let r;
      try { r = await fetch(loc, { method: 'PUT', headers: { 'Content-Range': `bytes ${pos}-${pos + n - 1}/${size}` }, body: buf }); } catch { r = { status: 0 }; }
      if (r.status === 200 || r.status === 201) { onSent(size); return (await r.json()).id; }
      if (r.status === 308) { pos = next(r); fails = 0; onSent(pos); continue; }
      if (++fails > 5 || (r.status >= 400 && r.status < 500 && r.status !== 408)) throw new Error('유튜브 업로드 ' + r.status);
      // 끊김: 서버가 어디까지 받았는지 물어 이어간다
      const q = await fetch(loc, { method: 'PUT', headers: { 'Content-Range': `bytes */${size}` } }).catch(() => ({ status: 0 }));
      if (q.status === 200 || q.status === 201) { onSent(size); return (await q.json()).id; }
      if (q.status === 308) pos = next(q);
    }
  } finally { await fh.close(); }
}
const progress = (size, n, of) => sent => console.log(JSON.stringify({ progress: [sent, size, n, of] }));
async function ytStatus(tok, id) {
  if (DRY) return { processed: false, privacy: 'unlisted' };
  const j = await (await fetch(`https://www.googleapis.com/youtube/v3/videos?part=status&id=${id}`, { headers: { Authorization: 'Bearer ' + tok } })).json();
  const s = j.items?.[0]?.status;
  return { processed: s?.uploadStatus === 'processed', privacy: s?.privacyStatus };
}

// ---- 휴지통 (영구 삭제 아님) ----
function trash(file) {
  const ps = "Add-Type -AssemblyName Microsoft.VisualBasic; [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($env:UPSYNC_F,'OnlyErrorDialogs','SendToRecycleBin')";
  return spawnSync('powershell', ['-NoProfile', '-Command', ps], { env: { ...process.env, UPSYNC_F: file } }).status === 0;
}

// ---- 실행 ----
async function scan(day) { // <export|cam>/<날짜> 바로 아래 파일 중 올릴 수 있는 것만
  const out = [];
  for (const [role, root] of [['export', EXPORT], ['cam', CAM]]) {
    const dir = join(root, day);
    for (const f of await readdir(dir, { withFileTypes: true }).catch(() => [])) {
      const c = f.isFile() && classify(role, f.name);
      if (c) { const p = join(dir, f.name); out.push({ path: p, size: (await stat(p)).size, day, ...c }); }
    }
  }
  return out;
}
const checkDay = d => { if (!/^[\w.-]+$/.test(d || '')) throw new Error('날짜 폴더 이름이 이상함: ' + d); return d; };

async function open_db() {
  const db = await readJson(dbFile, { files: {} }), byHash = new Map(Object.values(db.files).map(r => [r.hash, r]));
  const rec = async f => { // 경로+크기가 같으면 기록 그대로, 아니면 해시로 같은 파일(이동·이름변경)을 찾는다
    const r = db.files[f.path];
    if (r && r.size === f.size) return r;
    const hash = await sha256(f.path), same = byHash.get(hash);
    return same ? { ...same, path: f.path } : { hash, size: f.size, path: f.path };
  };
  const keep = async r => { db.files[r.path] = r; byHash.set(r.hash, r); await saveJson(dbFile, db); };
  return { db, rec, keep };
}
async function confirmVideo(tok, r, keep, notes) { // 처리완료 확인. 아직이면 다음에 다시 본다
  if (!r.videoId || r.ytProcessed) return;
  const s = await ytStatus(tok, r.videoId);
  r.ytProcessed = s.processed; r.privacy = s.privacy;
  if (s.privacy !== 'unlisted') notes.push(`${r.path}: 공개상태 ${s.privacy} (일부공개 아님. API 감사 미승인이면 비공개로 잠김)`);
  await keep(r);
}

async function upload(kind, day) {
  const files = (await scan(checkDay(day))).filter(f => f.kind === kind), tok = await accessToken(), { rec, keep } = await open_db();
  const report = { uploaded: [], failed: [], notes: [], remaining: 0, quota: false };
  const recs = [];
  for (const f of files) recs.push(await rec(f)); // 해시는 한 번만(큰 영상은 몇 초씩 걸린다)
  const todo = recs.filter(r => kind === 'video' && !r.videoId).length;
  let n = 0;
  for (const [i, f] of files.entries()) {
    const r = recs[i];
    try {
      if (kind === 'photo' && !r.photoId) { r.photoId = await uploadPhoto(tok, f.path, f.mime); r.at = new Date().toISOString(); report.uploaded.push(f.path); await keep(r); }
      if (kind === 'video' && !report.quota) {
        if (!r.videoId) { r.videoId = await uploadVideo(tok, f.path, f.size, undefined, progress(f.size, ++n, todo)); r.at = new Date().toISOString(); report.uploaded.push(f.path); await keep(r); }
        await confirmVideo(tok, r, keep, report.notes);
      }
    } catch (e) { report.failed.push(`${f.path}: ${e.message}`); if (e.quota) report.quota = true; }
    if (kind === 'video' && !r.videoId) report.remaining++; // 하루 할당량에 걸려 못 올린 개수
  }
  console.log(JSON.stringify(report));
  if (report.failed.length && !report.quota) process.exitCode = 1;
}

// 완성본 하나를 같은 계정·일부공개로. 이미 올린 파일(해시 기준)이면 그 영상을 알려 준다.
async function uploadFinal(day, file) {
  checkDay(day);
  if (extname(file).toLowerCase() !== '.mp4') throw new Error('MP4만 올릴 수 있음');
  const size = (await stat(file)).size, tok = await accessToken(), { rec, keep } = await open_db();
  const r = await rec({ path: file, size }), action = finalAction(r);
  if (action === 'upload') { r.videoId = await uploadVideo(tok, file, size, finalTitle(day), progress(size, 1, 1)); r.at = new Date().toISOString(); }
  r.final = true;
  const s = await ytStatus(tok, r.videoId);
  r.privacy = s.privacy; r.ytProcessed = s.processed;
  await keep(r);
  console.log(JSON.stringify({ videoId: r.videoId, url: 'https://youtu.be/' + r.videoId, privacy: s.privacy, title: finalTitle(day), already: action === 'already', dry: DRY }));
}

async function cleanup(day) {
  const files = await scan(checkDay(day)), tok = await accessToken(), { db, rec, keep } = await open_db();
  const report = { trashed: [], kept: [], failed: [], notes: [] };
  for (const f of files) { const r = await rec(f); if (f.kind === 'video') await confirmVideo(tok, r, keep, report.notes).catch(e => report.failed.push(`${f.path}: ${e.message}`)); }
  const plan = trashPlan(files, db);
  for (const f of plan.trash) trash(f.path) ? report.trashed.push(f.path) : report.failed.push(f.path + ': 휴지통 이동 실패');
  report.kept = plan.keep.map(f => f.path);
  console.log(JSON.stringify(report));
  if (report.failed.length) process.exitCode = 1;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const [cmd, day] = process.argv.slice(2);
  try {
    if (cmd === 'auth') await auth();
    else if (cmd === 'photos') await upload('photo', day);
    else if (cmd === 'videos') await upload('video', day);
    else if (cmd === 'cleanup') await cleanup(day);
    else if (cmd === 'final') await uploadFinal(day, process.argv[4]);
    else console.log('node sync.mjs auth | photos <날짜> | videos <날짜> | cleanup <날짜> | final <날짜> <파일>');
  } catch (e) { console.log(JSON.stringify({ error: e.message })); process.exitCode = 1; }
}
