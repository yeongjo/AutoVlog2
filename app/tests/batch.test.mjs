import test from 'node:test';
import assert from 'node:assert/strict';
import { enqueue, runBatch } from '../src/batch.ts';

test('serial renders, manual edits stay intact, only the failed render retries', async () => {
  let rows = enqueue([], ['D:/A', 'd:/a/', 'B', 'C']);
  const sessions = new Map([['D:/A', JSON.stringify({ cuts: [{ path: 'manual', start: 3, end: 7 }], bgm: 'song', bgmStart: 5 })]]);
  const rendered = [], saved = [];
  let active = 0, plans = 0;
  const mock = async (cmd, args) => {
    const { folder, json } = args;
    if (cmd === 'batch_session') {
      if (json) { saved.push(folder); sessions.set(folder, json); }
      return sessions.get(folder);
    }
    if (cmd === 'scan') return [{ path: folder, kind: 'photo', id: folder }];
    if (cmd === 'ai_edit') { plans++; return args.timeline; }
    assert.equal(cmd, 'render');
    assert.equal(args.batch, true);
    if (folder === 'D:/A') {
      assert.equal(args.bgmStart, 5);
      assert.equal(args.cuts[0].start, 3);
    }
    assert.equal(++active, 1);
    await new Promise(r => setTimeout(r, 5));
    active--;
    rendered.push(folder);
    if (rendered.length === 2) throw Error('encoder');
    return { decode_ok: true, out: folder + '.mp4' };
  };
  const run = () => runBatch(rows, 'fake', new AbortController().signal, mock, next => rows = next);
  await run();
  assert.deepEqual(rows.map(j => j.stage), ['완료', '실패', '완료']);
  rows[1].stage = '대기';
  await run();
  assert.deepEqual(rendered, ['D:/A', 'B', 'C', 'B']);
  assert.deepEqual(saved, ['B', 'C']);
  assert.equal(plans, 2);
  assert.deepEqual(rows.map(j => j.out), ['D:/A.mp4', 'B.mp4', 'C.mp4']);
});

test('cancel during analysis stops before saving and skips remaining folders', async () => {
  const ctrl = new AbortController();
  const calls = [];
  let rows = enqueue([], ['A', 'B']);
  await runBatch(rows, '', ctrl.signal, async cmd => {
    calls.push(cmd);
    if (cmd === 'scan') { ctrl.abort(); return [{ kind: 'photo' }]; }
  }, next => rows = next);
  assert.deepEqual(calls, ['batch_session', 'scan']);
  assert.deepEqual(rows.map(j => j.stage), ['취소', '취소']);
});

test('cancel an active render without losing previous results or starting another render', async () => {
  const ctrl = new AbortController();
  let rows = enqueue([], ['a', 'b', 'c']);
  const calls = [];
  await runBatch(rows, '', ctrl.signal, async (cmd, { folder }) => {
    if (cmd === 'batch_session') return JSON.stringify({ cuts: [{ kind: 'photo', start: 0, end: 1 }] });
    calls.push(folder);
    if (folder === 'b') {
      ctrl.abort();
      throw Error('cancel');
    }
    return { decode_ok: true, out: 'a.mp4' };
  }, next => rows = next);
  assert.deepEqual(calls, ['a', 'b']);
  assert.deepEqual(rows.map(j => j.stage), ['완료', '취소', '취소']);
  assert.equal(rows[0].out, 'a.mp4');
});
