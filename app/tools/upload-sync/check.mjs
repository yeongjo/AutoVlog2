import assert from 'node:assert/strict';
import { photoResultId, photoTrashable, videoConfirmed, classify, trashPlan } from './sync.mjs';
const ok = { videoId: 'v', ytProcessed: true };
// 포토: 성공 응답이 확인되기 전엔 id가 없고, id 없으면 지우지 않는다
assert.equal(photoResultId({ newMediaItemResults: [{ status: { message: 'Success' }, mediaItem: { id: 'p1' } }] }), 'p1');
assert.equal(photoResultId({ newMediaItemResults: [{ status: { code: 3, message: 'fail' } }] }), null);
assert.equal(photoResultId({}), null);
assert.equal(photoTrashable({}), false);
assert.equal(photoTrashable({ photoId: 'p1' }), true);
assert.equal(videoConfirmed({ videoId: 'v' }), false);
assert.equal(videoConfirmed(ok), true);
// 올릴 수 있는 것: export의 JPG, cam의 MP4. RAW와 cam 사진은 절대 안 된다(이게 깨지면 실패).
assert.equal(classify('export', 'a.JPG').kind, 'photo');
assert.equal(classify('export', 'a.jpeg').kind, 'photo');
assert.equal(classify('cam', 'a.MP4').kind, 'video');
for (const [role, name] of [['export', 'a.ARW'], ['cam', 'a.ARW'], ['cam', 'a.jpg'], ['cam', 'a.JPG'], ['export', 'a.mp4'], ['export', 'a.dng'], ['cam', 'a.xmp']]) assert.equal(classify(role, name), null, `${role}/${name}`);
// 지우기: 업로드 확인된 것만. 크기가 달라졌거나 기록이 없으면 남긴다.
const f = (path, kind, size = 1) => ({ path, kind, size });
const db = { files: { p1: { photoId: 'x', size: 1 }, p2: { size: 1 }, v1: { ...ok, size: 1 }, v2: { videoId: 'v', size: 1 }, p3: { photoId: 'x', size: 9 } } };
const plan = trashPlan([f('p1', 'photo'), f('p2', 'photo'), f('v1', 'video'), f('v2', 'video'), f('p3', 'photo'), f('nope', 'video')], db);
assert.deepEqual(plan.trash.map(x => x.path), ['p1', 'v1']);
assert.deepEqual(plan.keep.map(x => x.path), ['p2', 'v2', 'p3', 'nope']);
console.log('check ok');
