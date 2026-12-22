import test from 'node:test';
import assert from 'node:assert/strict';
import { insertByTime, keepPinned, run, replaceRun, carry, archive, unused, ready, slim, hydrate, overflows, subtitleProblems, inspect } from '../src/assist.ts';
import { fromClips, timelineOf } from '../src/batch.ts';
import { styles, variant } from '../src/choices.ts';

const v = (id, start, end, more = {}) => ({ kind: 'video', id, path: more.path ?? id, taken_at: more.path ?? id, duration: 60, start, end, ...more });
const photo = (id, more = {}) => ({ kind: 'photo', id, path: id, taken_at: id, duration: 2, start: 0, end: 1.3, ...more });
const pin = { pinned: true };
const pinsOf = (l) => l.filter((c) => c.pinned);

test('pinned cuts survive any plan: span, length and order', () => {
  const before = [v('a', 1, 3), v('b', 10, 11.2, pin), photo('p', { end: 4, ...pin }), v('c', 5, 9), v('d', 0, 2, pin)];
  const clip = (c, start, dur) => ({ sourceId: c, start, dur });
  const plans = [
    [],                                                                   // nothing at all
    fromClips([clip('d', 30, 3), clip('a', 1, 2)], before),               // left out
    fromClips([clip('d', 0.1, 2), clip('p', 0, 1.3), clip('a', 1, 2), clip('b', 9.5, 3), clip('c', 5, 3)], before), // reversed and trimmed
    ...styles.map((s) => variant(before, s)),                             // same ids, other lengths, sorted by time
    [...before].reverse().map((c) => ({ ...c, end: c.start + 1 })),
  ];
  for (const plan of plans) {
    const out = keepPinned(before, plan);
    assert.deepEqual(pinsOf(out), pinsOf(before));
    pinsOf(out).forEach((c, i) => assert.equal(c, pinsOf(before)[i]));
    assert.equal(new Set(out.map((c) => c.id)).size, out.length, 'unique ids');
    assert.deepEqual(keepPinned(before, out), out, 'applying twice changes nothing');
  }
  // the plan's own copy of a pinned moment is replaced in place, another moment of that video stays
  const out = keepPinned(before, plans[2]);
  assert.deepEqual(out.map((c) => [c.path, c.start]), [['a', 1], ['b', 10], ['p', 0], ['d', 0], ['c', 5]]);
  assert.deepEqual(keepPinned(before, plans[1]).filter((c) => !c.pinned).map((c) => [c.path, c.start]), [['d', 30], ['a', 1]]);
  // without pins a plan passes through
  assert.deepEqual(keepPinned([v('a', 1, 3)], [v('x', 0, 1)]), [v('x', 0, 1)]);
});

test('a new clip of a pinned source is not itself pinned', () => {
  const list = [v('a', 1, 3, pin)];
  const [c] = fromClips([{ sourceId: 'a', start: 20, dur: 2 }], list);
  assert.ok(!c.pinned && c.id !== 'a');
});

test('a range re-edit leaves every other cut untouched', () => {
  const cuts = ['a', 'b', 'c', 'd', 'e'].map((id, i) => v(id, i, i + 2, id === 'c' ? pin : {}));
  assert.deepEqual(run([3, 1, 2, 2], 5), [1, 3]);
  for (const bad of [[], [1, 3], [-1, 0], [4, 5]]) assert.equal(run(bad, 5), null);
  const part = cuts.slice(1, 4);
  const plan = fromClips([{ sourceId: 'd', start: 40, dur: 3 }, { sourceId: 'b', start: 30, dur: 2 }], part);
  const out = replaceRun(cuts, part, plan);
  assert.equal(out[0], cuts[0]);
  assert.equal(out.at(-1), cuts[4]);
  assert.ok(out.includes(cuts[2]));
  assert.equal(out.length, 5);
  // edited meanwhile: an outside change is kept, a changed range refuses
  const moved = [{ ...cuts[0], end: 9 }, ...cuts.slice(1)];
  assert.equal(replaceRun(moved, part, plan)[0], moved[0]);
  assert.equal(replaceRun(cuts.filter((c) => c.id !== 'b'), part, plan), null);
  assert.equal(replaceRun([cuts[0], cuts[2], cuts[1], cuts[3]], part, plan), null);
  // taste signals: outside and deleted ones stay, the replaced cut's goes
  const sig = { a: 1, b: 1, gone: 1 };
  assert.deepEqual(Object.keys(carry(sig, cuts, out, true)), ['a', 'gone']);
  assert.deepEqual(Object.keys(carry(sig, cuts, plan, false)), []);
});

