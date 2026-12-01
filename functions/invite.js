// 招待メールを送る処理。送れるのは責任者で、宛先は招待（invites/{メール}）がある人だけ。
const nodemailer = require('nodemailer');
const { HttpsError } = require('firebase-functions/v2/https');
const { logger } = require('firebase-functions');

const { buildInviteMail, SENDER_NAME } = require('./invite_mail');

// リンクを開くと、このURLで登録フォームが開く（lib/data/invite_mailer.dart と同じ）。
const APP_URL = 'https://clipdesk-app.web.app/';

/** 小文字にそろえたメールアドレス。宛先1件として使えないときは null。 */
function normalizeEmail(value) {
  if (typeof value !== 'string') return null;
  const email = value.trim().toLowerCase();
  // 区切り文字を許すと、複数の宛先へ送れてしまう。「/」は招待のIDに使えない。
  const single = /^[^\s@,;:<>()[\]\\"/]+@[^\s@,;:<>()[\]\\"/]+$/;
  return email.length <= 254 && single.test(email) ? email : null;
}

/** Gmail で送る。[password] はアプリパスワード（空白は取り除く）。 */
function createMailer({ user, password, createTransport = nodemailer.createTransport }) {
  const address = user.trim();
  return {
    send(mail) {
      const transport = createTransport({
        service: 'gmail',
        auth: { user: address, pass: password.replace(/\s/g, '') },
        connectionTimeout: 10000,
        greetingTimeout: 10000,
        socketTimeout: 15000,
      });
      return transport.sendMail({ from: { name: SENDER_NAME, address }, ...mail });
    },
  };
}

/** [uid]（呼び出した人）の依頼で、[data].email へ招待メールを送る。 */
async function sendInvite({ db, auth, mailer, uid, data, log = logger }) {
  if (!uid) throw new HttpsError('unauthenticated', 'ログインが必要です');
  const role = await db.collection('roles').doc(uid).get();
  if (role.data()?.manager !== true) {
    throw new HttpsError('permission-denied', '招待する権限がありません');
  }
  const email = normalizeEmail(data?.email);
  if (!email) throw new HttpsError('invalid-argument', 'メールアドレスが正しくありません');
  const invite = await db.collection('invites').doc(email).get();
  if (!invite.exists) throw new HttpsError('failed-precondition', '招待が見つかりません');
  try {
    const link = await auth.generateSignInWithEmailLink(email, {
      url: `${APP_URL}?email=${encodeURIComponent(email)}`,
      handleCodeInApp: true,
    });
    await mailer.send({ to: email, ...buildInviteMail(email, link) });
  } catch (error) {
    // エラーの文章には宛先やリンクが入ることがあるので、記録するのはコードだけ。
    log.error('招待メールを送れませんでした', {
      code: error.code,
      responseCode: error.responseCode,
    });
    throw new HttpsError('unavailable', '招待メールを送れませんでした');
  }
}

module.exports = { sendInvite, createMailer, normalizeEmail };
