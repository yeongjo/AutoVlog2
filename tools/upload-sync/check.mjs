import assert from 'node:assert/strict';
import { photoResultId, photoTrashable, videoConfirmed, dayVideosTrashable } from './sync.mjs';
const D = 864e5, now = Date.now(), ok = { videoId: 'v', ytProcessed: true };
// 포토: 성공 응답이 확인되기 전엔 id가 없고, id 없으면 지우지 않는다
assert.equal(photoResultId({ newMediaItemResults: [{ status: { message: 'Success' }, mediaItem: { id: 'p1' } }] }), 'p1');
assert.equal(photoResultId({ newMediaItemResults: [{ status: { code: 3, message: 'fail' } }] }), null);
assert.equal(photoResultId({}), null);
assert.equal(photoTrashable({}), false);
assert.equal(photoTrashable(undefined), false);
assert.equal(photoTrashable({ photoId: 'p1' }), true);
// 영상: 처리완료 전, 기록 없음, 30일 미만, 렌더 없음, 하나라도 미확인 → 모두 false
assert.equal(videoConfirmed({ videoId: 'v' }), false);
assert.equal(dayVideosTrashable([ok], now - 31 * D, now), true);
assert.equal(dayVideosTrashable([ok], now - 29 * D, now), false);
assert.equal(dayVideosTrashable([ok], 0, now), false);
assert.equal(dayVideosTrashable([ok, { videoId: 'v2' }], now - 31 * D, now), false);
assert.equal(dayVideosTrashable([ok, undefined], now - 31 * D, now), false);
assert.equal(dayVideosTrashable([], now - 31 * D, now), false);
console.log('check ok');
