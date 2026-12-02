const { FieldValue } = require('firebase-admin/firestore');
const { HttpsError } = require('firebase-functions/v2/https');

const staffRoles = ['staff', 'editor', 'requester'];
const activeStates = ['pending', 'needsInfo', 'editing', 'review', 'revision'];

function validId(value) {
  return typeof value === 'string' && value.length > 0 &&
    value.length <= 128 && !value.includes('/') && value !== '.' && value !== '..';
}

async function handoffEditor({ db, uid, data }) {
  if (!uid) throw new HttpsError('unauthenticated', 'ログインし直してください');
  const { requestId, expectedEditorId, nextEditorId } = data ?? {};
  const reason = typeof data?.reason === 'string' ? data.reason.trim() : '';
  if (![requestId, expectedEditorId, nextEditorId].every(validId) ||
      expectedEditorId === nextEditorId || !reason || reason.length > 500) {
    throw new HttpsError('invalid-argument', '担当と変更理由を確認してください');
  }

  const requestRef = db.collection('requests').doc(requestId);
  const historyRef = requestRef.collection('editorHandoffs').doc();
  const roles = db.collection('roles');
  await db.runTransaction(async (tx) => {
    const manager = (await tx.get(roles.doc(uid))).data();
    if (manager?.manager !== true || !staffRoles.includes(manager.role)) {
      throw new HttpsError('permission-denied', '担当を変更できるのは管理者だけです');
    }
    const request = (await tx.get(requestRef)).data();
    if (!request || !activeStates.includes(request.status) ||
        request.editorId !== expectedEditorId) {
      throw new HttpsError('failed-precondition', '案件の状態が変わりました。最新の担当を確認してください');
    }
    if (request.requesterId === nextEditorId) {
      throw new HttpsError('failed-precondition', '依頼者本人以外を選んでください');
    }
    const next = (await tx.get(roles.doc(nextEditorId))).data();
    if (!staffRoles.includes(next?.role)) {
      throw new HttpsError('failed-precondition', '新しい担当は登録済みのスタッフから選んでください');
    }
    const profile = (await tx.get(db.collection('users').doc(nextEditorId))).data();
    const editorName = typeof profile?.name === 'string' ? profile.name.trim() || null : null;
    const timestamp = FieldValue.serverTimestamp();
    tx.update(requestRef, {
      editorId: nextEditorId, editorName, updatedAt: timestamp,
    });
    tx.set(historyRef, {
      previousEditorId: expectedEditorId,
      nextEditorId, actorId: uid, reason, createdAt: timestamp,
    });
    for (const recipientId of new Set([request.requesterId, nextEditorId])) {
      tx.set(db.collection('notifications').doc(), {
        requestId, type: 'editorHandoff', audience: 'user', recipientId,
        actorId: uid, message: `編集担当が変更されました：${request.title}`,
        createdAt: timestamp,
      });
    }
  });
  return { changed: true };
}

module.exports = { handoffEditor };
