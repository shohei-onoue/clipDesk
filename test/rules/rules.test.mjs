import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { before, after, beforeEach, test } from 'node:test';
import {
  initializeTestEnvironment, assertFails, assertSucceeds,
} from '@firebase/rules-unit-testing';
import {
  doc, getDoc, setDoc, updateDoc, deleteDoc, writeBatch, serverTimestamp, collection, getDocs, query, where,
} from 'firebase/firestore';
import { ref, uploadBytes, getBytes, deleteObject } from 'firebase/storage';

let env;
before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'clipdesk-rules-test',
    firestore: { rules: readFileSync('../../firestore.rules', 'utf8'), host: '127.0.0.1', port: 8080 },
    storage: { rules: readFileSync('../../storage.rules', 'utf8'), host: '127.0.0.1', port: 9199 },
  });
});
after(() => env.cleanup());

const REQ = 'req', ED = 'ed', ED2 = 'ed2', OTHER = 'other', NOROLE = 'norole', STAFF = 'staff1', MGR = 'mgr';
const ctxs = new Map();
const ctx = (uid) => { if (!ctxs.has(uid)) ctxs.set(uid, env.authenticatedContext(uid)); return ctxs.get(uid); };
const db = (uid) => ctx(uid).firestore();
const st = (uid) => ctx(uid).storage();
const brief = { purpose: 'p', structure: 's', deliveryTerms: 'd', scenes: [] };

const newReq = (over = {}) => ({
  requesterId: REQ, editorId: null, status: 'pending', title: 't', brief,
  dueDate: new Date('2026-12-01'), attachments: [{ name: 'a.mp4', path: 'uploads/req/r1/video_0-a.mp4', size: 1, kind: 'video' }],
  reviewReason: null, revisionNote: null, reviewRound: 0, submissionCount: 0,
  approvedVersion: null, createdAt: serverTimestamp(), updatedAt: serverTimestamp(), ...over,
});

async function seed(reqData) {
  await env.withSecurityRulesDisabled(async (ctx) => {
    const d = ctx.firestore();
    await setDoc(doc(d, 'roles', REQ), { role: 'requester' });
    await setDoc(doc(d, 'roles', OTHER), { role: 'requester' });
    await setDoc(doc(d, 'roles', ED), { role: 'editor' });
    await setDoc(doc(d, 'roles', ED2), { role: 'editor' });
    await setDoc(doc(d, 'roles', STAFF), { role: 'staff' });
    await setDoc(doc(d, 'roles', MGR), { role: 'staff', manager: true });
    await setDoc(doc(d, 'users', NOROLE), { email: 'n@x.y' });
    if (reqData) await setDoc(doc(d, 'requests', 'r1'), { ...reqData, createdAt: new Date(), updatedAt: new Date() });
  });
}
beforeEach(async () => { ctxs.clear(); await env.clearFirestore(); await env.clearStorage(); });

const note = (type, extra) => ({
  requestId: 'r1', type, message: 'm', audience: 'user', actorId: '', createdAt: serverTimestamp(), ...extra,
});

test('役割: 自分の役割は読めるが書き換えられない（昇格不可）', async () => {
  await seed();
  await assertSucceeds(getDoc(doc(db(REQ), 'roles', REQ)));
  // 承認済みのスタッフは、登録スタッフ画面のため、ほかの人の役割も読める（書き換えは不可）。
  await assertSucceeds(getDoc(doc(db(REQ), 'roles', ED)));
  await assertFails(getDoc(doc(db(NOROLE), 'roles', ED)));
  await assertFails(setDoc(doc(db(REQ), 'roles', ED), { role: 'staff', manager: true }));
  await assertFails(setDoc(doc(db(REQ), 'roles', REQ), { role: 'editor' }));
  await assertFails(setDoc(doc(db(NOROLE), 'roles', NOROLE), { role: 'editor' }));
  await assertFails(setDoc(doc(db(REQ), 'users', REQ), { role: 'editor' }));
  await assertSucceeds(setDoc(doc(db(REQ), 'users', REQ), { email: 'a@b.c' }));
});

test('依頼作成: 承認済みスタッフが本人名義で・新規依頼通知と同時', async () => {
  await seed();
  const b = writeBatch(db(REQ));
  b.set(doc(db(REQ), 'requests', 'r1'), newReq());
  b.set(doc(db(REQ), 'notifications', 'r1_new'), note('newRequest', { audience: 'editors', recipientId: null, actorId: REQ }));
  await assertSucceeds(b.commit());
  // 旧データの editor も依頼を作れる（区分は統一）。役割なしは不可
  await assertSucceeds(setDoc(doc(db(ED), 'requests', 'r2'), newReq({ requesterId: ED })));
  await assertFails(setDoc(doc(db(NOROLE), 'requests', 'r3'), newReq({ requesterId: NOROLE })));
  // 他人名義・最初から編集中・添付なしは不可
  await assertFails(setDoc(doc(db(REQ), 'requests', 'r4'), newReq({ requesterId: OTHER })));
  await assertFails(setDoc(doc(db(REQ), 'requests', 'r5'), newReq({ status: 'editing' })));
  await assertFails(setDoc(doc(db(REQ), 'requests', 'r6'), newReq({ attachments: [] })));
});

