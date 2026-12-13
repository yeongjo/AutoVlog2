// npm test (node --test strips the TypeScript types of preview.ts)
import test from 'node:test';
import assert from 'node:assert/strict';
import { starts, locate, musicAt, musicStart, talkSpans, bgmGain, subtitleAt, selAfterRemove, dropAt, reorder, uploadStatus, trimAt, dragEdge, follow, MIN_CUT } from '../src/preview.ts';

const near = (a, b) => assert.ok(Math.abs(a - b) < 1e-9, `${a} != ${b}`);

test('timeline second maps to cut and offset', () => {
  const durs = [2, 4, 1.5];
  assert.deepEqual(starts(durs), [0, 2, 6, 7.5]);
  assert.deepEqual(locate(durs, 0), [0, 0]);
  assert.deepEqual(locate(durs, 1.99), [0, 1.99]);
  assert.deepEqual(locate(durs, 2), [1, 0]); // a boundary belongs to the next cut
  assert.deepEqual(locate(durs, 6.5), [2, 0.5]);
  assert.deepEqual(locate(durs, 99), [2, 1.5]);
  assert.deepEqual(locate(durs, -1), [0, 0]);
});

test('BGM follows the pin and loops', () => {
  near(musicAt(10, musicStart(30, null, 60, 100), 100), 40);
  // end pin 50 on a 60 s video of a 100 s song: starts at 90, wraps, ends exactly on 50
  const s = musicStart(0, 50, 60, 100);
  near(s, 90);
  near(musicAt(60, s, 100), 50);
  near(musicAt(5, s, 100), 95);
});

test('speech moves onto the timeline and ducks the BGM', () => {
  const cuts = [{ start: 0, end: 2 }, { start: 10, end: 14, speech: [{ start: 9, end: 11, text: 'a' }, { start: 13, end: 20, text: 'b' }] }];
  assert.deepEqual(talkSpans(cuts), [[2, 3], [5, 6]]);
  const sp = talkSpans(cuts);
  near(bgmGain(sp, 0.5, 100), 0.5);
  near(bgmGain(sp, 2.5, 100), 0.125);
  near(bgmGain(sp, 1.875, 100), 0.5 * (1 - 0.75 * 0.5)); // halfway down the ramp
  near(bgmGain([], 100 - 0.75, 100), 0.25); // fade-out
});

test('caption wins over the raw lines', () => {
  const c = { start: 10, end: 14, speech: [{ start: 11, end: 12, text: 'raw' }] };
  assert.equal(subtitleAt(c, 1.5), 'raw');
  assert.equal(subtitleAt(c, 0.5), '');
  assert.equal(subtitleAt({ ...c, caption: 'fixed' }, 0.5), 'fixed');
  assert.equal(subtitleAt({ ...c, caption: '' }, 1.5), '');
});

test('deleting a cut selects the next one, or the one before at the end', () => {
  assert.equal(selAfterRemove(1, 4), 1); // the old #2 is now at index 1
  assert.equal(selAfterRemove(3, 4), 2);
  assert.equal(selAfterRemove(0, 1), 0);
});

test('a dragged card lands in the gap it was dropped at', () => {
  const l = ['a', 'b', 'c', 'd'];
  assert.deepEqual(reorder(l, 0, 3), [['b', 'c', 'a', 'd'], 2]); // before d
  assert.deepEqual(reorder(l, 0, 4), [['b', 'c', 'd', 'a'], 3]); // after the last
  assert.deepEqual(reorder(l, 3, 1), [['a', 'd', 'b', 'c'], 1]);
  assert.deepEqual(reorder(l, 1, 1), [l, 1]); // its own gaps change nothing
  assert.deepEqual(reorder(l, 1, 2), [l, 1]);
  // 2-column grid of 100x80 cards: right half of the second card = after it, left half of the third = before it
  const r = [[0, 0], [110, 0], [0, 90], [110, 90]].map(([left, top]) => ({ left, top, width: 100, height: 80 }));
  assert.deepEqual(dropAt(r, 190, 40), [1, true]);
  assert.deepEqual(dropAt(r, 20, 120), [2, false]);
  assert.deepEqual(dropAt(r, 300, 500), [3, true]); // far below the last card
});

test('render progress says the stage and estimates the time left', async () => {
  const { renderStatus } = await import('../src/preview.ts');
  assert.deepEqual(renderStatus(['cut', 0, 35], 3), { label: '컷 1/35 만드는 중', frac: 0, left: null });
  const s = renderStatus(['cut', 10, 35], 20); // 2 s per cut: 25 to go + 3.5 s tail
  assert.equal(s.label, '컷 11/35 만드는 중');
  near(s.left, 57);
  near(s.frac, 0.9 * 10 / 35);
  assert.equal(renderStatus(['cut', 35, 35], 70).label, '컷 35/35 만드는 중');
  assert.deepEqual(renderStatus(['mix', 35, 35], 80), { label: '소리 맞추는 중', frac: 0.93, left: null });
});

test('upload progress: percent, megabytes, time left', () => {
  const MB = 1024 * 1024;
  assert.deepEqual(uploadStatus([120 * MB, 350 * MB], 48), { label: '유튜브 올리는 중 34%', frac: 120 / 350, mb: '120/350MB', left: 48 * 230 / 120 });
  assert.equal(uploadStatus([0, 0], 0).label, '유튜브 올리는 중 0%'); // before the first line (hashing)
  assert.equal(uploadStatus([0, 10 * MB], 3).left, null);
});

