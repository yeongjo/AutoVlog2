// 사진→구글포토, 영상→유튜브(일부공개) 업로드 후 정리. 사용: node sync.mjs auth | run [--photos N] [--videos N] [--dry]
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
const ROOTS = (process.env.UPSYNC_ROOTS || 'C:/Users/syj24/Pictures/cam;C:/Users/syj24/Pictures/export').split(';');
const CHANNEL_NAME = 'yenjo';
const KEEP_DAYS = 30;
const PHOTO = { '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.arw': 'image/x-sony-arw' }; // ponytail: DNG 등은 제외, 필요하면 추가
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
// 날짜 폴더 단위: 영상이 모두 확인됐고, 마지막 렌더(export 폴더 최신 mtime) 뒤 KEEP_DAYS 지났을 때만 지운다.
export function dayVideosTrashable(videos, lastRenderMs, nowMs) {
  if (!videos.length || !lastRenderMs) return false; // export(렌더)가 없으면 편집 안 끝난 것으로 본다
  if (nowMs - lastRenderMs < KEEP_DAYS * 864e5) return false;
  return videos.every(videoConfirmed);
}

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
async function uploadVideo(tok, file, size) {
  const init = await fetch('https://www.googleapis.com/upload/youtube/v3/videos?uploadType=resumable&part=snippet,status', { method: 'POST', headers: { Authorization: 'Bearer ' + tok, 'Content-Type': 'application/json', 'X-Upload-Content-Type': 'video/*', 'X-Upload-Content-Length': String(size) }, body: JSON.stringify({ snippet: { title: fname(file).replace(/\.[^.]+$/, '') }, status: { privacyStatus: 'unlisted', selfDeclaredMadeForKids: false } }) });
  if (!init.ok) throw Object.assign(new Error('유튜브 시작 ' + init.status + ' ' + (await init.text()).slice(0, 300)), { quota: init.status === 403 });
  const loc = init.headers.get('location'), CH = 16 * 1024 * 1024, fh = await open(file, 'r');
  const next = r => +(r.headers.get('range')?.split('-')[1] ?? -1) + 1;
  let pos = 0, fails = 0;
  try {
    while (true) {
      const n = Math.min(CH, size - pos), buf = Buffer.alloc(n);
      await fh.read(buf, 0, n, pos);
      let r;
      try { r = await fetch(loc, { method: 'PUT', headers: { 'Content-Range': `bytes ${pos}-${pos + n - 1}/${size}` }, body: buf }); } catch { r = { status: 0 }; }
      if (r.status === 200 || r.status === 201) return (await r.json()).id;
      if (r.status === 308) { pos = next(r); fails = 0; continue; }
      if (++fails > 5 || (r.status >= 400 && r.status < 500 && r.status !== 408)) throw new Error('유튜브 업로드 ' + r.status);
      // 끊김: 서버가 어디까지 받았는지 물어 이어간다
      const q = await fetch(loc, { method: 'PUT', headers: { 'Content-Range': `bytes */${size}` } }).catch(() => ({ status: 0 }));
      if (q.status === 200 || q.status === 201) return (await q.json()).id;
      if (q.status === 308) pos = next(q);
    }
  } finally { await fh.close(); }
}
async function ytStatus(tok, id) {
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
async function scan() { // 날짜 폴더 바로 아래 파일
  const out = [];
  for (const root of ROOTS) for (const d of await readdir(root, { withFileTypes: true }).catch(() => [])) {
    if (!d.isDirectory()) continue;
    for (const f of await readdir(join(root, d.name), { withFileTypes: true })) {
      if (!f.isFile()) continue;
      const ext = extname(f.name).toLowerCase(), kind = PHOTO[ext] ? 'photo' : VIDEO[ext] ? 'video' : null;
      const p = join(root, d.name, f.name), s = await stat(p);
      out.push({ path: p, size: s.size, mtime: s.mtimeMs, day: d.name, root, kind, mime: PHOTO[ext] || VIDEO[ext] });
    }
  }
  return out;
}

async function run(opt) {
  const db = await readJson(dbFile, { files: {} }), now = Date.now(), report = { uploaded: [], trashed: [], failed: [], notes: [] };
  const files = await scan(), tok = opt.dry ? null : await accessToken();
  const byHash = new Map(Object.values(db.files).map(r => [r.hash, r]));
  let nP = opt.photos, nV = opt.videos, quota = false;
  const rec = async f => { // 경로+크기가 같으면 기록 그대로, 아니면 해시로 같은 파일(이동·이름변경)을 찾는다
    const r = db.files[f.path];
    if (r && r.size === f.size) return r;
    const hash = await sha256(f.path), same = byHash.get(hash);
    return same ? { ...same, path: f.path } : { hash, size: f.size, path: f.path };
  };
  const keep = async r => { db.files[r.path] = r; byHash.set(r.hash, r); await saveJson(dbFile, db); };
  for (const f of files.filter(f => f.kind)) {
    const r = await rec(f);
    try {
      if (f.kind === 'photo' && !r.photoId && nP > 0) {
        nP--;
        if (opt.dry) { report.uploaded.push(f.path + ' (dry)'); continue; }
        r.photoId = await uploadPhoto(tok, f.path, f.mime); r.at = new Date().toISOString(); report.uploaded.push(f.path); await keep(r);
      }
      if (f.kind === 'video' && !quota) {
        if (!r.videoId && nV > 0) {
          nV--;
          if (opt.dry) { report.uploaded.push(f.path + ' (dry)'); continue; }
          r.videoId = await uploadVideo(tok, f.path, f.size); r.at = new Date().toISOString(); report.uploaded.push(f.path); await keep(r);
        }
        if (r.videoId && !r.ytProcessed && !opt.dry) { // 처리완료 확인. 아직이면 다음 실행에서 다시 본다
          const s = await ytStatus(tok, r.videoId);
          r.ytProcessed = s.processed; r.privacy = s.privacy;
          if (s.privacy !== 'unlisted') report.notes.push(`${f.path}: 공개상태 ${s.privacy} (일부공개 아님. API 감사 미승인이면 비공개로 잠김)`);
          await keep(r);
        }
      }
    } catch (e) { report.failed.push(`${f.path}: ${e.message}`); if (e.quota) quota = true; }
  }
  // 사진 휴지통: 업로드 확인된 것만
  if (!opt.dry) for (const f of files.filter(f => f.kind === 'photo')) {
    const r = db.files[f.path];
    if (!photoTrashable(r) || r.size !== f.size) continue;
    if (trash(f.path)) { report.trashed.push(f.path); r.trashed = new Date().toISOString(); } else report.failed.push(f.path + ': 휴지통 이동 실패');
  }
  // 영상 휴지통: 날짜 단위
  for (const day of new Set(files.filter(f => f.kind === 'video').map(f => f.day))) {
    const vids = files.filter(f => f.kind === 'video' && f.day === day);
    const lastRender = Math.max(0, ...files.filter(f => f.day === day && f.root === ROOTS[1]).map(f => f.mtime)); // ponytail: export/<날짜> 최신 파일 시각을 마지막 렌더로 본다
    if (!opt.dry && dayVideosTrashable(vids.map(v => db.files[v.path]), lastRender, now))
      for (const v of vids) trash(v.path) ? report.trashed.push(v.path) : report.failed.push(v.path + ': 휴지통 이동 실패');
  }
  await saveJson(dbFile, db);
  console.log(JSON.stringify(report, null, 1));
  if (report.failed.length) process.exitCode = 1;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const a = process.argv.slice(2), n = k => (a.includes(k) ? +a[a.indexOf(k) + 1] : Infinity);
  if (a[0] === 'auth') await auth();
  else if (a[0] === 'run') await run({ photos: n('--photos'), videos: n('--videos'), dry: a.includes('--dry') });
  else console.log('node sync.mjs auth | run [--photos N] [--videos N] [--dry]');
}