test('閲覧: 全員に概要を共有し、進行中の詳細は関係者と管理者に限る', async () => {
  await seed(newReq());
  await assertSucceeds(getDoc(doc(db(ED), 'requests', 'r1')));
  await assertFails(getDoc(doc(db(NOROLE), 'requests', 'r1')));
  await seed(newReq({ editorId: ED, status: 'editing' }));
  for (const uid of [REQ, ED, MGR]) {
    await assertSucceeds(getDoc(doc(db(uid), 'requests', 'r1')));
  }
  await assertFails(getDoc(doc(db(ED2), 'requests', 'r1')));
  await assertFails(getDocs(collection(db(OTHER), 'requests')));
  await env.withSecurityRulesDisabled(async (c) => {
    await setDoc(doc(c.firestore(), 'requestSummaries', 'r1'), { status: 'editing' });
  });
  await assertSucceeds(getDocs(collection(db(OTHER), 'requestSummaries')));
  await assertFails(getDocs(collection(db(NOROLE), 'requestSummaries')));
  await assertFails(setDoc(doc(db(MGR), 'requestSummaries', 'r1'), { status: 'posted' }));
  await seed(newReq({ status: 'needsInfo', inquirerIds: [ED2] }));
  await assertSucceeds(getDoc(doc(db(ED2), 'requests', 'r1')));
  await assertFails(getDoc(doc(db(ED), 'requests', 'r1')));
  await seed(newReq({ status: 'posted', editorId: ED }));
  await assertSucceeds(getDocs(query(collection(db(OTHER), 'requests'), where('status', '==', 'posted'))));
});

test('編集開始: 承認済みスタッフのみ・自分を担当にする', async () => {
  await seed(newReq());
  await assertFails(updateDoc(doc(db(NOROLE), 'requests', 'r1'), { status: 'editing', editorId: NOROLE, updatedAt: serverTimestamp() }));
  await assertFails(updateDoc(doc(db(ED), 'requests', 'r1'), { status: 'editing', editorId: ED2, updatedAt: serverTimestamp() }));
  await assertFails(updateDoc(doc(db(ED), 'requests', 'r1'), { status: 'editing', editorId: ED, title: 'x', updatedAt: serverTimestamp() }));
  // 編集担当の名前（編集を開始した編集者のログイン名）も一緒に保存できる。
  await assertFails(updateDoc(doc(db(ED), 'requests', 'r1'), { status: 'editing', editorId: ED, editorName: 'x', approvedVersion: 1, updatedAt: serverTimestamp() }));
  await assertSucceeds(updateDoc(doc(db(ED), 'requests', 'r1'), { status: 'editing', editorId: ED, editorName: '山田', updatedAt: serverTimestamp() }));
  // 他の編集者はもう開始できない
  await assertFails(updateDoc(doc(db(ED2), 'requests', 'r1'), { status: 'needsInfo', editorId: ED2, reviewReason: 'x', reviewRound: 1, updatedAt: serverTimestamp() }));
});

test('受付待ちに戻った依頼の再開は、担当の編集者だけ', async () => {
  await seed(newReq({ editorId: ED, status: 'pending' }));
  const upd = { status: 'editing', updatedAt: serverTimestamp() };
  await assertFails(updateDoc(doc(db(ED2), 'requests', 'r1'), { ...upd, editorId: ED2 }));
  await assertFails(updateDoc(doc(db(ED2), 'requests', 'r1'), { status: 'needsInfo', editorId: ED2, reviewReason: 'x', reviewRound: 1, updatedAt: serverTimestamp() }));
  await assertSucceeds(updateDoc(doc(db(ED), 'requests', 'r1'), { ...upd, editorId: ED }));
});

test('要確認: 理由必須・通知は相手宛て。再送信は依頼者のみ', async () => {
  await seed(newReq());
  const upd = { status: 'needsInfo', reviewReason: '', reviewRound: 1, inquirerIds: [ED], updatedAt: serverTimestamp() };
  await assertFails(updateDoc(doc(db(ED), 'requests', 'r1'), upd));
  const b = writeBatch(db(ED));
  b.update(doc(db(ED), 'requests', 'r1'), { ...upd, reviewReason: '尺が不明' });
  b.set(doc(db(ED), 'notifications', 'r1_needsinfo_1'), note('needsInfo', { recipientId: REQ, actorId: ED }));
  await assertSucceeds(b.commit());
  // 問合せは担当の決定ではない（担当は変わらない）。担当を名乗る更新は不可。
  assert.equal((await getDoc(doc(db(ED), 'requests', 'r1'))).data().editorId, null);
  // 担当がいない間は、別の編集者も続けて問い合わせられる（履歴は同時に積む）。
  await assertFails(updateDoc(doc(db(ED2), 'requests', 'r1'), { status: 'needsInfo', editorId: ED2, reviewReason: 'y', reviewRound: 2, inquirerIds: [ED, ED2], updatedAt: serverTimestamp() }));
  const b2 = writeBatch(db(ED2));
  b2.update(doc(db(ED2), 'requests', 'r1'), { status: 'needsInfo', reviewReason: '字幕は？', reviewRound: 2, inquirerIds: [ED, ED2], updatedAt: serverTimestamp() });
  b2.set(doc(db(ED2), 'notifications', 'r1_needsinfo_2'), note('needsInfo', { recipientId: REQ, actorId: ED2 }));
  b2.set(doc(db(ED2), 'requests', 'r1', 'inquiries', 'r2'), { round: 2, question: '字幕は？', editorId: ED2, editorName: 'B', askedAt: serverTimestamp(), answer: null, answeredAt: null });
  await assertSucceeds(b2.commit());
  // 依頼者以外は再送信不可
  await assertFails(updateDoc(doc(db(OTHER), 'requests', 'r1'), { status: 'pending', updatedAt: serverTimestamp() }));
  await assertFails(updateDoc(doc(db(ED), 'requests', 'r1'), { status: 'pending', updatedAt: serverTimestamp() }));
  const r = writeBatch(db(REQ));
  r.update(doc(db(REQ), 'requests', 'r1'), { status: 'pending', title: 'n', brief, dueDate: new Date('2026-12-02'), reviewReason: null, updatedAt: serverTimestamp() });
  r.set(doc(db(REQ), 'notifications', 'r1_resubmit_1'), note('resubmitted', { recipientId: ED, actorId: REQ }));
  await assertSucceeds(r.commit());
});

