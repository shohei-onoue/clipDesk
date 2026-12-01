// 通知の記録（notifications）が作られたら、相手の端末へプッシュ通知を送る。
// このフォルダは codebase「clipdesk-push」。プロジェクトにある他の関数には触れない。
const { initializeApp } = require('firebase-admin/app');
const { getFirestore } = require('firebase-admin/firestore');
const { getMessaging } = require('firebase-admin/messaging');
const { onDocumentCreated } = require('firebase-functions/v2/firestore');
const { logger } = require('firebase-functions');

const { deliver } = require('./push');

initializeApp();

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
