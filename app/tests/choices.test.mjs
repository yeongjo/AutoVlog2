import test from 'node:test';
import assert from 'node:assert/strict';
import { variant, changes, styles } from '../src/choices.ts';

const video = { kind: 'video', id: 'a', path: 'a', taken_at: 'b', duration: 12, start: 0, end: 2, analysis: { candidates: [
  { start: 0, end: 2, aesthetic: 1, motion: 0, audio: 0, score: 0 },
  { start: 10, end: 12, aesthetic: 0, motion: 1, audio: 1, score: 1 },
] } };
const photo = { kind: 'photo', id: 'b', path: 'b', taken_at: 'a', start: 0, end: 1.3 };

test('preview variants preserve the input, use different moments and stay inside footage', () => {
  const [calm, peak, diary] = styles.map(s => variant([video,photo], s));
  assert.equal(calm[0].start, 0);
  assert.equal(peak[0].start, 10);
  assert.equal(peak[0].end, 12);
  assert.equal(diary[0].id, photo.id);
  assert.equal(video.end, 2);
  assert.equal(photo.end, 1.3);
});
test('manual changes replace drag samples, preserve undo and ignore photo edits', () => {
  const next = {...video, start: 1};
  const before = changes({}, [video,photo], [next]);
  const after = changes(before, [next], []);
  assert.deepEqual(Object.keys(before), ['a']);
  assert.equal(before.a.start, 1);
  assert.equal(before.a.liked, true);
  assert.equal(after.a.liked, false);
});