test('修正の依頼への問合せ: 担当の編集者だけが問い合わせ、依頼者の回答で修正に戻る', async () => {
  await seed(newReq({ editorId: ED, status: 'revision', revisionNote: '直して', submissionCount: 1, inquirerIds: [] }));
  const ask = { status: 'needsInfo', reviewReason: 'どこを？', reviewRound: 1, inquirerIds: [ED], inquiryFrom: 'revision', updatedAt: serverTimestamp() };
  // 担当ではない編集者は不可
  await assertFails(updateDoc(doc(db(ED2), 'requests', 'r1'), { ...ask, inquirerIds: [ED2] }));
  const a = writeBatch(db(ED));
  a.update(doc(db(ED), 'requests', 'r1'), ask);
  a.set(doc(db(ED), 'notifications', 'r1_needsinfo_1'), note('needsInfo', { recipientId: REQ, actorId: ED }));
  a.set(doc(db(ED), 'requests', 'r1', 'inquiries', 'r1'), { round: 1, question: 'どこを？', editorId: ED, editorName: 'A', askedAt: serverTimestamp(), answer: null, answeredAt: null });
  await assertSucceeds(a.commit());
  // 回答は、受付待ちではなく修正に戻る
  await assertFails(updateDoc(doc(db(REQ), 'requests', 'r1'), { status: 'pending', title: 'n', brief, dueDate: new Date('2026-12-02'), reviewReason: null, inquiryFrom: null, updatedAt: serverTimestamp() }));
  const r = writeBatch(db(REQ));
  r.update(doc(db(REQ), 'requests', 'r1'), { status: 'revision', title: 'n', brief, dueDate: new Date('2026-12-02'), reviewReason: null, inquiryFrom: null, updatedAt: serverTimestamp() });
  r.set(doc(db(REQ), 'notifications', 'r1_resubmit_1_' + ED), note('resubmitted', { recipientId: ED, actorId: REQ }));
  await assertSucceeds(r.commit());
});

test('動画の確認中: 依頼者は添付を追加だけできる（外す・他人・承認後は不可）', async () => {
  await seed(newReq({ editorId: ED, status: 'review', submissionCount: 1 }));
  const old = newReq().attachments;
  const add = { name: 'b.pdf', path: 'uploads/req/r1/reference_1-b.pdf', size: 1, kind: 'reference' };
  await assertSucceeds(updateDoc(doc(db(REQ), 'requests', 'r1'), { attachments: [...old, add], updatedAt: serverTimestamp() }));
  await assertFails(updateDoc(doc(db(OTHER), 'requests', 'r1'), { attachments: [...old, add, add], updatedAt: serverTimestamp() }));
  // 外す（件数が増えない）ことは不可
  await assertFails(updateDoc(doc(db(REQ), 'requests', 'r1'), { attachments: [add], updatedAt: serverTimestamp() }));
  // 他の項目は同時に変えられない
  await assertFails(updateDoc(doc(db(REQ), 'requests', 'r1'), { attachments: [...old, add, add], title: 'x', updatedAt: serverTimestamp() }));
});

test('投稿済みの依頼: 依頼者本人だけが、記録ごと削除できる', async () => {
  await seed(newReq({ editorId: ED, status: 'posted', approvedVersion: 1, submissionCount: 1 }));
  await env.withSecurityRulesDisabled(async (ctx) => {
    await setDoc(doc(ctx.firestore(), 'requests', 'r1', 'submissions', 'v1'), { version: 1, name: 'a.mp4', path: 'videos/r1/v1/a.mp4', size: 1, uploadedBy: ED });
  });
  await assertFails(deleteDoc(doc(db(ED), 'requests', 'r1', 'submissions', 'v1')));
  await assertFails(deleteDoc(doc(db(OTHER), 'requests', 'r1')));
  const b = writeBatch(db(REQ));
  b.delete(doc(db(REQ), 'requests', 'r1', 'submissions', 'v1'));
  b.delete(doc(db(REQ), 'requests', 'r1'));
  await assertSucceeds(b.commit());
});

test('承認済み・投稿前の依頼は、依頼者でも削除できない', async () => {
  await seed(newReq({ editorId: ED, status: 'review', approvedVersion: 1, submissionCount: 1 }));
  await assertFails(deleteDoc(doc(db(REQ), 'requests', 'r1')));
});

test('通知: 状態更新なしの単独作成・他人宛ての偽装は不可', async () => {
  await seed(newReq({ editorId: ED, status: 'editing' }));
  await assertFails(setDoc(doc(db(REQ), 'notifications', 'x'), note('approved', { recipientId: ED, actorId: REQ })));
  await assertFails(setDoc(doc(db(OTHER), 'notifications', 'y'), note('revisionRequested', { recipientId: ED, actorId: OTHER })));
});

test('提出: 提出記録と同時のみ・担当編集者のみ。承認前は投稿済にできない', async () => {
  await seed(newReq({ editorId: ED, status: 'editing' }));
  // 提出記録なしの単独更新は不可
  await assertFails(updateDoc(doc(db(ED), 'requests', 'r1'), { status: 'review', submissionCount: 1, updatedAt: serverTimestamp() }));
  const sub = (d, uid) => {
    const b = writeBatch(d);
    b.update(doc(d, 'requests', 'r1'), { status: 'review', submissionCount: 1, revisionNote: null, updatedAt: serverTimestamp() });
    b.set(doc(d, 'requests', 'r1', 'submissions', 'v1'), { version: 1, name: 'v.mp4', path: 'videos/r1/v1/v.mp4', size: 1, uploadedBy: uid, createdAt: serverTimestamp() });
    b.set(doc(d, 'notifications', 'r1_review_1'), note('reviewRequested', { recipientId: REQ, actorId: uid }));
    return b.commit();
  };
  await assertFails(sub(db(ED2), ED2));
  await assertSucceeds(sub(db(ED), ED));
  // 承認前の投稿済は不可
  await assertFails(updateDoc(doc(db(ED), 'requests', 'r1'), { status: 'posted', updatedAt: serverTimestamp() }));
  // 投稿前の提出記録は関係者と管理者のみ。
  await assertSucceeds(getDoc(doc(db(REQ), 'requests', 'r1', 'submissions', 'v1')));
  await assertFails(getDoc(doc(db(OTHER), 'requests', 'r1', 'submissions', 'v1')));
  await assertFails(getDoc(doc(db(NOROLE), 'requests', 'r1', 'submissions', 'v1')));
});

