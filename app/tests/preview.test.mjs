// npm test (node --test strips the TypeScript types of preview.ts)
import test from 'node:test';
import assert from 'node:assert/strict';
import { starts, locate, musicAt, musicStart, talkSpans, bgmGain, subtitleAt, selAfterRemove, dropAt, reorder, uploadStatus } from '../src/preview.ts';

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

test('upload progress: percent, megabytes, time left, video n of a day', () => {
  const MB = 1024 * 1024;
  assert.deepEqual(uploadStatus([120 * MB, 350 * MB, 1, 1], 48), { label: '유튜브 올리는 중 34%', frac: 120 / 350, mb: '120/350MB', left: 48 * 230 / 120 });
  assert.equal(uploadStatus([0, 0, 0, 0], 0).label, '유튜브 올리는 중 0%'); // before the first line (hashing)
  assert.equal(uploadStatus([0, 10 * MB, 2, 5], 3).left, null);
  assert.equal(uploadStatus([10 * MB, 10 * MB, 2, 5], 3).label, '영상 2/5 · 유튜브 올리는 중 100%');
});
