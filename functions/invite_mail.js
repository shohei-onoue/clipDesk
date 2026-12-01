// 招待メールの文章。直すときはこのファイルを編集して、関数を公開し直す。
const SENDER_NAME = 'OLDROOKIE_DX部';
const SUBJECT = '【Clip Desk】スタッフ登録のご案内';

/** 本文の段落。段落の間は1行あける。[link] の段落は、リンクだけを置く。 */
const paragraphs = (email, link) => [
  ['こちらは動画編集指示アプリClipDeskです。', 'このメールアドレスでのログインのリクエストを受け付けました。'],
  [`${email}のアカウントでログインするには、こちらのリンクをクリックしてください。`],
  [link],
  ['このリンクをリクエストしていない場合は、このメールを無視してください。', 'よろしくお願いいたします。'],
  [SENDER_NAME],
];

const escapeHtml = (text) =>
  text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

/** [email]（宛先）と [link]（登録フォームのリンク）を入れた、件名と本文。 */
function buildInviteMail(email, link) {
  const body = paragraphs(email, link);
  const html = (line) =>
    line === link ? `<a href="${escapeHtml(link)}">${escapeHtml(link)}</a>` : escapeHtml(line);
  return {
    subject: SUBJECT,
    text: body.map((lines) => lines.join('\n')).join('\n\n'),
    html: body.map((lines) => `<p>${lines.map(html).join('<br>')}</p>`).join('\n'),
  };
}

module.exports = { buildInviteMail, SENDER_NAME };
