// npm test: the upload script's pure rules (what may be uploaded/trashed, final title, no double upload)
import test from 'node:test';
test('upload-sync rules', () => import('../tools/upload-sync/check.mjs'));
