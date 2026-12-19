import test from 'node:test';
import assert from 'node:assert/strict';
import { stars, order, action, marked, nextGroup, toOpen } from '../src/cull.ts';

const p = (key, auto, mark, group, best = true, files = [key + '.JPG']) => ({ key, files, auto, mark, group, best, size: 1, reasons: [], why: '', edited: false, exported: false, view: '', thumb: '', taken_at: '' });
const five = { rating: 5, rejected: false };

test('a person always wins over the automatic score', () => {
  assert.equal(stars(p('a', 5, { rating: 2, rejected: false }, 0)), 2);
  assert.equal(stars(p('a', 2, five, 0)), 5);
  assert.equal(stars(p('a', 5, { rating: 0, rejected: true }, 0)), 0);
  assert.equal(stars(p('a', 4, null, 0)), 4);
});

test('score order: stars, then the group pick, then capture time; time order is as shot', () => {
  const list = [p('a', 3, null, 0), p('b', 4, null, 1, false), p('c', 4, null, 1, true), p('d', 1, five, 2)];
  assert.deepEqual(order(list, 'score'), [3, 2, 1, 0]);
  assert.deepEqual(order(list, 'time'), [0, 1, 2, 3]);
});

test('keys: stars, clear, reject toggles, moves', () => {
  assert.deepEqual(action('4'), { rate: 4 });
  assert.deepEqual(action('0'), { rate: 0 });
  assert.equal(action('6'), null);
  assert.deepEqual(action('X'), { reject: true });
  assert.deepEqual(action('ArrowUp'), { group: -1 });
  const q = p('a', 3, null, 0);
  assert.deepEqual(marked(q, { rate: 5 }), five);
  assert.equal(marked(q, { rate: 0 }), null, '0 hands the photo back to the automatic score');
  assert.deepEqual(marked(q, { reject: true }), { rating: 0, rejected: true });
  assert.equal(marked(p('a', 3, { rating: 0, rejected: true }, 0), { reject: true }), null);
});

test('up/down jump between groups of similar photos', () => {
  const list = [p('a', 3, null, 0), p('b', 3, null, 0), p('c', 3, null, 1), p('d', 3, null, 1), p('e', 3, null, 2)];
  const ord = [0, 1, 2, 3, 4];
  assert.equal(nextGroup(list, ord, 0, 1), 2);
  assert.equal(nextGroup(list, ord, 3, 1), 4);
  assert.equal(nextGroup(list, ord, 4, 1), 4);
  assert.equal(nextGroup(list, ord, 3, -1), 0, 'to the start of the previous group');
  assert.equal(nextGroup(list, ord, 4, -1), 2);
});

test('RapidRAW gets the 5-star photos (the RAW of a pair), else the one on screen', () => {
  const list = [p('a', 5, null, 0, true, ['a.ARW', 'a.JPG']), p('b', 3, null, 1), p('c', 2, five, 2)];
  assert.deepEqual(toOpen(list, list[1]), ['a.ARW', 'c.JPG']);
  assert.deepEqual(toOpen([list[1]], list[1]), ['b.JPG']);
});
