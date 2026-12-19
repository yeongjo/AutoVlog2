import test from 'node:test';
import assert from 'node:assert/strict';
import { pick, gather, step, resize } from '../src/multi.ts';

const ids = ['a', 'b', 'c', 'd', 'e'];
const list = ids.map((id) => ({ id }));
const order = (l) => l.map((c) => c.id).join('');

test('Ctrl toggles one, Shift takes the range from the anchor, a plain click clears', () => {
  assert.deepEqual(pick(ids, ['a'], 'a', 2, true, false), ['a', 'c']);
  assert.deepEqual(pick(ids, ['a', 'c'], 'c', 0, true, false), ['c']);
  assert.deepEqual(pick(ids, ['a'], 'd', 1, false, true), ['b', 'c', 'd']);
  assert.deepEqual(pick(ids, ['a'], 'c', 3, true, true), ['a', 'c', 'd']);
  assert.deepEqual(pick(ids, [], 'gone', 3, false, true), ['d']);
  assert.deepEqual(pick(ids, ['a', 'c'], 'a', 1, false, false), []);
});

test('picked cuts move together and keep their order', () => {
  assert.equal(order(gather(list, ['b', 'd'], 0)), 'bdace');
  assert.equal(order(gather(list, ['d', 'a'], 5)), 'bcead');
  assert.equal(order(gather(list, ['a', 'e'], 3)), 'bcaed'); // gap between c and d
  assert.equal(gather(list, ['b'], 1), list); // its own gaps change nothing (no undo step)
  assert.equal(gather(list, ['b'], 2), list);
  assert.equal(order(step(list, ['b', 'c', 'e'], -1)), 'bcaed');
  assert.equal(order(step(list, ['a', 'c'], 1)), 'badce');
  assert.equal(step(list, ['a', 'b'], -1), list);
});

test('one length for all picked cuts, only as far as each can go', () => {
  const l = [{ id: 'a', kind: 'photo', start: 0, end: 1.3, duration: 0 }, { id: 'b', kind: 'video', start: 6, end: 8, duration: 9 }, { id: 'c', kind: 'video', start: 0, end: 2, duration: 30 }, { id: 'd', kind: 'photo', start: 0, end: 1, duration: 0 }];
  assert.deepEqual(resize(l, ['a', 'b', 'c'], () => 5).map((c) => c.end), [5, 9, 5, 1]); // b stops at its source's end
  assert.deepEqual(resize(l, ['a', 'c'], (n) => n - 1.5).map((c) => c.end), [0.5, 8, 0.5, 1]);
  assert.equal(resize(l, ['b'], () => 2), l);
  assert.equal(resize(l, ['b'], () => NaN), l);
});
