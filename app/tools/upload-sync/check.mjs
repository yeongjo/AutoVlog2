import assert from 'node:assert/strict';
import { photoResultId, photoTrashable, classify, trashPlan, finalTitle, finalAction, checkDay } from './sync.mjs';
// 포토: 성공 응답이 확인되기 전엔 id가 없고, id 없으면 지우지 않는다
assert.equal(photoResultId({ newMediaItemResults: [{ status: { message: 'Success' }, mediaItem: { id: 'p1' } }] }), 'p1');
assert.equal(photoResultId({ newMediaItemResults: [{ status: { code: 3, message: 'fail' } }] }), null);
assert.equal(photoResultId({}), null);
assert.equal(photoTrashable({}), false);
assert.equal(photoTrashable({ photoId: 'p1' }), true);
// 올리고 지울 수 있는 것: export의 JPG뿐. RAW와 영상(원본·완성본)은 절대 안 된다(이게 깨지면 실패).
assert.equal(classify('a.JPG').kind, 'photo');
assert.equal(classify('a.jpeg').kind, 'photo');
for (const name of ['a.MP4', 'autovlog-20261213-101500.mp4', 'a.ARW', 'a.dng', 'a.xmp']) assert.equal(classify(name), null, name);
// 지우기: 구글포토 업로드 확인된 사진만. 크기가 달라졌거나 기록이 없으면 남긴다.
const f = (path, size = 1) => ({ path, kind: 'photo', size });
const db = { files: { p1: { photoId: 'x', size: 1 }, p2: { size: 1 }, p3: { photoId: 'x', size: 9 } } };
const plan = trashPlan([f('p1'), f('p2'), f('p3'), f('nope')], db);
assert.deepEqual(plan.trash.map(x => x.path), ['p1']);
assert.deepEqual(plan.keep.map(x => x.path), ['p2', 'p3', 'nope']);
// 완성본: 날짜 제목, 같은 파일은 다시 안 올림
assert.equal(finalTitle('260725'), '260725 브이로그');
assert.equal(finalTitle('260724–260726 제주/성산 <3'), '260724–260726 제주/성산 3 브이로그');
for (const ok of ['260725', '2026-10-03', '260522 제주', '260415_체육관꽃']) assert.equal(checkDay(ok), ok);
for (const bad of ['', '..', '../260725', 'a\\b', 'C:']) assert.throws(() => checkDay(bad), bad);
assert.equal(finalAction({ hash: 'h', size: 1 }), 'upload');
assert.equal(finalAction({ hash: 'h', videoId: 'v', final: true }), 'already');
console.log('check ok');
