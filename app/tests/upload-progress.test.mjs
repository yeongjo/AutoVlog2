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
  const yt = await fakeYoutube(), dir = mkdtempSync(join(tmpdir(), 'upsync-')), cam = join(dir, 'cam', '260101');
  mkdirSync(cam, { recursive: true });
  const size = 8 * 1024 * 1024 * 2 + 12345; // three chunks, the last one short
  writeFileSync(join(cam, 'a.mp4'), Buffer.alloc(size, 1));
  writeFileSync(join(cam, 'b.mp4'), Buffer.alloc(1000, 2));
  const env = { UPSYNC_YT_UPLOAD: yt.url, UPSYNC_HOME: join(dir, 'home'), UPSYNC_CAM: join(dir, 'cam'), UPSYNC_EXPORT: join(dir, 'export') };
  try {
    const fin = await sync(['final', '260101', join(cam, 'a.mp4')], env);
    assert.equal(fin.result.videoId, 'fakes1');
    assert.deepEqual(fin.progress.map((p) => p[0]), [0, 8388608, 16777216, size]);
    assert.ok(fin.progress.every((p) => p[1] === size && p[2] === 1 && p[3] === 1));
    // the day's originals: a.mp4 is already up (same hash as the final), so only b.mp4 goes, as video 1 of 1
    const day = await sync(['videos', '260101'], env);
    assert.deepEqual(day.result.uploaded, [join(cam, 'b.mp4')]);
    assert.deepEqual(day.progress, [[0, 1000, 1, 1], [1000, 1000, 1, 1]]);
  } finally { yt.close(); }
});
