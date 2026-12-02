// 関数の入口を読み込めることを確かめる（部品の入れ忘れは、公開のときまで気づけないため）。
const test = require('node:test');
const assert = require('node:assert/strict');

test('公開する関数の入口を読み込める', () => {
  process.env.GCLOUD_PROJECT = process.env.GCLOUD_PROJECT || 'demo-clipdesk';
  assert.deepEqual(Object.keys(require('./index')), ['sendPushOnNotification', 'sendStaffInvite', 'syncRequestSummary', 'handoffEditor',
    'syncStaffDirectoryFromProfile', 'syncStaffDirectoryFromRole']);
});

test('共有用の案件概要に指示書や素材を含めない', () => {
  const { requestSummary } = require('./request_summary');
  const publicData = requestSummary({
    requesterId: 'r', status: 'editing', reviewReason: 'private',
    brief: { videoType: 'PR', purpose: 'private', scenes: ['private'] },
    attachments: [{ path: 'private' }], revisionNote: 'private',
  });
  assert.equal(publicData.brief.videoType, 'PR');
  assert.equal(JSON.stringify(publicData).includes('private'), false);
});

test('引き継ぎは担当と履歴・通知を同じ処理で更新し、権限のない操作を拒否する', async () => {
  const { handoffEditor } = require('./editor_handoff');
  const records = new Map([
    ['roles/manager', { role: 'staff', manager: true }],
    ['roles/new', { role: 'staff' }],
    ['users/new', { name: '新担当' }],
    ['requests/r1', { requesterId: 'owner', editorId: 'old', status: 'revision', title: '動画' }],
  ]);
  const writes = [];
  let nextId = 0;
  const collection = (path) => ({
    doc(id = 'auto' + (++nextId)) {
      const document = path + '/' + id;
      return { document, collection: (name) => collection(document + '/' + name) };
    },
  });
  const db = {
    collection,
    runTransaction: (run) => run({
      get: async (ref) => ({ data: () => records.get(ref.document) }),
      update: (ref, data) => writes.push([ref.document, data]),
      set: (ref, data) => writes.push([ref.document, data]),
    }),
  };
  const data = { requestId: 'r1', expectedEditorId: 'old', nextEditorId: 'new', reason: '休暇のため' };

  await assert.rejects(handoffEditor({ db, uid: 'new', data }), { code: 'permission-denied' });
  await assert.rejects(
    handoffEditor({ db, uid: 'manager', data: { ...data, expectedEditorId: 'someone-else' } }),
    { code: 'failed-precondition' },
  );
  assert.equal(writes.length, 0);
  await handoffEditor({ db, uid: 'manager', data });
  assert.equal(writes.length, 4);
  assert.equal(writes[0][1].editorId, 'new');
  assert.equal('status' in writes[0][1], false);
  assert.equal(writes[1][1].reason, '休暇のため');
  assert.deepEqual(writes.slice(2).map(([, value]) => value.recipientId), ['owner', 'new']);
});

test('スタッフ名簿には表示名だけを同期し、登録解除された人を除く', async () => {
  const { syncStaffDirectory } = require('./staff_directory');
  const profile = {
    exists: true,
    data: () => ({ name: '表示名', email: 'private@example.com', phone: 'private' }),
  };
  const actions = [];
  let role = 'staff';
  const db = {
    collection: (name) => ({ doc: (id) => name + '/' + id }),
    runTransaction: (run) => run({
      getAll: async () => [{ data: () => ({ role }) }, profile],
      set: (...args) => actions.push(args),
      delete: (...args) => actions.push(args),
    }),
  };
  await syncStaffDirectory(db, 'user');
  role = null;
  await syncStaffDirectory(db, 'user');
  assert.deepEqual(actions, [
    ['staffDirectory/user', { name: '表示名' }],
    ['staffDirectory/user'],
  ]);
});