test('修正指示・承認・投稿済', async () => {
  await seed(newReq({ editorId: ED, status: 'review', submissionCount: 1 }));
  // 承認は依頼者のみ・状態は初稿確認のまま
  await assertFails(updateDoc(doc(db(ED), 'requests', 'r1'), { approvedVersion: 1, updatedAt: serverTimestamp() }));
  await assertFails(updateDoc(doc(db(OTHER), 'requests', 'r1'), { approvedVersion: 1, updatedAt: serverTimestamp() }));
  const ap = writeBatch(db(REQ));
  ap.update(doc(db(REQ), 'requests', 'r1'), { approvedVersion: 1, approvedAt: serverTimestamp(), updatedAt: serverTimestamp() });
  ap.set(doc(db(REQ), 'notifications', 'r1_approved'), note('approved', { recipientId: ED, actorId: REQ }));
  await assertSucceeds(ap.commit());
  // 承認後は修正指示不可、承認で自動的に投稿済にもならない
  await assertFails(updateDoc(doc(db(REQ), 'requests', 'r1'), { status: 'revision', revisionNote: 'x', updatedAt: serverTimestamp() }));
  await assertFails(updateDoc(doc(db(REQ), 'requests', 'r1'), { status: 'posted', updatedAt: serverTimestamp() }));
  // 投稿済は担当編集者のみ
  await assertFails(updateDoc(doc(db(ED2), 'requests', 'r1'), { status: 'posted', postedAt: serverTimestamp(), updatedAt: serverTimestamp() }));
  await assertSucceeds(updateDoc(doc(db(ED), 'requests', 'r1'), { status: 'posted', postedAt: serverTimestamp(), updatedAt: serverTimestamp() }));
});

test('修正指示: 承認前の依頼者のみ・修正記録と通知', async () => {
  await seed(newReq({ editorId: ED, status: 'review', submissionCount: 1 }));
  const rv = (d, uid) => {
    const b = writeBatch(d);
    b.update(doc(d, 'requests', 'r1'), { status: 'revision', revisionNote: '直して', updatedAt: serverTimestamp() });
    b.set(doc(d, 'requests', 'r1', 'revisions', '1'), { version: 1, instruction: '直して', createdBy: uid, createdAt: serverTimestamp() });
    b.set(doc(d, 'notifications', 'r1_revision_1'), note('revisionRequested', { recipientId: ED, actorId: uid }));
    return b.commit();
  };
  await assertFails(rv(db(OTHER), OTHER));
  await assertFails(rv(db(ED), ED));
  await assertSucceeds(rv(db(REQ), REQ));
});

test('通知の閲覧: 個人宛ては本人のみ、一斉通知は承認済みスタッフのみ', async () => {
  await seed();
  await env.withSecurityRulesDisabled(async (c) => {
    await setDoc(doc(c.firestore(), 'notifications', 'a'), { recipientId: REQ, audience: 'user', requestId: 'r1' });
    await setDoc(doc(c.firestore(), 'notifications', 'b'), { recipientId: null, audience: 'editors', requestId: 'r1' });
  });
  await assertSucceeds(getDoc(doc(db(REQ), 'notifications', 'a')));
  await assertFails(getDoc(doc(db(OTHER), 'notifications', 'a')));
  await assertSucceeds(getDoc(doc(db(ED), 'notifications', 'b')));
  await assertSucceeds(getDoc(doc(db(REQ), 'notifications', 'b')));
  await assertFails(getDoc(doc(db(NOROLE), 'notifications', 'b')));
});

test('Storage: 添付は本人のフォルダだけ書込、動画は担当編集者のみ書込、閲覧は承認済みスタッフ', async () => {
  await seed(newReq({ editorId: ED, status: 'editing' }));
  const bytes = new Uint8Array([1, 2, 3]);
  const mp4 = { contentType: 'video/mp4' };
  await assertSucceeds(uploadBytes(ref(st(REQ), 'uploads/req/r1/video_0-a.mp4'), bytes, mp4));
  await assertFails(uploadBytes(ref(st(OTHER), 'uploads/req/r1/video_0-a.mp4'), bytes, mp4));
  await assertSucceeds(uploadBytes(ref(st(ED), 'uploads/ed/r1/x.mp4'), bytes, mp4)); // 本人のフォルダ
  await assertFails(uploadBytes(ref(st(ED), 'uploads/req/r1/x.mp4'), bytes, mp4)); // 他人のフォルダ
  await assertFails(uploadBytes(ref(st(NOROLE), 'uploads/norole/r1/x.mp4'), bytes, mp4));
  await assertSucceeds(getBytes(ref(st(ED), 'uploads/req/r1/video_0-a.mp4')));
  await assertFails(getBytes(ref(st(ED2), 'uploads/req/r1/video_0-a.mp4')));
  await assertSucceeds(getBytes(ref(st(MGR), 'uploads/req/r1/video_0-a.mp4')));
  await assertFails(getBytes(ref(st(NOROLE), 'uploads/req/r1/video_0-a.mp4')));
  await assertSucceeds(uploadBytes(ref(st(ED), 'videos/r1/v1/v.mp4'), bytes, mp4));
  await assertFails(uploadBytes(ref(st(ED2), 'videos/r1/v1/v.mp4'), bytes, mp4));
  await assertFails(uploadBytes(ref(st(REQ), 'videos/r1/v1/v.mp4'), bytes, mp4));
  await assertSucceeds(getBytes(ref(st(REQ), 'videos/r1/v1/v.mp4')));
  await assertFails(getBytes(ref(st(ED2), 'videos/r1/v1/v.mp4')));
  await assertSucceeds(getBytes(ref(st(MGR), 'videos/r1/v1/v.mp4')));
  await seed(newReq({ editorId: ED, status: 'posted', approvedVersion: 1 }));
  await assertSucceeds(getBytes(ref(st(ED2), 'videos/r1/v1/v.mp4')));
  await assertFails(getBytes(ref(st(NOROLE), 'videos/r1/v1/v.mp4')));
});

