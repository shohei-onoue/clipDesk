// 招待メールの文章。直すときはこのファイルを編集して、関数を公開し直す。
const SENDER_NAME = 'Clip Desk';
const SUBJECT = '【Clip Desk】スタッフ登録のご案内';

const INTRO = [
  'Clip Desk のスタッフに招待されました。',
  '次のリンクを開いて、お名前とパスワードを登録してください。',
];
const LINK_HEADING = '▼スタッフ登録';
// HTML 表示のメールでは、長いURLの代わりにこの文字をリンクにする。
const LINK_LABEL = 'スタッフ登録を開く';
const NOTES = [
  'リンクには有効期限があります。開けないときは、招待した責任者に再送を依頼してください。',
  'このメールに心当たりがない場合は、何もせずに削除してください。',
];

const escapeHtml = (text) =>
  text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

/** [link]（登録フォームのリンク）を入れた、件名と本文。 */
function buildInviteMail(link) {
  const notes = NOTES.map((note) => `・${note}`);
  return {
    subject: SUBJECT,
    text: [...INTRO, '', LINK_HEADING, link, '', ...notes].join('\n'),
    html: [
      `<p>${INTRO.map(escapeHtml).join('<br>')}</p>`,
      `<p>${escapeHtml(LINK_HEADING)}<br><a href="${escapeHtml(link)}">${escapeHtml(LINK_LABEL)}</a></p>`,
      `<p>${notes.map(escapeHtml).join('<br>')}</p>`,
    ].join('\n'),
  };
}

module.exports = { buildInviteMail, SENDER_NAME };
