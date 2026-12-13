// npm test: sync.mjs uploads in chunks to a fake YouTube and prints progress lines 0 -> 100% before its one-line result
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdtempSync, mkdirSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fakeYoutube } from './fake-youtube.mjs';

const script = join(import.meta.dirname, '../tools/upload-sync/sync.mjs');
function sync(args, env) {
  return new Promise((ok) => {
    const p = spawn(process.execPath, [script, ...args], { env: { ...process.env, UPSYNC_DRY: '1', ...env } });
    let out = '';
    p.stdout.on('data', (d) => (out += d));
    p.on('close', () => { const lines = out.trim().split('\n').map((l) => JSON.parse(l)); ok({ progress: lines.filter((l) => l.progress).map((l) => l.progress), result: lines.at(-1) }); });
  });
}

test('chunked upload reports progress from 0 to the whole file', async () => {
  const yt = await fakeYoutube(), dir = mkdtempSync(join(tmpdir(), 'upsync-')), cam = join(dir, 'out');
  mkdirSync(cam, { recursive: true });
  const size = 8 * 1024 * 1024 * 2 + 12345; // three chunks, the last one short
  writeFileSync(join(cam, 'a.mp4'), Buffer.alloc(size, 1));
  const env = { UPSYNC_YT_UPLOAD: yt.url, UPSYNC_HOME: join(dir, 'home'), UPSYNC_EXPORT: join(dir, 'export') };
  try {
    const fin = await sync(['final', '260101', join(cam, 'a.mp4')], env);
    assert.equal(fin.result.videoId, 'fakes1');
    assert.deepEqual(fin.progress.map((p) => p[0]), [0, 8388608, 16777216, size]);
    assert.ok(fin.progress.every((p) => p.length === 2 && p[1] === size));
    // the original-video backup is gone: the script refuses it instead of uploading
    assert.ok(!(await sync(['videos', '260101'], env)).result.videoId);
  } finally { yt.close(); }
});