test('Storage: 依頼・ライブラリの記録前は、アップロードした本人だけが読める', async () => {
  await seed();
  const bytes = new Uint8Array([1, 2, 3]);
  const mp4 = { contentType: 'video/mp4' };
  const material = 'uploads/req/not-sent/a.mp4';
  const delivery = 'library/req/not-posted/a.mp4';
  for (const path of [material, delivery]) {
    await assertSucceeds(uploadBytes(ref(st(REQ), path), bytes, mp4));
    await assertSucceeds(getBytes(ref(st(REQ), path)));
    await assertFails(getBytes(ref(st(ED), path)));
  }
  // 同じ依頼IDがあっても、別人のフォルダにある素材は共有しない。
  const unrelatedMaterial = 'uploads/ed/r1/unrelated.mp4';
  await assertSucceeds(uploadBytes(ref(st(ED), unrelatedMaterial), bytes, mp4));
  await assertFails(getBytes(ref(st(ED2), unrelatedMaterial)));

  await env.withSecurityRulesDisabled(async (c) => {
    const d = c.firestore();
    await setDoc(doc(d, 'requests', 'not-sent'), newReq());
    await setDoc(doc(d, 'requests', 'not-posted'), newReq({ status: 'posted' }));
  });
  await assertSucceeds(getBytes(ref(st(ED), material)));
  await assertSucceeds(getBytes(ref(st(ED), delivery)));
  await env.withSecurityRulesDisabled((c) =>
    deleteDoc(doc(c.firestore(), 'roles', REQ)));
  await assertFails(getBytes(ref(st(REQ), material)));
});

test('Storage: 承認後だけ、依頼者が添付素材と承認されなかった動画を削除できる', async () => {
  const bytes = new Uint8Array([1, 2, 3]);
  const mp4 = { contentType: 'video/mp4' };
  const put = async () => {
    await env.withSecurityRulesDisabled(async (c) => {
      for (const p of ['uploads/req/r1/video_0-a.mp4', 'videos/r1/v1/v.mp4', 'videos/r1/v2/v.mp4'])
        await uploadBytes(ref(c.storage(), p), bytes, mp4);
    });
  };
  // 承認前は削除できない
  await seed(newReq({ editorId: ED, status: 'review', submissionCount: 2 }));
  await put();
  await assertFails(deleteObject(ref(st(REQ), 'uploads/req/r1/video_0-a.mp4')));
  await assertFails(deleteObject(ref(st(REQ), 'videos/r1/v1/v.mp4')));
  // 承認後（v2を承認）
  await seed(newReq({ editorId: ED, status: 'review', submissionCount: 2, approvedVersion: 2 }));
  await put();
  await assertFails(deleteObject(ref(st(OTHER), 'uploads/req/r1/video_0-a.mp4'))); // 別の依頼者は不可
  await assertFails(deleteObject(ref(st(ED), 'uploads/req/r1/video_0-a.mp4'))); // 編集者は不可
  await assertSucceeds(deleteObject(ref(st(REQ), 'uploads/req/r1/video_0-a.mp4')));
  await assertSucceeds(deleteObject(ref(st(REQ), 'videos/r1/v1/v.mp4')));
  await assertFails(deleteObject(ref(st(REQ), 'videos/r1/v2/v.mp4'))); // 承認された版は消せない
});

test('スタッフ: 依頼の作成と、他人の依頼の受付（編集開始）の両方ができる', async () => {
  await seed();
  const b = writeBatch(db(STAFF));
  b.set(doc(db(STAFF), 'requests', 's1'), newReq({ requesterId: STAFF }));
  b.set(doc(db(STAFF), 'notifications', 's1_new'), note('newRequest', { requestId: 's1', audience: 'editors', recipientId: null, actorId: STAFF }));
  await assertSucceeds(b.commit());
  await assertFails(setDoc(doc(db(NOROLE), 'requests', 's2'), newReq({ requesterId: NOROLE })));
  await assertSucceeds(getDoc(doc(db(STAFF), 'requests', 's1')));
});

test('責任者: 他人の役割は取り消しだけできる。付与・変更と、自分の取り消しは不可', async () => {
  await seed();
  const role = { role: 'staff', manager: false };
  await assertFails(setDoc(doc(db(MGR), 'roles', NOROLE), role)); // 付与（承認）
  await assertFails(setDoc(doc(db(MGR), 'roles', STAFF), { role: 'staff', manager: true })); // 変更
  await assertFails(setDoc(doc(db(MGR), 'roles', MGR), role)); // 自分
  await assertFails(setDoc(doc(db(STAFF), 'roles', NOROLE), role)); // 責任者以外
  await assertFails(setDoc(doc(db(NOROLE), 'roles', NOROLE), { role: 'staff', manager: true })); // 自己昇格
  await assertFails(deleteDoc(doc(db(MGR), 'roles', MGR))); // 自分は消せない
  await assertFails(deleteDoc(doc(db(STAFF), 'roles', REQ))); // 責任者以外
  await assertSucceeds(getDoc(doc(db(MGR), 'roles', STAFF)));
  await assertSucceeds(deleteDoc(doc(db(MGR), 'roles', STAFF)));
});