test('Q/W trim the playing cut; a photo only changes length', () => {
  const v = { kind: 'video', start: 10, end: 14, duration: 30 }, p = { kind: 'photo', start: 0, end: 2, duration: 0 };
  assert.deepEqual(trimAt(v, 1.5, 'in'), { start: 11.5, end: 14 });
  assert.deepEqual(trimAt(v, 1.5, 'out'), { start: 10, end: 11.5 });
  assert.deepEqual(trimAt(p, 0.5, 'in'), { start: 0, end: 1.5 });
  assert.deepEqual(trimAt(p, 0.8, 'out'), { start: 0, end: 0.8 });
  assert.equal(trimAt(v, 3.8, 'in'), null); // under MIN_CUT
  assert.equal(trimAt(v, 0.2, 'out'), null);
});

test('boundary drag rolls two cuts, edges trim one, video stays inside its source', () => {
  const l = [{ kind: 'video', start: 2, end: 5, duration: 6 }, { kind: 'video', start: 1, end: 4, duration: 10 }, { kind: 'photo', start: 0, end: 2, duration: 0 }];
  let [n, d] = dragEdge(l, 1, 0.5);
  assert.deepEqual([n[0].end, n[1].start, d], [5.5, 1.5, 0.5]);
  [n, d] = dragEdge(l, 1, 3); // cut 0 can only grow to its source end (6)
  assert.deepEqual([n[0].end, n[1].start, d], [6, 2, 1]);
  [n, d] = dragEdge(l, 1, -5); // cut 1 cannot start before 0
  assert.deepEqual([n[0].end, n[1].start, d], [4, 0, -1]);
  [n] = dragEdge(l, 2, 1); // video end grows, the photo after it shortens from its end
  assert.deepEqual([n[1].end, n[2].start, n[2].end], [5, 0, 1]);
  [n, d] = dragEdge(l, 3, -9); // last edge: the photo keeps MIN_CUT
  assert.deepEqual([n[2].end, d], [MIN_CUT, MIN_CUT - 2]);
  [n, d] = dragEdge(l, 0, -9); // first edge: back to the source's 0
  assert.deepEqual([n[0].start, d], [0, -2]);
});

test('preview keeps its frame across edits', () => {
  const a = { id: 'a', kind: 'video', start: 0, end: 2 }, b = { id: 'b', kind: 'video', start: 10, end: 14 }, c = { id: 'c', kind: 'photo', start: 0, end: 1 };
  near(follow([a, b, c], [a, b, c], 3), 3);
  near(follow([a, b, c], [b, a, c], 3), 1); // b moved first: same frame, 1 s in
  near(follow([a, b, c], [a, { ...b, start: 11 }, c], 3), 2); // Q at 11 s: the cut's new start
  near(follow([a, b, c], [a, { ...b, end: 11 }, c], 3.5), 3); // W before the frame: held at the cut's end
  near(follow([a, b, c], [a, c], 3), 2); // b deleted: c slid in
  near(follow([a, b, c], [a, b], 6.5), 2); // the last deleted: the one before
  near(follow([a, b, c], [], 3), 0);
});

test('zoomed bar: cut art slices, pointer-anchored zoom, head stays on screen', async () => {
  const { artSlice, tiles, zoomAt, keepInView } = await import('../src/preview.ts');
  // 2..4 s of a 10 s strip of 10 frames, cell 100 px (50 px/s), 40 px frames: 3 tiles (last cropped) at 2, 2.8, 3.6 s
  assert.deepEqual(tiles(2, 10, 10, 100, 40, 50), [2, 2, 3]);
  assert.deepEqual(tiles(9.5, 10, 10, 30, 40, 50), [9]); // narrower than a frame: one, cropped
  assert.deepEqual(tiles(0, 1, 2, 1000, 40, 50).at(-1), 1); // never past the last frame
  // 2..4 s of a 10 s strip: image 5× the cell, slid 2 cells left = 25% of the 4-cell overhang
  assert.deepEqual(artSlice(2, 4, 10), { size: '500%', pos: '25%' });
  assert.deepEqual(artSlice(6, 10, 10).pos, '100%');
  assert.deepEqual(artSlice(0, 1.3, 0), { size: '100%', pos: '0%' }); // photo: no source length
  // 1000 px view, pointer at 250 px: the bar point under it stays under it
  const [z, s] = zoomAt(1, 4, 20, 0, 250, 1000);
  assert.equal(z, 4); near((s + 250) / (1000 * z), 250 / 1000);
  const [z2, s2] = zoomAt(4, 2, 20, s, 600, 1000);
  near((s2 + 600) / (1000 * z2), (s + 600) / 4000);
  assert.deepEqual(zoomAt(2, 0.5, 20, 300, 100, 1000), [1, 0]); // back to fit: no scroll left
  assert.equal(zoomAt(1, 99, 8, 0, 0, 1000)[0], 8);
  assert.equal(keepInView(500, 0, 1000), 0);
  assert.equal(keepInView(1500, 0, 1000), 1300);
  assert.equal(keepInView(100, 800, 1000), 0);
});
