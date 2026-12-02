// sendPushOnNotification：通知の記録（notifications）が作られたら、相手の端末へプッシュ通知を送る。
// sendStaffInvite：スタッフの招待メールを、invite_mail.js の文章で送る。
// このフォルダは codebase「clipdesk-push」。プロジェクトにある他の関数には触れない。
const { initializeApp } = require('firebase-admin/app');
const { getAuth } = require('firebase-admin/auth');
const { getFirestore } = require('firebase-admin/firestore');
const { getMessaging } = require('firebase-admin/messaging');
const { onDocumentCreated, onDocumentWritten } = require('firebase-functions/v2/firestore');
const { onCall } = require('firebase-functions/v2/https');
const { defineSecret } = require('firebase-functions/params');
const { logger } = require('firebase-functions');

const { syncStaffDirectory } = require('./staff_directory');
const { handoffEditor } = require('./editor_handoff');
const { syncRequestSummary } = require('./request_summary');
const { deliver } = require('./push');
const { sendInvite, createMailer } = require('./invite');

initializeApp();

// 招待メールを送る Gmail のアドレスとアプリパスワード（firebase functions:secrets:set で登録する）。
const inviteMailUser = defineSecret('INVITE_MAIL_USER');
const inviteMailPassword = defineSecret('INVITE_MAIL_PASSWORD');

exports.sendPushOnNotification = onDocumentCreated(
  // データベースと同じ場所に置く。
  { document: 'notifications/{notificationId}', region: 'asia-northeast1', maxInstances: 5 },
  async (event) => {
    if (!event.data) return;
    const result = await deliver({
      db: getFirestore(),
      messaging: getMessaging(),
      notificationId: event.params.notificationId,
      notification: event.data.data(),
    });
    const log = result.failed > 0 ? logger.warn : logger.info;
    log('プッシュ通知を送りました', { notificationId: event.params.notificationId, ...result });
  },
);

exports.sendStaffInvite = onCall(
  {
    region: 'asia-northeast1',
    maxInstances: 2,
    timeoutSeconds: 30,
    secrets: [inviteMailUser, inviteMailPassword],
  },
  async (request) => {
    await sendInvite({
      db: getFirestore(),
      auth: getAuth(),
      mailer: createMailer({ user: inviteMailUser.value(), password: inviteMailPassword.value() }),
      uid: request.auth?.uid,
      data: request.data,
    });
    return { sent: true };
  },
);

exports.syncRequestSummary = onDocumentWritten(
  { document: 'requests/{requestId}', region: 'asia-northeast1', retry: true },
  (event) => syncRequestSummary(getFirestore(), event.params.requestId),
);

exports.handoffEditor = onCall(
  { region: 'asia-northeast1', maxInstances: 5 },
  (request) => handoffEditor({
    db: getFirestore(), uid: request.auth?.uid, data: request.data,
  }),
);

exports.syncStaffDirectoryFromProfile = onDocumentWritten(
  { document: 'users/{uid}', region: 'asia-northeast1', retry: true },
  (event) => {
    const before = event.data?.before;
    const after = event.data?.after;
    if (before?.exists === after?.exists &&
        before?.data()?.name === after?.data()?.name) return;
    return syncStaffDirectory(getFirestore(), event.params.uid);
  },
);

exports.syncStaffDirectoryFromRole = onDocumentWritten(
  { document: 'roles/{uid}', region: 'asia-northeast1', retry: true },
  (event) => syncStaffDirectory(getFirestore(), event.params.uid),
);
