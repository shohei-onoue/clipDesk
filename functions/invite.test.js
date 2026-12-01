const test = require('node:test');
const assert = require('node:assert/strict');
const nodemailer = require('nodemailer');

const { sendInvite, createMailer, normalizeEmail } = require('./invite');
const { buildInviteMail } = require('./invite_mail');

const fakeDb = (docs) => ({
  collection: (name) => ({
    doc: (id) => ({
      get: async () => {
        const data = docs[`${name}/${id}`];
        return { exists: data !== undefined, data: () => data };
      },
    }),
  }),
});

function setup({ docs, link = async () => 'https://example.com/link', send } = {}) {
  const sent = [];
  const links = [];
  const logs = [];
  const deps = {
    db: fakeDb(docs ?? {
      'roles/boss': { role: 'staff', manager: true },
      'roles/member': { role: 'staff', manager: false },
      'invites/new@example.com': { role: 'staff', manager: false },
    }),
    auth: {
      generateSignInWithEmailLink: (email, settings) => {
        links.push({ email, settings });
        return link();
      },
    },
    mailer: { send: send ?? (async (mail) => sent.push(mail)) },
    log: { error: (...args) => logs.push(args) },
  };
  return { deps, sent, links, logs };
}

const rejectsWith = (promise, code) => assert.rejects(promise, (error) => error.code === code);

test('責任者の依頼で、招待した人へ指定の文章を送る', async () => {
  const { deps, sent, links } = setup();
  await sendInvite({ ...deps, uid: 'boss', data: { email: ' New@Example.com ' } });
  assert.equal(sent.length, 1);
  assert.equal(sent[0].to, 'new@example.com');
  assert.equal(sent[0].subject, '【Clip Desk】スタッフ登録のご案内');
  assert.equal(sent[0].text, [
    'こちらは動画編集指示アプリClipDeskです。',
    'このメールアドレスでのログインのリクエストを受け付けました。',
    '',
    'new@example.comのアカウントでログインするには、こちらのリンクをクリックしてください。',
    '',
    'https://example.com/link',
    '',
    'このリンクをリクエストしていない場合は、このメールを無視してください。',
    'よろしくお願いいたします。',
    '',
    'OLDROOKIE_DX部',
  ].join('\n'));
  assert.deepEqual(links, [{
    email: 'new@example.com',
    settings: {
      url: 'https://clipdesk-app.web.app/?email=new%40example.com',
      handleCodeInApp: true,
    },
  }]);
});

test('未ログイン・責任者以外・招待のない宛先には送らない', async () => {
  const { deps, sent, links } = setup();
  const data = { email: 'new@example.com' };
  await rejectsWith(sendInvite({ ...deps, uid: undefined, data }), 'unauthenticated');
  await rejectsWith(sendInvite({ ...deps, uid: 'member', data }), 'permission-denied');
  await rejectsWith(sendInvite({ ...deps, uid: 'nobody', data }), 'permission-denied');
  await rejectsWith(
    sendInvite({ ...deps, uid: 'boss', data: { email: 'other@example.com' } }),
    'failed-precondition',
  );
  await rejectsWith(sendInvite({ ...deps, uid: 'boss', data: null }), 'invalid-argument');
  assert.equal(sent.length, 0);
  assert.equal(links.length, 0);
});

test('宛先は1件だけ受け付ける', () => {
  assert.equal(normalizeEmail('A.b+c@Example.co.jp'), 'a.b+c@example.co.jp');
  for (const bad of [
    'a@x.com,b@y.com', 'a@x.com;b@y.com', 'A <a@x.com>', 'a@x.com\nbcc:b@y.com',
    'a/b@x.com', 'abc', '', 123, undefined, `${'a'.repeat(250)}@x.com`,
  ]) {
    assert.equal(normalizeEmail(bad), null, String(bad));
  }
});

test('送れないときは unavailable にして、宛先とリンクを記録しない', async () => {
  const failure = Object.assign(new Error('rejected new@example.com'), {
    code: 'EAUTH', responseCode: 535,
  });
  const { deps, logs } = setup({ send: async () => { throw failure; } });
  await rejectsWith(
    sendInvite({ ...deps, uid: 'boss', data: { email: 'new@example.com' } }),
    'unavailable',
  );
  assert.equal(logs.length, 1);
  assert.deepEqual(logs[0][1], { code: 'EAUTH', responseCode: 535 });
  assert.doesNotMatch(JSON.stringify(logs), /example\.com/);
});

test('リンクを作れないときも unavailable にする', async () => {
  const { deps, sent } = setup({
    link: async () => { throw Object.assign(new Error('x'), { code: 'auth/internal-error' }); },
  });
  await rejectsWith(
    sendInvite({ ...deps, uid: 'boss', data: { email: 'new@example.com' } }),
    'unavailable',
  );
  assert.equal(sent.length, 0);
});

test('差出人名を付けて、アプリパスワードの空白を取り除く', async () => {
  let options;
  let info;
  const mailer = createMailer({
    user: ' sender@example.com\n',
    password: 'abcd efgh ijkl mnop\n',
    createTransport: (value) => {
      options = value;
      // 実際には送らず、組み立てたメールを返す。
      const transport = nodemailer.createTransport({ jsonTransport: true });
      return { sendMail: async (mail) => { info = await transport.sendMail(mail); } };
    },
  });
  await mailer.send({ to: 'new@example.com', ...buildInviteMail('new@example.com', 'https://example.com/?a=1&b=2') });
  assert.equal(options.service, 'gmail');
  assert.deepEqual(options.auth, { user: 'sender@example.com', pass: 'abcdefghijklmnop' });
  const message = JSON.parse(info.message);
  assert.deepEqual(message.from, { address: 'sender@example.com', name: 'OLDROOKIE_DX部' });
  assert.equal(message.to.length, 1);
  assert.match(message.text, /\?a=1&b=2/);
  assert.match(message.html, /href="https:\/\/example\.com\/\?a=1&amp;b=2"/);
});