test('責任者: 他人のプロフィールは削除だけできる。本人は自分の分を直せる', async () => {
  await seed();
  await assertFails(updateDoc(doc(db(MGR), 'users', NOROLE), { name: '別の名前' }));
  await assertFails(updateDoc(doc(db(MGR), 'users', NOROLE), { email: 'z@x.y' }));
  await assertSucceeds(setDoc(doc(db(MGR), 'users', MGR), { name: '本人', email: 'm@x.y' }));
  await assertSucceeds(updateDoc(doc(db(MGR), 'users', MGR), { name: '直した名前' }));
  await assertFails(deleteDoc(doc(db(MGR), 'users', MGR)));
  await assertSucceeds(deleteDoc(doc(db(MGR), 'users', NOROLE)));
});

test('個人情報は本人と管理者だけ、スタッフには名簿の表示名だけを共有する', async () => {
  await seed();
  await env.withSecurityRulesDisabled(async (c) => {
    await setDoc(doc(c.firestore(), 'users', ED), { name: '編集者', email: 'private@x.y' });
    await setDoc(doc(c.firestore(), 'staffDirectory', ED), { name: '編集者' });
  });
  await assertSucceeds(getDocs(collection(db(MGR), 'users')));
  await assertSucceeds(getDoc(doc(db(MGR), 'users', ED)));
  await assertFails(getDocs(collection(db(STAFF), 'users')));
  await assertFails(getDoc(doc(db(STAFF), 'users', ED)));
  await assertSucceeds(getDoc(doc(db(ED), 'users', ED)));
  await assertSucceeds(getDoc(doc(db(NOROLE), 'users', NOROLE)));
  await assertFails(getDocs(collection(db(NOROLE), 'users')));
  await assertSucceeds(getDocs(collection(db(STAFF), 'staffDirectory')));
  await assertFails(getDoc(doc(db(NOROLE), 'staffDirectory', ED)));
  await assertFails(setDoc(doc(db(ED), 'staffDirectory', ED), { email: 'private@x.y' }));
});

test('管理者権限がないスタッフは、ほかの人の情報を書き換えも削除もできない', async () => {
  await seed();
  await assertFails(updateDoc(doc(db(STAFF), 'users', NOROLE), { name: '別の名前' }));
  await assertFails(deleteDoc(doc(db(STAFF), 'users', NOROLE)));
  await assertFails(deleteDoc(doc(db(STAFF), 'roles', ED)));
  await assertSucceeds(setDoc(doc(db(STAFF), 'users', STAFF), { name: '本人', email: 's@x.y' }));
});

test('招待: 責任者だけが作れる。本人は確認済みメールで、招待どおりの権限だけ自分に付けられる', async () => {
  await seed();
  const inv = { role: 'staff', manager: false, invitedBy: MGR, createdAt: serverTimestamp() };
  await assertSucceeds(setDoc(doc(db(MGR), 'invites', 'new@x.y'), inv));
  await assertFails(setDoc(doc(db(STAFF), 'invites', 'z@x.y'), { ...inv, invitedBy: STAFF }));
  const me = (uid, email, verified = true) =>
    env.authenticatedContext(uid, { email, email_verified: verified }).firestore();
  // 招待どおり → 成功。権限の水増し・責任者化・他人の招待・未確認メールは不可
  await assertFails(setDoc(doc(me('n1', 'new@x.y'), 'roles', 'n1'), { role: 'editor', manager: false }));
  await assertFails(setDoc(doc(me('n1', 'new@x.y'), 'roles', 'n1'), { role: 'staff', manager: true }));
  await assertFails(setDoc(doc(me('n1', 'other@x.y'), 'roles', 'n1'), { role: 'staff', manager: false }));
  await assertFails(setDoc(doc(me('n1', 'new@x.y', false), 'roles', 'n1'), { role: 'staff', manager: false }));
  await assertSucceeds(getDoc(doc(me('n1', 'new@x.y'), 'invites', 'new@x.y')));
  await assertFails(getDoc(doc(me('n1', 'other@x.y'), 'invites', 'new@x.y')));
  await assertSucceeds(setDoc(doc(me('n1', 'new@x.y'), 'roles', 'n1'), { role: 'staff', manager: false }));
  await assertSucceeds(deleteDoc(doc(me('n1', 'new@x.y'), 'invites', 'new@x.y')));
});

