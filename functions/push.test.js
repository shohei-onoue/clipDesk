const test = require('node:test');
const assert = require('node:assert/strict');

const { content, deliver, recipients } = require('./push');

// roles と pushTokens だけを持つ、最小限の偽物のデータベース。
function fakeDb({ roles = {}, tokens = {} }) {
  const data = { roles: { ...roles }, pushTokens: { ...tokens } };
  const snap = (entries) => ({ docs: entries.map(([id, d]) => ({ id, data: () => d })) });
  return {
    data,
    collection: (name) => ({
      where: (field, op, value) => ({
        get: async () => snap(Object.entries(data[name]).filter(([, d]) =>
          op === 'in' ? value.includes(d[field]) : d[field] === value)),
      }),
      doc: (id) => ({
        get: async () => ({ exists: id in data[name], data: () => data[name][id] }),
        delete: async () => { delete data[name][id]; },
      }),
    }),
  };
}

const roles = {
  req: { role: 'staff' },
  ed: { role: 'editor' },
  ed2: { role: 'staff' },
  other: { role: 'unknown' },
};

test('全員向け（新規依頼）は、スタッフ全員に送る。操作した本人は除く', async () => {
  const db = fakeDb({ roles });
  assert.deepEqual(
    await recipients(db, { audience: 'editors', recipientId: null, actorId: 'req' }),
    ['ed', 'ed2']);
});

test('個人向けは相手だけ。削除されたスタッフと本人には送らない', async () => {
  const db = fakeDb({ roles });
  const to = (recipientId, actorId = 'req') =>
    recipients(db, { audience: 'user', recipientId, actorId });
  assert.deepEqual(await to('ed'), ['ed']);
  assert.deepEqual(await to('gone'), []);
  assert.deepEqual(await to('other'), []);
  assert.deepEqual(await to('req'), []);
});

test('題名は「：」より前、本文は後ろ', () => {
  assert.deepEqual(content('新規依頼：夏の紹介：第2弾'), { title: '新規依頼', body: '夏の紹介：第2弾' });
  assert.deepEqual(content('お知らせです'), { title: 'Clip Desk', body: 'お知らせです' });
  assert.deepEqual(content(''), { title: 'Clip Desk', body: '新しい通知があります' });
});

test('相手の全端末に送り、使えない宛先だけ消す', async () => {
  const db = fakeDb({
    roles,
    tokens: {
      alive: { uid: 'ed' }, dead: { uid: 'ed' }, busy: { uid: 'ed' }, mine: { uid: 'req' },
    },
  });
  const messages = [];
  const messaging = {
    sendEach: async (list) => {
      messages.push(...list);
      const responses = list.map((m) => {
        if (m.token === 'dead') {
          return { success: false, error: { code: 'messaging/registration-token-not-registered' } };
        }
        if (m.token === 'busy') return { success: false, error: { code: 'messaging/internal-error' } };
        return { success: true };
      });
      const ok = responses.filter((r) => r.success).length;
      return { responses, successCount: ok, failureCount: list.length - ok };
    },
  };
  const result = await deliver({
    db,
    messaging,
    notificationId: 'r1_review_1',
    notification: {
      audience: 'user', recipientId: 'ed', actorId: 'req',
      requestId: 'r1', type: 'reviewRequested', message: '初稿が届きました：題名',
    },
  });
  assert.deepEqual(result, {
    recipients: 1, sent: 1, failed: 2, removed: 1,
    errors: ['messaging/internal-error', 'messaging/registration-token-not-registered'],
  });
  assert.deepEqual(messages.map((m) => m.token).sort(), ['alive', 'busy', 'dead']);
  assert.deepEqual(messages[0].data, {
    title: '初稿が届きました', body: '題名', notificationId: 'r1_review_1',
    requestId: 'r1', type: 'reviewRequested', recipientUid: 'ed',
  });
  assert.deepEqual(Object.keys(db.data.pushTokens).sort(), ['alive', 'busy', 'mine']);
});

test('全員向けでも、通知には端末の持ち主を入れる', async () => {
  const db = fakeDb({ roles, tokens: { a: { uid: 'ed' }, b: { uid: 'ed2' } } });
  const messages = [];
  const messaging = {
    sendEach: async (list) => {
      messages.push(...list);
      return {
        responses: list.map(() => ({ success: true })), successCount: list.length, failureCount: 0,
      };
    },
  };
  await deliver({
    db, messaging, notificationId: 'r1_new',
    notification: { audience: 'editors', actorId: 'req', requestId: 'r1', type: 'newRequest' },
  });
  assert.deepEqual(
    messages.map((m) => [m.token, m.data.recipientUid]).sort(),
    [['a', 'ed'], ['b', 'ed2']]);
});

test('宛先がなければ送らない', async () => {
  const messaging = { sendEach: async () => assert.fail('送らないはず') };
  const result = await deliver({
    db: fakeDb({ roles }), messaging, notificationId: 'n',
    notification: { audience: 'user', recipientId: 'ed', actorId: 'req' },
  });
  assert.equal(result.sent, 0);
});
