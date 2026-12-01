// 関数の入口を読み込めることを確かめる（部品の入れ忘れは、公開のときまで気づけないため）。
const test = require('node:test');
const assert = require('node:assert/strict');

test('入口を読み込めて、送信の関数がある', () => {
  process.env.GCLOUD_PROJECT = process.env.GCLOUD_PROJECT || 'demo-clipdesk';
  assert.deepEqual(Object.keys(require('./index')), ['sendPushOnNotification']);
});