test('ライブラリへの直接追加: スタッフ本人が、投稿済みの記録・動画を作れる。他人名義・上書きは不可', async () => {
  await seed();
  const libReq = (uid, over = {}) => ({
    source: 'library', requesterId: uid, requesterName: 'n', editorId: uid, editorName: 'n', status: 'posted',
    title: 't', brief, attachments: [], reviewReason: null, revisionNote: null, reviewRound: 0,
    submissionCount: 1, approvedVersion: 1, approvedAt: new Date('2026-11-01'), postedAt: new Date('2026-11-01'),
    createdAt: serverTimestamp(), updatedAt: serverTimestamp(), ...over,
  });
  const sub = (uid, id, over = {}) => ({
    version: 1, name: 'a.mp4', path: `library/${uid}/${id}/a.mp4`, size: 1, uploadedBy: uid,
    createdAt: serverTimestamp(), ...over,
  });
  const add = (uid, id, req, video = sub(uid, id)) => {
    const b = writeBatch(db(uid));
    b.set(doc(db(uid), 'requests', id), req);
    if (video) b.set(doc(db(uid), 'requests', id, 'submissions', 'v1'), video);
    return b.commit();
  };
  const mp4 = { contentType: 'video/mp4' };
  const file = ref(st(STAFF), `library/${STAFF}/l1/a.mp4`);
  await assertFails(uploadBytes(ref(st(STAFF), `library/${REQ}/l1/a.mp4`), new Uint8Array(1), mp4));
  await assertFails(uploadBytes(ref(st(NOROLE), `library/${NOROLE}/l1/a.mp4`), new Uint8Array(1), mp4));
  await assertFails(uploadBytes(ref(st(STAFF), `library/${STAFF}/l1/a.pdf`), new Uint8Array(1), { contentType: 'application/pdf' }));
  await assertSucceeds(uploadBytes(file, new Uint8Array(1), mp4));
  await assertSucceeds(uploadBytes(ref(st(STAFF), `library/${STAFF}/l1/thumb.jpg`), new Uint8Array(1), { contentType: 'image/jpeg' }));

  await assertFails(add(NOROLE, 'l0', libReq(NOROLE)));
  await assertFails(add(STAFF, 'l2', libReq(REQ)));
  await assertFails(add(STAFF, 'l2', libReq(STAFF), null)); // 動画の記録なし
  await assertFails(add(STAFF, 'l2', libReq(STAFF, { status: 'review' })));
  await assertFails(add(STAFF, 'l2', libReq(STAFF, { title: '' })));
  await assertFails(add(STAFF, 'l2', libReq(STAFF, { extra: 1 })));
  await assertFails(add(STAFF, 'l2', libReq(STAFF), sub(STAFF, 'l2', { path: 'videos/l2/v1/a.mp4' })));
  await assertSucceeds(add(STAFF, 'l1', libReq(STAFF)));

  await assertFails(uploadBytes(file, new Uint8Array(2), mp4)); // 記録のあとは上書き不可
  await assertSucceeds(getBytes(ref(st(ED), `library/${STAFF}/l1/a.mp4`)));
  await assertFails(getBytes(ref(st(NOROLE), `library/${STAFF}/l1/a.mp4`)));
  await assertFails(deleteDoc(doc(db(REQ), 'requests', 'l1')));
  await assertFails(deleteObject(ref(st(REQ), `library/${STAFF}/l1/a.mp4`)));
  await assertSucceeds(deleteObject(file));
  const b = writeBatch(db(STAFF));
  b.delete(doc(db(STAFF), 'requests', 'l1', 'submissions', 'v1'));
  b.delete(doc(db(STAFF), 'requests', 'l1'));
  await assertSucceeds(b.commit());
});

test('管理者: 他人のライブラリの動画を、記録ごと削除できる。管理者以外と投稿前は不可', async () => {
  const posted = newReq({ editorId: ED, status: 'posted', submissionCount: 1, approvedVersion: 1 });
  await seed(posted);
  await env.withSecurityRulesDisabled(async (c) => {
    const d = c.firestore();
    await setDoc(doc(d, 'requests', 'r1', 'submissions', 'v1'), { version: 1, path: 'videos/r1/v1/a.mp4' });
    await setDoc(doc(d, 'requests', 'r1', 'revisions', '1'), { version: 1, instruction: 'x' });
    await setDoc(doc(d, 'requests', 'r1', 'inquiries', 'r1'), { round: 1, question: 'q' });
    const mp4 = { contentType: 'video/mp4' };
    await uploadBytes(ref(c.storage(), 'videos/r1/v1/a.mp4'), new Uint8Array(1), mp4);
    await uploadBytes(ref(c.storage(), 'library/req/r1/a.mp4'), new Uint8Array(1), mp4);
  });
  const records = [['submissions', 'v1'], ['revisions', '1'], ['inquiries', 'r1']];
  // 管理者でないスタッフ（本人以外）は消せない。
  await assertFails(deleteDoc(doc(db(STAFF), 'requests', 'r1')));
  for (const [c, id] of records) await assertFails(deleteDoc(doc(db(STAFF), 'requests', 'r1', c, id)));
  await assertFails(deleteObject(ref(st(STAFF), 'videos/r1/v1/a.mp4')));
  await assertFails(deleteObject(ref(st(STAFF), 'library/req/r1/a.mp4')));
  await assertSucceeds(deleteObject(ref(st(MGR), 'videos/r1/v1/a.mp4')));
  await assertSucceeds(deleteObject(ref(st(MGR), 'library/req/r1/a.mp4')));
  const b = writeBatch(db(MGR));
  for (const [c, id] of records) b.delete(doc(db(MGR), 'requests', 'r1', c, id));
  b.delete(doc(db(MGR), 'requests', 'r1'));
  await assertSucceeds(b.commit());
  // 投稿前の依頼は、管理者でも消せない。
  await seed(newReq({ editorId: ED, status: 'review', submissionCount: 1 }));
  await env.withSecurityRulesDisabled(async (c) => {
    await setDoc(doc(c.firestore(), 'requests', 'r1', 'submissions', 'v1'), { version: 1, path: 'videos/r1/v1/a.mp4' });
    await uploadBytes(ref(c.storage(), 'videos/r1/v1/a.mp4'), new Uint8Array(1), { contentType: 'video/mp4' });
  });
  await assertFails(deleteDoc(doc(db(MGR), 'requests', 'r1')));
  await assertFails(deleteDoc(doc(db(MGR), 'requests', 'r1', 'submissions', 'v1')));
  await assertFails(deleteObject(ref(st(MGR), 'videos/r1/v1/a.mp4')));
});

test('通知の宛先: スタッフは自分の名義だけ登録でき、本人だけが消せる。読み取りは不可', async () => {
  await seed();
  const mine = (uid) => ({ uid, updatedAt: serverTimestamp() });
  const token = (uid) => doc(db(uid), 'pushTokens', 'tok:1');
  await assertFails(setDoc(token(NOROLE), mine(NOROLE))); // 未登録
  await assertFails(setDoc(token(STAFF), mine(ED))); // 他人名義
  await assertFails(setDoc(token(STAFF), { ...mine(STAFF), extra: 1 }));
  await assertSucceeds(setDoc(token(STAFF), mine(STAFF)));
  await assertFails(getDoc(token(STAFF)));
  await assertFails(deleteDoc(token(ED))); // 他人は消せない
  await assertSucceeds(setDoc(token(ED), mine(ED))); // 同じ端末で人が替わった
  await assertFails(deleteDoc(token(STAFF)));
  await assertSucceeds(deleteDoc(token(ED)));
});