test('the pool keeps every dropped source once and lists what is off the timeline', () => {
  const raw = v('a', 0, 0), done = v('a1', 3, 5, { path: 'a', analysis: { candidates: [] }, ...pin, caption: 'x' });
  const burst = photo('p', { excluded: true });
  const pool = archive([burst, raw], [done, photo('q')]);
  assert.deepEqual(pool.map((c) => c.path), ['p', 'a', 'q']);
  assert.ok(pool[1].analysis && !pool[1].pinned && pool[1].caption === undefined);
  assert.equal(archive(pool, [raw]), pool, 'nothing new: same list');
  assert.deepEqual(unused(pool, [photo('q')]).map((c) => c.path), ['a', 'p']);
});

test('a folder added to a set comes in by time and leaves the edit alone', () => {
  const cuts = [v('e', 3, 4), v('b', 1, 2, pin), v('b', 8, 9), photo('g')]; // reordered by hand, one source used twice
  const out = insertByTime(cuts, [photo('h'), photo('c'), v('a', 0, 2), photo('f')]);
  assert.deepEqual(out.map((c) => c.id), ['a', 'c', 'e', 'b', 'b', 'f', 'g', 'h']);
  assert.deepEqual(out.filter((c) => cuts.includes(c)), cuts, 'the same cuts, in their own order');
});

test('a source is analyzed once, on its best span, and photos need nothing', async () => {
  const calls = [];
  const call = async (cmd) => { calls.push(cmd); if (cmd === 'transcribe') throw Error('off'); return { analyze: { proxy: 'x', candidates: [{ start: 4, end: 6 }] }, protect: [4, 7], clip_onsets: [5] }[cmd]; };
  const c = await ready(v('a', 0, 0), call);
  assert.deepEqual([c.start, c.end, c.speech, c.onsets], [4, 7, [], [5]]);
  assert.equal(await ready(c, call), c);
  assert.equal((await ready(photo('p', { end: 0 }), call)).end, 1.3);
  assert.equal(calls.length, 4);
});

test('a version drops the analysis and gets it back', () => {
  const full = [v('a', 1, 3, { analysis: { candidates: [], shake: [1] }, speech: [], onsets: [1], caption: '안녕', ...pin }), photo('p')];
  const s = JSON.parse(JSON.stringify(slim(full)));
  assert.ok(!s[0].analysis && s[0].caption === '안녕' && s[0].pinned);
  assert.deepEqual(hydrate(s, full), full);
  assert.equal(hydrate(s, [])[0].analysis, undefined);
});

test('subtitle and source problems point at their cut; a clean edit has none', async () => {
  const say = (start, end, text = '안녕하세요') => ({ start, end, text });
  const at = (cuts) => subtitleProblems(cuts).map((p) => [p.id, p.text]);
  const speech = [say(2, 6)];
  assert.deepEqual(at([v('a', 1, 4, { speech })]), [['a', '자막이 뒤에서 끊김']]);
  assert.deepEqual(at([v('a', 3, 4, { speech })]), [['a', '자막이 앞뒤에서 끊김']]);
  assert.deepEqual(at([v('a', 1, 5.9, { speech }), v('b', 2, 6, { speech: [say(2, 6, ' ')] })]), []);
  // split in two, the line goes on in the next cut; apart, it breaks off
  const [a, b] = [v('a', 1, 4, { speech, path: 'x' }), v('b', 4, 7, { speech, path: 'x' })];
  assert.deepEqual(at([a, b]), []);
  assert.equal(at([b, a]).length, 2);
  assert.deepEqual(at([v('a', 1, 4, { speech, caption: '고친 자막' }), v('b', 1, 4, { speech, caption: '' }), photo('p')]), []);
  assert.deepEqual(at([v('a', 1, 4, { caption: 'https://' + 'a'.repeat(90) })]), [['a', '자막이 화면 밖으로 나감']]);
  assert.ok(!overflows('가'.repeat(46 * 20)) && overflows('가'.repeat(46 * 20 + 1)) && !overflows('가나다라 '.repeat(30)) && overflows('a\n'.repeat(21)));

  const call = async (cmd, x) => (cmd === 'missing_files' ? x.paths.filter((p) => p.startsWith('gone')) : x.spans.map((s) => (s.path === 'mute' ? 2 : 0)));
  const list = [v('a', 1, 3), v('mute', 1, 3), v('gone', 1, 3), photo('p')];
  assert.deepEqual((await inspect(list, '', true, call)).map((p) => [p.kind, p.id]), [['missing', 'gone'], ['silent', 'mute']]);
  assert.deepEqual((await inspect(list, 'gone.mp3', true, call)).map((p) => [p.kind, p.id]), [['missing', undefined], ['missing', 'gone']]);
  assert.deepEqual(await inspect([v('a', 1, 3), photo('p')], '', true, call), []);
});

test('old sessions have no pins and still make a timeline', () => {
  assert.deepEqual(keepPinned([v('a', 1, 3)], []), []);
  assert.deepEqual(timelineOf([v('a', 1, 3)]), [{ sourceId: 'a', start: 1, dur: 2, subtitle: null }]);
});
