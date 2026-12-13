// A stand-in for YouTube's resumable upload endpoint (only what sync.mjs uses): POST starts a session,
// PUT with Content-Range stores a chunk and answers 308 + Range until the last byte, then 200 {id}.
// Standalone for trying the app: node tests/fake-youtube.mjs [ms per chunk]  -> prints the URL for UPSYNC_YT_UPLOAD
import { createServer } from 'node:http';
import { fileURLToPath } from 'node:url';

export function fakeYoutube(delayMs = 0) {
  const got = new Map(); // session -> bytes received
  let n = 0;
  const srv = createServer((q, s) => {
    const chunks = [];
    q.on('data', (d) => chunks.push(d)).on('end', () => setTimeout(() => {
      const base = `http://127.0.0.1:${srv.address().port}`;
      if (q.method === 'POST') { const id = `s${++n}`; got.set(id, 0); return s.writeHead(200, { location: `${base}/up/${id}` }).end(); }
      const id = q.url.split('/').pop(), [, a, b, size] = /bytes (\d+)-(\d+)\/(\d+)/.exec(q.headers['content-range']).map(Number);
      const len = Buffer.concat(chunks).length;
      if (a !== got.get(id) || len !== b - a + 1) return s.writeHead(400).end('bad range');
      got.set(id, b + 1);
      if (b + 1 < size) return s.writeHead(308, { range: `bytes=0-${b}` }).end();
      s.writeHead(200, { 'content-type': 'application/json' }).end(JSON.stringify({ id: `fake${id}` }));
    }, q.method === 'PUT' ? delayMs : 0));
  });
  return new Promise((ok) => srv.listen(0, '127.0.0.1', () => ok({ url: `http://127.0.0.1:${srv.address().port}/upload`, close: () => srv.close() })));
}

if (process.argv[1] === fileURLToPath(import.meta.url)) console.log((await fakeYoutube(+(process.argv[2] ?? 300))).url);