// ---- 時間を指定した指示 ----
const inReview = { editorId: ED, editorName: 'e', status: 'review', submissionCount: 1 };
const comment = (over = {}) => ({
  version: 1, startMs: 1000, endMs: null, text: '直してください', authorId: REQ, resolved: false,
  createdAt: serverTimestamp(), updatedAt: serverTimestamp(), ...over,
});
const commentRef = (uid, id = 'c1') => doc(db(uid), 'requests', 'r1', 'comments', id);

test('指示: 依頼者だけが、承認待ちの最新版に書ける', async () => {
  await seed(newReq(inReview));
  await assertFails(setDoc(commentRef(ED), comment({ authorId: ED })));
  await assertFails(setDoc(commentRef(OTHER), comment({ authorId: OTHER })));
  await assertFails(setDoc(commentRef(REQ), comment({ version: 2 })));
  await assertFails(setDoc(commentRef(REQ), comment({ endMs: 1000 })));
  await assertFails(setDoc(commentRef(REQ), comment({ text: '' })));
  await assertFails(setDoc(commentRef(REQ), comment({ text: 'a'.repeat(1001) })));
  await assertFails(setDoc(commentRef(REQ), comment({ resolved: true })));
  await assertSucceeds(setDoc(commentRef(REQ), comment({ endMs: 2000 })));
  await assertSucceeds(updateDoc(commentRef(REQ), { text: '直した', updatedAt: serverTimestamp() }));
  await assertFails(updateDoc(commentRef(ED), { resolved: true }));
  await assertSucceeds(getDoc(commentRef(ED)));
  await assertFails(getDoc(commentRef(OTHER)));
  await assertSucceeds(deleteDoc(commentRef(REQ)));
});

test('指示: 修正依頼のあとは内容を固定し、担当の編集者が対応済みを付ける', async () => {
  await seed(newReq({ ...inReview, status: 'revision' }));
  await env.withSecurityRulesDisabled(async (c) => {
    await setDoc(doc(c.firestore(), 'requests', 'r1', 'comments', 'c1'), comment());
  });
  await assertFails(updateDoc(commentRef(REQ), { text: '書き換え', updatedAt: serverTimestamp() }));
  await assertFails(setDoc(commentRef(REQ, 'c2'), comment()));
  await assertFails(updateDoc(commentRef(ED2), { resolved: true }));
  await assertFails(updateDoc(commentRef(ED), { text: '編集者の書き換え' }));
  await assertSucceeds(updateDoc(commentRef(ED), { resolved: true }));
});

// ---- 直接アップロード ----
const directReq = (over = {}) => ({
  source: 'direct', uploaderId: ED, requesterId: REQ, requesterName: 'r', editorId: ED, editorName: 'e',
  status: 'review', title: 't', brief, dueDate: null, attachments: [], reviewReason: null,
  revisionNote: null, reviewRound: 0, submissionCount: 1, approvedVersion: null,
  createdAt: serverTimestamp(), updatedAt: serverTimestamp(), ...over,
});
function createDirect(uid, over = {}, path = `direct/${uid}/r1/a.mp4`) {
  const b = writeBatch(db(uid));
  b.set(doc(db(uid), 'requests', 'r1'), directReq(over));
  b.set(doc(db(uid), 'requests', 'r1', 'submissions', 'v1'),
    { version: 1, name: 'a.mp4', path, size: 1, uploadedBy: uid, createdAt: serverTimestamp() });
  return b;
}

test('直接アップロード: 本人名義で、ほかのスタッフに承認を頼む（通知と同時）', async () => {
  await seed();
  await assertFails(createDirect(ED, { requesterId: ED }).commit());
  await assertFails(createDirect(ED, { requesterId: NOROLE }).commit());
  await assertFails(createDirect(ED, { status: 'posted' }).commit());
  await assertFails(createDirect(ED, { approvedVersion: 1 }).commit());
  await assertFails(createDirect(ED, { editorId: ED2 }).commit());
  await assertFails(createDirect(ED, {}, `direct/${ED2}/r1/a.mp4`).commit());
  const b = createDirect(ED);
  b.set(doc(db(ED), 'notifications', 'r1_review_1'), note('reviewRequested', { recipientId: REQ, actorId: ED }));
  await assertSucceeds(b.commit());
});

test('直接アップロード: 承認前は、アップロードした本人が取り消せる', async () => {
  await seed();
  await assertSucceeds(createDirect(ED, { status: 'editing' }).commit());
  await assertFails(deleteDoc(doc(db(ED2), 'requests', 'r1')));
  const b = writeBatch(db(ED));
  b.delete(doc(db(ED), 'requests', 'r1', 'submissions', 'v1'));
  b.delete(doc(db(ED), 'requests', 'r1'));
  await assertSucceeds(b.commit());
});

test('直接アップロードの動画: 本人が先に保存し、承認を頼まれた人が読める', async () => {
  await seed();
  const video = { contentType: 'video/mp4' };
  const path = `direct/${ED}/r1/a.mp4`;
  await assertFails(uploadBytes(ref(st(ED2), path), new Uint8Array(1), video));
  await assertSucceeds(uploadBytes(ref(st(ED), path), new Uint8Array(1), video));
  await assertFails(getBytes(ref(st(REQ), path)));
  await assertSucceeds(createDirect(ED).commit());
  await assertSucceeds(getBytes(ref(st(REQ), path)));
  await assertFails(getBytes(ref(st(OTHER), path)));
  // 記録ができたあとは、上書き・削除できない。
  await assertFails(uploadBytes(ref(st(ED), path), new Uint8Array(2), video));
  await assertFails(deleteObject(ref(st(ED), path)));
});
