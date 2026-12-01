// 送る相手の決め方と、通知の中身。Firebase の部品は引数で受け取る（テストで差し替える）。

// アプリを使えるスタッフの役割（旧データの requester／editor も同じ扱い。firestore.rules と同じ）。
const STAFF_ROLES = ['staff', 'requester', 'editor'];

// この理由で送れなかった宛先は、もう使えないので消す。
const DEAD_TOKEN_CODES = [
  'messaging/registration-token-not-registered',
  'messaging/invalid-registration-token',
];

// 一度に送れる数の上限。
const BATCH = 500;

// 通知を受け取る人。アプリ内の通知と同じ宛先で、操作した本人には送らない。
async function recipients(db, notification) {
  const { audience, recipientId, actorId } = notification;
  let uids = [];
  if (audience === 'editors') {
    const roles = await db.collection('roles').where('role', 'in', STAFF_ROLES).get();
    uids = roles.docs.map((d) => d.id);
  } else if (recipientId) {
    // 削除されたスタッフには送らない。
    const role = await db.collection('roles').doc(recipientId).get();
    if (role.exists && STAFF_ROLES.includes(role.data().role)) uids = [recipientId];
  }
  return uids.filter((uid) => uid !== actorId);
}

// 宛先（端末）と、その持ち主。
async function tokensOf(db, uids) {
  const lists = await Promise.all(uids.map(async (uid) => {
    const snap = await db.collection('pushTokens').where('uid', '==', uid).get();
    return snap.docs.map((d) => ({ token: d.id, uid }));
  }));
  return lists.flat();
}

// 通知の1行目の「：」より前を題名、後ろを本文にする（アプリ内の通知の題名と同じ）。
function content(message) {
  const text = String(message || '').trim();
  const first = text.split('\n')[0].trim();
  const i = first.indexOf('：');
  if (i <= 0) return { title: 'Clip Desk', body: text || '新しい通知があります' };
  return { title: first.slice(0, i), body: text.slice(text.indexOf('：') + 1).trim() };
}

// recipientUid は、タップされたときに、ログイン中の人宛てかを確かめるために送る。
function toMessage({ token, uid }, notificationId, notification) {
  const { title, body } = content(notification.message);
  return {
    token,
    // 表示は web/firebase-messaging-sw.js が行う。値はすべて文字列にする。
    data: {
      title,
      body: body.slice(0, 200),
      notificationId,
      requestId: String(notification.requestId || ''),
      type: String(notification.type || ''),
      recipientUid: uid,
    },
    webpush: { headers: { Urgency: 'high', TTL: '86400' } },
  };
}

async function deliver({ db, messaging, notificationId, notification }) {
  const uids = await recipients(db, notification);
  const tokens = await tokensOf(db, uids);
  let sent = 0;
  let failed = 0;
  let removed = 0;
  const errors = new Set();
  for (let i = 0; i < tokens.length; i += BATCH) {
    const part = tokens.slice(i, i + BATCH);
    const result = await messaging.sendEach(
      part.map((t) => toMessage(t, notificationId, notification)));
    sent += result.successCount;
    failed += result.failureCount;
    const dead = [];
    result.responses.forEach((r, n) => {
      if (r.success) return;
      const code = (r.error && r.error.code) || 'unknown';
      errors.add(code);
      if (DEAD_TOKEN_CODES.includes(code)) dead.push(part[n].token);
    });
    await Promise.all(dead.map((t) => db.collection('pushTokens').doc(t).delete()));
    removed += dead.length;
  }
  // 失敗の理由は、記録で調べられるように返す（宛先そのものは記録しない）。
  return { recipients: uids.length, sent, failed, removed, errors: [...errors].sort() };
}

module.exports = { recipients, content, toMessage, deliver };
