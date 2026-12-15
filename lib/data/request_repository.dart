import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:rxdart/rxdart.dart';

import '../domain/brief.dart';
import '../domain/home_logic.dart';
import '../domain/request_status.dart';
import '../domain/review_comment.dart';
import '../domain/staff_access.dart';
import '../domain/video_request.dart';
import 'storage_service.dart';
import 'video_thumb.dart';

/// 状態が既に変わっていた等、操作を受け付けられない場合。
class RequestStateException implements Exception {
  RequestStateException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 責任者の承認画面に出す、登録済みアカウント。
/// 姓と名を、表示・保存用の1つの名前（「姓 名」）にまとめる。
String joinName(String lastName, String firstName) =>
    [lastName.trim(), firstName.trim()].where((e) => e.isNotEmpty).join(' ');

/// 姓・名に分かれていない既存の名前を、最初の空白（半角・全角）で姓と名に分ける。
/// 空白が無ければ、全体を姓として返す。
(String, String) splitName(String name) {
  final t = name.trim();
  final i = t.indexOf(RegExp(r'[ \u3000]'));
  if (i < 0) return (t, '');
  return (t.substring(0, i), t.substring(i + 1).trim());
}

class StaffUser {
  const StaffUser({
    required this.uid,
    required this.email,
    required this.name,
    this.lastName = '',
    this.firstName = '',
  });
  final String uid;
  final String email;

  /// 「姓 名」を結合した表示名（昔の登録は姓名の区別なし）。
  final String name;
  final String lastName;
  final String firstName;

  /// 編集欄に出す姓・名。分かれていない昔の登録は、名前を空白で分けて出す。
  (String, String) get nameParts => lastName.isNotEmpty || firstName.isNotEmpty
      ? (lastName, firstName)
      : splitName(name);
}

/// 依頼・指示書・動画・通知の保存と状態更新。
/// 状態更新はトランザクションで「現在の状態の確認 → 更新 → 通知」を1回で行い、
/// 二重操作や保存失敗で状態と通知が食い違わないようにする。
/// 通知IDは操作ごとに決まる値にし、再実行しても重複しない。
/// 送信済みで、まだ登録されていない招待。
class Invite {
  const Invite({required this.email, required this.access});
  final String email;
  final StaffAccess access;
}

class RequestRepository {
  RequestRepository({
    FirebaseFirestore? db,
    StorageService? storage,
    bool useRequestSummaries = false,
  })  : _db = db ?? FirebaseFirestore.instance,
        _storage = storage ?? StorageService(),
        _useRequestSummaries = useRequestSummaries;

  final FirebaseFirestore _db;
  final StorageService _storage;
  final bool _useRequestSummaries;

  CollectionReference<Map<String, dynamic>> get _dashboardRequests =>
      _useRequestSummaries ? _db.collection('requestSummaries') : _requests;

  CollectionReference<Map<String, dynamic>> get _requests =>
      _db.collection('requests');
  CollectionReference<Map<String, dynamic>> get _notifications =>
      _db.collection('notifications');

  String newRequestId() => _requests.doc().id;

  // ---- 役割 ----
  /// roles/{uid} が 'staff' のスタッフが、メイン画面で選んだ立場（暫定仕様）。
  /// 依頼者・編集者のどちらにもなれる。選び直すたびにメイン画面で書き換える。
  UserRole staffMode = UserRole.requester;

  /// 承認済み（'staff'、旧データの 'requester'／'editor' も同じ）は [staffMode] の立場として返す。
  /// 役割を購読する。ページを開いた直後など、ログインの確認が Firestore に届く前は
  /// 「permission-denied」で購読が終わることがある。その場合は、少し待って購読し直す
  /// （3回まで。それでも失敗したときだけ、エラーとして伝える）。
  Stream<UserRole?> watchRole(String uid) async* {
    for (var attempt = 0;; attempt++) {
      try {
        await for (final s in _db.collection('roles').doc(uid).snapshots()) {
          final v = s.data()?['role'];
          yield (v == 'staff' || v == 'requester' || v == 'editor')
              ? staffMode
              : UserRole.parse(v);
        }
        return;
      } on FirebaseException catch (e) {
        if (e.code != 'permission-denied' || attempt >= 3) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 600 * (attempt + 1)));
      }
    }
  }

  // ---- スタッフの権限（招待された本人の登録で付く。責任者は削除だけ）----
  Stream<StaffAccess> watchAccess(String uid) =>
      _db.collection('roles').doc(uid).snapshots().map((s) => s.exists
          ? StaffAccess.fromRole(s.data()?['role'],
              manager: s.data()?['manager'])
          : StaffAccess.none);

  /// 登録済みの全アカウント（承認待ちを含む）。責任者だけが読める。
  Stream<List<StaffUser>> watchUsers() => _db
      .collection('users')
      .snapshots()
      .map((q) => q.docs.map(_profile).toList());

  /// 全アカウントを1回だけ取る。`snapshots().first` は、端末に残っている一部（自分の分だけ）が
  /// 先に届くことがあるため、候補の一覧にはサーバーの結果を待つ `get()` を使う。
  Future<List<StaffUser>> _fetchUsers() async =>
      (await _db.collection('users').get()).docs.map(_profile).toList();

  StaffUser _profile(DocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data();
    return StaffUser(
      uid: doc.id,
      email: data?['email'] as String? ?? '',
      name: data?['name'] as String? ?? '',
      lastName: data?['lastName'] as String? ?? '',
      firstName: data?['firstName'] as String? ?? '',
    );
  }

  Stream<List<StaffUser>> watchStaffDirectory(String viewerId) {
    final directory = _db.collection('staffDirectory').snapshots();
    final ownProfile = _db.collection('users').doc(viewerId).snapshots();
    return Rx.combineLatest2(
        directory,
        ownProfile,
        (names, own) => [
              _profile(own),
              for (final doc in names.docs)
                if (doc.id != viewerId)
                  StaffUser(
                    uid: doc.id,
                    name: doc.data()['name'] as String? ?? '',
                    email: '',
                  ),
            ]);
  }

  Future<String?> staffDisplayName(String uid) async {
    final doc = await _db.collection('staffDirectory').doc(uid).get();
    final name = (doc.data()?['name'] as String?)?.trim();
    return name == null || name.isEmpty ? null : name;
  }

  Future<List<StaffUser>> handoffCandidates({
    required String currentEditorId,
    required String requesterId,
  }) async {
    final roles = await _db.collection('roles').get();
    final eligible = {
      for (final doc in roles.docs)
        if (StaffAccess.fromRole(doc.data()['role']).canEdit) doc.id,
    };
    final users = await _fetchUsers();
    return [
      for (final user in users)
        if (user.uid != currentEditorId &&
            user.uid != requesterId &&
            eligible.contains(user.uid))
          user,
    ]..sort((a, b) => a.name.compareTo(b.name));
  }

  Future<void> handoffEditor({
    required String requestId,
    required String expectedEditorId,
    required String nextEditorId,
    required String reason,
  }) async {
    await FirebaseFunctions.instanceFor(region: 'asia-northeast1')
        .httpsCallable('handoffEditor')
        .call<Object?>({
      'requestId': requestId,
      'expectedEditorId': expectedEditorId,
      'nextEditorId': nextEditorId,
      'reason': reason,
    });
  }

  /// ログイン者本人の名前・メールアドレス（users/{uid} の表示用の値）を直す。
  /// 他人の分は直せない（ルールでも拒否）。
  /// 姓・名を別々に保存し、結合した name も同時に更新する。
  Future<void> updateStaffProfile(String uid,
          {required String lastName,
          required String firstName,
          required String email}) =>
      _db.collection('users').doc(uid).set({
        'lastName': lastName,
        'firstName': firstName,
        'name': joinName(lastName, firstName),
        'email': email,
        // 使わない項目は、編集時にあわせて消す。
        'phone': FieldValue.delete(),
        'displayName': FieldValue.delete(),
      }, SetOptions(merge: true));

  /// スタッフ情報の削除：権限（roles）と登録情報（users）を消す。責任者だけ（ルールでも拒否）。
  /// 同じメールアドレスの招待が残っていれば、それも消す。
  /// 自分自身には使わない（ルールで、自分の users は消せない）。
  Future<void> deleteStaff(String uid, {String email = ''}) async {
    if (email.trim().isNotEmpty) await cancelInvite(email);
    await _db.collection('users').doc(uid).delete();
    await _db.collection('roles').doc(uid).delete();
  }

  // ---- プッシュ通知の宛先（端末ごと）----
  /// この端末の宛先 [token] を [uid] のものとして保存する。ID は宛先そのもの。
  Future<void> savePushToken(String uid, String token) =>
      _db.collection('pushTokens').doc(token).set({
        'uid': uid,
        'updatedAt': FieldValue.serverTimestamp(),
      });

  Future<void> deletePushToken(String token) =>
      _db.collection('pushTokens').doc(token).delete();

  // ---- 招待（責任者がメールで招待 → 本人が登録フォームで登録）----
  // 招待は invites/{メールアドレス（小文字）} に権限を保存する。本人が登録すると、
  // その内容がそのまま本人の roles/{uid} になり、招待は消える。

  static String inviteId(String email) => email.trim().toLowerCase();

  Future<void> saveInvite(String email,
      {required bool manager, required String invitedBy}) {
    return _db.collection('invites').doc(inviteId(email)).set({
      'role': StaffAccess.roleValue,
      'manager': manager,
      'invitedBy': invitedBy,
      'createdAt': FieldValue.serverTimestamp(),
    });
  }

  Stream<List<Invite>> watchInvites() =>
      _db.collection('invites').snapshots().map((q) => [
            for (final d in q.docs)
              Invite(
                  email: d.id,
                  access: StaffAccess.fromRole(d.data()['role'],
                      manager: d.data()['manager']))
          ]);

  Future<void> cancelInvite(String email) =>
      _db.collection('invites').doc(inviteId(email)).delete();

  /// 登録した本人が、招待された権限を自分の roles/{uid} にする（招待は削除）。
  /// 招待が無ければ何もしない（承認待ちのまま）。権限が付いたら true。
  Future<bool> claimInvite(String uid, String email) async {
    final ref = _db.collection('invites').doc(inviteId(email));
    final snap = await ref.get();
    if (!snap.exists) return false;
    final batch = _db.batch();
    batch.set(_db.collection('roles').doc(uid), {
      'role': snap.data()!['role'],
      'manager': snap.data()!['manager'] == true,
    });
    batch.delete(ref);
    await batch.commit();
    return true;
  }

  /// 全案件（スタッフは全員が閲覧できる）。投稿済みも含むので、一覧には使わない
  /// （ダッシュボード・進捗・通知は [watchActiveRequests]、ライブラリは [watchPostedRequests]）。
  Stream<List<VideoRequest>> watchAllRequests() =>
      _requests.snapshots().map((q) => _toRequests(q.docs));

  /// 投稿済み以外の案件の状態名（`status` の値）。
  static final List<String> _activeStatusNames = [
    for (final s in RequestStatus.values)
      if (s != RequestStatus.posted) s.name
  ];

  /// 進行中の案件（投稿済み以外）。[statuses] を渡すと、その状態だけをサーバー側で絞る
  /// （単一項目の絞り込みなので、Firestoreのインデックスの追加は要らない）。
  Stream<List<VideoRequest>> watchActiveRequests(
      {Set<RequestStatus>? statuses}) {
    final names = statuses == null
        ? _activeStatusNames
        : [
            for (final s in statuses)
              if (s != RequestStatus.posted) s.name
          ];
    if (names.isEmpty) return Stream.value(const <VideoRequest>[]);
    return _dashboardRequests
        .where('status', whereIn: names)
        .snapshots()
        .map((q) => _toRequests(q.docs));
  }

  Stream<List<VideoRequest>> watchMyActionRequests(String uid) =>
      _dashboardRequests
          .where(Filter.or(
            Filter('requesterId', isEqualTo: uid),
            Filter('editorId', isEqualTo: uid),
          ))
          .snapshots()
          .map((q) => _toRequests(q.docs)
              .where((request) => needsActionFrom(request, uid))
              .toList());

  /// ライブラリ：投稿済みの案件を、承認が新しい順に [limit] 件まで。
  /// 並べ替えには複合インデックス（status と approvedAt、`firestore.indexes.json`）が要る。
  /// まだ作られていない間は、絞り込みだけで全件取って並べ替える（動くが、件数が多いと遅い）。
  Stream<List<VideoRequest>> watchPostedRequests({required int limit}) async* {
    final posted =
        _requests.where('status', isEqualTo: RequestStatus.posted.name);
    try {
      await for (final q in posted
          .orderBy('approvedAt', descending: true)
          .limit(limit)
          .snapshots()) {
        yield _toRequests(q.docs);
      }
    } on FirebaseException catch (e) {
      if (e.code != 'failed-precondition') rethrow;
      await for (final q in posted.snapshots()) {
        yield (_toRequests(q.docs)
              ..sort((a, b) => (b.approvedAt ?? DateTime(0))
                  .compareTo(a.approvedAt ?? DateTime(0))))
            .take(limit)
            .toList();
      }
    }
  }

  /// 承認された版の提出動画1件（ライブラリの一覧用）。購読せず、1回だけ読む。
  Future<Submission?> getSubmission(String requestId, int version) async {
    try {
      final d = await _requests
          .doc(requestId)
          .collection('submissions')
          .doc('v$version')
          .get();
      return d.exists ? Submission.fromMap(d.data()!) : null;
    } catch (_) {
      return null;
    }
  }

  // ---- 通知の既読 ----
  // 通知は全員向けのものを共有しているので、既読・削除（非表示）は通知ごとに、
  // 自分の users/{uid} に持つ（readNotificationIds／hiddenNotificationIds）。
  // 旧方式の notificationsSeenAt より前の通知は、既読として扱う（過去の通知が未読に戻らないように）。
  Stream<NotificationState> watchNotificationState(String uid) =>
      _db.collection('users').doc(uid).snapshots().map((s) => NotificationState(
            readIds: {
              for (final x in (s.data()?['readNotificationIds'] as List? ?? []))
                x as String
            },
            hiddenIds: {
              for (final x
                  in (s.data()?['hiddenNotificationIds'] as List? ?? []))
                x as String
            },
            seenAt: (s.data()?['notificationsSeenAt'] as Timestamp?)?.toDate(),
          ));

  /// 通知を既読にする（その通知の内容の画面へ移るとき）。
  Future<void> markNotificationRead(String uid, String id) =>
      markNotificationsRead(uid, [id]);

  /// 通知をまとめて既読にする（「すべて既読」）。
  Future<void> markNotificationsRead(String uid, Iterable<String> ids) async {
    if (ids.isEmpty) return;
    await _db.collection('users').doc(uid).set(
        {'readNotificationIds': FieldValue.arrayUnion(ids.toList())},
        SetOptions(merge: true));
  }

  /// 既読の通知を、自分の一覧から削除する（「既読メッセージを削除」）。
  /// 通知そのものは共有なので消さず、自分だけ非表示にする。
  Future<void> hideNotifications(String uid, Iterable<String> ids) async {
    if (ids.isEmpty) return;
    await _db.collection('users').doc(uid).set(
        {'hiddenNotificationIds': FieldValue.arrayUnion(ids.toList())},
        SetOptions(merge: true));
  }

  // ---- 読み取り ----

  /// スタッフの表示名。読む権限がない（自分と責任者以外）ときは null。
  Future<String?> userName(String uid) async {
    try {
      final d = await _db.collection('users').doc(uid).get();
      final name = (d.data()?['name'] as String?)?.trim();
      return name == null || name.isEmpty ? null : name;
    } catch (_) {
      return null;
    }
  }

  Stream<List<VideoRequest>> watchRequester(String uid) => _requests
      .where('requesterId', isEqualTo: uid)
      .snapshots()
      .map((q) => _toRequests(q.docs));

  /// 編集者: 未割り当て（受付待ち）と自分担当の依頼。
  Stream<List<VideoRequest>> watchEditor(String uid) {
    final a = _requests.where('editorId', isEqualTo: uid).snapshots();
    final b = _requests.where('editorId', isNull: true).snapshots();
    return _merge(a, b).map(_toRequests);
  }

  Stream<VideoRequest?> watchRequest(String id) => _requests
      .doc(id)
      .snapshots(includeMetadataChanges: _useRequestSummaries)
      .where((s) => !_useRequestSummaries || !s.metadata.isFromCache)
      .map((s) => s.exists ? VideoRequest.fromDoc(s.id, s.data()!) : null);

  Stream<List<Submission>> watchSubmissions(String id) =>
      _requests.doc(id).collection('submissions').snapshots().map((q) => [
            for (final d in q.docs) Submission.fromMap(d.data())
          ]..sort((a, b) => a.version.compareTo(b.version)));

  /// 修正の依頼の内容。動画の版（提出された動画のv番号）ごとに1件。
  Stream<Map<int, String>> watchRevisions(String id) =>
      _requests.doc(id).collection('revisions').snapshots().map((q) => {
            for (final d in q.docs)
              (d.data()['version'] as num?)?.toInt() ?? 0:
                  (d.data()['instruction'] as String?) ?? ''
          });

  /// 動画の再生位置を指定した指示（全部の版。動画の頭から順）。
  Stream<List<ReviewComment>> watchComments(String id) => _requests
      .doc(id)
      .collection('comments')
      .snapshots()
      .map((q) => sortComments(
          [for (final d in q.docs) ReviewComment.fromDoc(d.id, d.data())]));

  /// 指示を1件書き足す。承認を依頼された人が、承認待ちの最新版にだけ書ける。
  Future<void> addComment({
    required String requestId,
    required String uid,
    required int version,
    required int startMs,
    int? endMs,
    required String text,
  }) async {
    final body = _validComment(startMs, endMs, text);
    await _checkAnnotatable(requestId, uid, version);
    await _requests.doc(requestId).collection('comments').add({
      'version': version,
      'startMs': startMs,
      'endMs': endMs,
      'text': body,
      'authorId': uid,
      'resolved': false,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  /// 送る前の指示を直す。
  Future<void> updateComment({
    required String requestId,
    required String uid,
    required ReviewComment comment,
    required int startMs,
    int? endMs,
    required String text,
  }) async {
    final body = _validComment(startMs, endMs, text);
    await _checkAnnotatable(requestId, uid, comment.version);
    await _requests
        .doc(requestId)
        .collection('comments')
        .doc(comment.id)
        .update({
      'startMs': startMs,
      'endMs': endMs,
      'text': body,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  /// 送る前の指示を消す。
  Future<void> deleteComment({
    required String requestId,
    required String uid,
    required ReviewComment comment,
  }) async {
    await _checkAnnotatable(requestId, uid, comment.version);
    await _requests
        .doc(requestId)
        .collection('comments')
        .doc(comment.id)
        .delete();
  }

  /// 担当の編集者が、指示に「対応済み」の印を付ける（外すこともできる）。
  Future<void> setCommentResolved({
    required String requestId,
    required String commentId,
    required bool resolved,
  }) =>
      _requests
          .doc(requestId)
          .collection('comments')
          .doc(commentId)
          .update({'resolved': resolved});

  String _validComment(int startMs, int? endMs, String text) {
    final body = text.trim();
    if (body.isEmpty) throw RequestStateException('指示の内容を入力してください');
    if (body.length > maxCommentLength) {
      throw RequestStateException('指示は$maxCommentLength文字以内で入力してください');
    }
    if (startMs < 0 || (endMs != null && endMs <= startMs)) {
      throw RequestStateException('終了の時間は、開始より後にしてください');
    }
    return body;
  }

  Future<void> _checkAnnotatable(
      String requestId, String uid, int version) async {
    final snap = await _requests.doc(requestId).get();
    if (!snap.exists) throw RequestStateException('依頼が見つかりません');
    final r = _Snapshot.from(snap);
    if (r.requesterId != uid ||
        r.status != RequestStatus.review ||
        r.approvedVersion != null ||
        r.submissionCount != version) {
      throw RequestStateException('依頼の状態が変わっています。画面を更新して確認してください');
    }
  }

  /// 問合せの履歴（古い順）。
  Stream<List<Inquiry>> watchInquiries(String id) =>
      _requests.doc(id).collection('inquiries').snapshots().map((q) => [
            for (final d in q.docs) Inquiry.fromMap(d.data())
          ]..sort((a, b) => a.round.compareTo(b.round)));

  /// ログイン中のユーザーの通知。自分宛て（recipientId が自分）に加え、編集者には
  /// 新規依頼の全員向け通知（audience == 'editors'）も出す。
  /// 新規依頼の通知は、他の編集者が担当になった・依頼が取り消された場合は一覧から外す。
  Stream<List<AppNotification>> watchNotifications(String uid, UserRole role) {
    final direct =
        _notifications.where('recipientId', isEqualTo: uid).snapshots();
    final merged = role == UserRole.editor
        ? _merge(direct,
            _notifications.where('audience', isEqualTo: 'editors').snapshots())
        : direct.map((q) => q.docs);
    final notes = merged.map((docs) => [
          for (final d in docs) AppNotification.fromDoc(d.id, d.data()),
        ]);
    return notes.switchMap((list) {
      // 承認・取り消し通知は案件がなくても表示できる。
      final requestIds = {
        for (final note in list)
          if (note.type != NotificationType.approved &&
              note.type != NotificationType.cancelled &&
              note.type != NotificationType.editorHandoff &&
              note.requestId.isNotEmpty)
            note.requestId,
      }.toList();
      if (requestIds.isEmpty) {
        return Stream.value(_sorted([
          for (final note in list)
            if (!isNotificationProcessed(note, null, uid)) note,
        ]));
      }

      // 履歴が多ければ、過去の案件を何回にも分けて読む代わりに進行中だけを購読する。
      final query = requestIds.length <= 30
          ? _dashboardRequests.where(FieldPath.documentId, whereIn: requestIds)
          : _dashboardRequests.where('status', whereIn: _activeStatusNames);
      final scoped = role == UserRole.requester && requestIds.length > 30
          ? query.where('requesterId', isEqualTo: uid)
          : query;
      return scoped.snapshots().map((snapshot) {
        final byId = {
          for (final request in _toRequests(snapshot.docs))
            if (request.status != RequestStatus.posted &&
                (role == UserRole.editor || request.requesterId == uid))
              request.id: request,
        };
        return _sorted([
          for (final note in list)
            if (!isNotificationProcessed(note, byId[note.requestId], uid)) note,
        ]);
      });
    });
  }

  static List<AppNotification> _sorted(List<AppNotification> l) => l
    ..sort((a, b) => (b.createdAt ?? DateTime.now())
        .compareTo(a.createdAt ?? DateTime.now()));

  Future<String> downloadUrl(String path) => _storage.downloadUrl(path);

  Future<Uint8List> readBytes(String path) => _storage.readBytes(path);

  // ---- 依頼者: 作成・再送信 ----

  /// 依頼と指示書を保存して「受付待ち」にする。[requestId] は送信画面で1回だけ
  /// 採番し、再試行でも同じIDを使うため、二重送信しても依頼は1件になる。
  Future<void> createRequest({
    required String requestId,
    required String requesterId,
    required Brief brief,
    required DateTime dueDate,
    required List<UploadFile> videos,
    required List<UploadFile> references,
    void Function(int done, int total)? onProgress,
  }) async {
    final ref = _requests.doc(requestId);
    if ((await ref.get()).exists) return; // 送信済み（再試行）
    final attachments = await _uploadAttachments(
        requesterId, requestId, videos, references, onProgress);
    final requesterName = await _displayName(requesterId);
    final batch = _db.batch();
    batch.set(ref, {
      'requesterId': requesterId,
      if (requesterName != null) 'requesterName': requesterName,
      'editorId': null,
      'status': RequestStatus.pending.name,
      'title': brief.title.trim(),
      'brief': brief.toMap(),
      'dueDate': Timestamp.fromDate(dueDate),
      'attachments': [for (final a in attachments) a.toMap()],
      'reviewReason': null,
      'revisionNote': null,
      'reviewRound': 0,
      'submissionCount': 0,
      'approvedVersion': null,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    // 編集者全員へ。他の編集者が担当になると、その人以外の通知一覧からは消える。
    batch.set(_notifications.doc('${requestId}_new'), {
      'requestId': requestId,
      'type': NotificationType.newRequest.name,
      'audience': 'editors',
      'recipientId': null,
      'actorId': requesterId,
      'message': '新規依頼：${brief.title.trim()}',
      'createdAt': FieldValue.serverTimestamp(),
    });
    await batch.commit();
  }

  /// 完成済みの動画を、指示書なしでライブラリに追加する。投稿済み・承認版 v1 の記録として保存し、
  /// 通知は出さない。カードには [title]・[uploadedAt]（アップロード日時）・[posterName]（投稿者名）が出る。
  /// [requestId] は入力画面で1回だけ採番し、再試行でも1件になる。
  Future<void> addLibraryVideo({
    required String requestId,
    required String uid,
    required String title,
    required String posterName,
    required DateTime uploadedAt,
    required UploadFile file,
  }) async {
    final name = title.trim();
    final poster = posterName.trim();
    if (name.isEmpty) throw RequestStateException('動画タイトルを入力してください');
    if (poster.isEmpty) throw RequestStateException('投稿者名を入力してください');
    if (!isVideoFileName(file.name)) {
      throw RequestStateException('動画ファイル（mp4・mov・m4v・webm）を選んでください');
    }
    final ref = _requests.doc(requestId);
    if ((await ref.get()).exists) return; // 追加済み（再試行）
    final dir = 'library/$uid/$requestId';
    final path = '$dir/${_safe(file.name)}';
    await _storage.upload(path, file,
        contentType: StorageService.contentTypeFor(file.name, video: true));
    final thumbPath = await _uploadThumbnail('$dir/thumb.jpg', file);
    final batch = _db.batch();
    batch.set(ref, {
      'source': 'library',
      'requesterId': uid,
      'requesterName': poster,
      'editorId': uid,
      'editorName': poster,
      'status': RequestStatus.posted.name,
      'title': name,
      'brief': Brief(title: name).toMap(),
      'attachments': <Object>[],
      'reviewReason': null,
      'revisionNote': null,
      'reviewRound': 0,
      'submissionCount': 1,
      'approvedVersion': 1,
      // ライブラリは approvedAt の新しい順に並び、カードの日時にもこれを出す。
      'approvedAt': Timestamp.fromDate(uploadedAt),
      'postedAt': Timestamp.fromDate(uploadedAt),
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    batch.set(ref.collection('submissions').doc('v1'), {
      'version': 1,
      'name': file.name,
      'path': path,
      'size': file.size,
      if (thumbPath != null) 'thumbPath': thumbPath,
      'uploadedBy': uid,
      'createdAt': FieldValue.serverTimestamp(),
    });
    try {
      await batch.commit();
    } catch (_) {
      // 記録を残せなかったときは、保存した動画も消す。
      await _storage.delete(path);
      if (thumbPath != null) await _storage.delete(thumbPath);
      rethrow;
    }
  }

  /// 依頼のない動画を直接アップロードする。[reviewerId] に承認を頼む（[askReview] が true）か、
  /// 編集中の動画としてダッシュボードに出す（false）。[requestId] は入力画面で1回だけ採番する。
  ///
  /// 承認する人を依頼者（requesterId）、アップロードした人を担当編集者にするので、
  /// このあとの承認・修正依頼・再提出・投稿は、依頼から始めた場合と同じ操作になる。
  Future<void> createDirectUpload({
    required String requestId,
    required String uid,
    required String title,
    required String reviewerId,
    required String reviewerName,
    required bool askReview,
    required UploadFile file,
  }) async {
    final name = title.trim();
    if (name.isEmpty) throw RequestStateException('動画タイトルを入力してください');
    if (reviewerId.isEmpty) throw RequestStateException('承認する人を選んでください');
    if (reviewerId == uid) {
      throw RequestStateException('承認する人には、自分以外のスタッフを選んでください');
    }
    if (!isVideoFileName(file.name)) {
      throw RequestStateException('動画ファイル（mp4・mov・m4v・webm）を選んでください');
    }
    final ref = _requests.doc(requestId);
    // 再試行：追加できていれば何もしない。まだ無い依頼を読めないルールの場合は、書き込みで確かめる。
    if ((await ref.get()).exists) return;
    final uploaderName = await _displayName(uid);
    final dir = 'direct/$uid/$requestId';
    final path = '$dir/${_safe(file.name)}';
    await _storage.upload(path, file,
        contentType: StorageService.contentTypeFor(file.name, video: true));
    final thumbPath = await _uploadThumbnail('$dir/thumb.jpg', file);
    final status = askReview ? RequestStatus.review : RequestStatus.editing;
    final batch = _db.batch();
    batch.set(ref, {
      'source': 'direct',
      'uploaderId': uid,
      'requesterId': reviewerId,
      'requesterName': reviewerName,
      'editorId': uid,
      if (uploaderName != null) 'editorName': uploaderName,
      'status': status.name,
      'title': name,
      'brief': Brief(title: name).toMap(),
      'dueDate': null,
      'attachments': <Object>[],
      'reviewReason': null,
      'revisionNote': null,
      'reviewRound': 0,
      'submissionCount': 1,
      'approvedVersion': null,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    batch.set(ref.collection('submissions').doc('v1'), {
      'version': 1,
      'name': file.name,
      'path': path,
      'size': file.size,
      if (thumbPath != null) 'thumbPath': thumbPath,
      'uploadedBy': uid,
      'createdAt': FieldValue.serverTimestamp(),
    });
    if (askReview) {
      batch.set(_notifications.doc('${requestId}_review_1'), {
        'requestId': requestId,
        'type': NotificationType.reviewRequested.name,
        'audience': 'user',
        'recipientId': reviewerId,
        'actorId': uid,
        'message':
            '承認の依頼が届きました：$name${uploaderName == null ? '' : '（$uploaderName様より）'}',
        'createdAt': FieldValue.serverTimestamp(),
      });
    }
    try {
      await batch.commit();
    } catch (_) {
      // 記録を残せなかったときは、保存した動画も消す。
      await _storage.delete(path);
      if (thumbPath != null) await _storage.delete(thumbPath);
      rethrow;
    }
  }

  /// 承認を依頼できる相手（自分以外の登録済みスタッフ）。名前順。
  Future<List<StaffUser>> reviewerCandidates(String uid,
      {required bool directory}) async {
    final roles = await _db.collection('roles').get();
    final eligible = {
      for (final doc in roles.docs)
        if (StaffAccess.fromRole(doc.data()['role']).canRequest) doc.id,
    };
    final users = directory
        ? [
            for (final doc
                in (await _db.collection('staffDirectory').get()).docs)
              StaffUser(
                  uid: doc.id,
                  name: doc.data()['name'] as String? ?? '',
                  email: ''),
          ]
        : await _fetchUsers();
    return [
      for (final user in users)
        if (user.uid != uid && eligible.contains(user.uid)) user,
    ]..sort((a, b) => a.name.compareTo(b.name));
  }

  /// 直接アップロードした動画を、承認される前に、アップロードした本人が取り消す。
  Future<void> cancelDirectUpload(
      {required String requestId, required String uid}) async {
    final ref = _requests.doc(requestId);
    final snap = await ref.get();
    if (!snap.exists) throw RequestStateException('依頼が見つかりません');
    final r = _Snapshot.from(snap);
    if (!r.direct || r.editorId != uid) {
      throw RequestStateException('アップロードした本人だけが取り消せます');
    }
    if (r.status == RequestStatus.posted || r.approvedVersion != null) {
      throw RequestStateException('承認後の動画は取り消せません');
    }
    final subs = await ref.collection('submissions').get();
    await _deleteRecords(ref, subs.docs);
    // 直接アップロードした動画と静止画も消す（消せなくても、取り消しは済んでいる）。
    for (final d in subs.docs) {
      final video = Submission.fromMap(d.data());
      for (final path in [video.path, video.thumbPath]) {
        if (path != null && path.startsWith('direct/$uid/')) {
          await _storage.delete(path);
        }
      }
    }
  }

  /// 依頼と、その下の記録（提出動画・修正指示・問合せ・時間指定の指示）をまとめて消す。
  /// [notify] で、同じ書き込みに通知を足せる。
  Future<void> _deleteRecords(DocumentReference<Map<String, dynamic>> ref,
      List<QueryDocumentSnapshot<Map<String, dynamic>>> submissions,
      {void Function(WriteBatch)? notify}) async {
    final revs = await ref.collection('revisions').get();
    // 問合せと指示は、読めない（記録がない）場合は、消すものがないものとして進める。
    final extra = <QueryDocumentSnapshot<Map<String, dynamic>>>[];
    for (final name in const ['inquiries', 'comments']) {
      try {
        extra.addAll((await ref.collection(name).get()).docs);
      } catch (_) {}
    }
    final batch = _db.batch();
    for (final d in [...submissions, ...revs.docs, ...extra]) {
      batch.delete(d.reference);
    }
    batch.delete(ref);
    notify?.call(batch);
    await batch.commit();
  }

  /// 動画の最初の1コマをJPEGにして [path] に保存する。保存したパスを返す。
  /// 作れない・保存できないときは null（動画そのものの保存は止めない。一覧は代替表示になる）。
  Future<String?> _uploadThumbnail(String path, UploadFile video) async {
    try {
      final jpeg = await makeVideoThumbnail(video);
      if (jpeg == null) return null;
      await _storage.upload(
          path,
          UploadFile(
              name: 'thumb.jpg', size: jpeg.length, read: () async => jpeg),
          contentType: 'image/jpeg');
      return path;
    } catch (_) {
      return null;
    }
  }

  Future<List<Attachment>> _uploadAttachments(String uid, String requestId,
      List<UploadFile> videos, List<UploadFile> refs,
      [void Function(int done, int total)? onProgress]) async {
    final out = <Attachment>[];
    final total = videos.length + refs.length;
    Future<void> up(UploadFile f, String kind, int i) async {
      final path = 'uploads/$uid/$requestId/${kind}_$i-${_safe(f.name)}';
      final type =
          StorageService.contentTypeFor(f.name, video: kind == 'video');
      try {
        await _storage.upload(path, f, contentType: type);
      } catch (e) {
        // どのファイルで止まったかが分かるように、名前と種類を添える。
        throw StateError('${f.name}（$type）を保存できませんでした：$e');
      }
      // 最初の動画だけ、一覧用の静止画サムネイルも保存する。
      final thumb = kind == 'video' && i == 0
          ? await _uploadThumbnail('uploads/$uid/$requestId/thumb_0.jpg', f)
          : null;
      out.add(Attachment(
          name: f.name,
          path: path,
          size: f.size,
          kind: kind,
          thumbPath: thumb));
      onProgress?.call(out.length, total);
    }

    for (var i = 0; i < videos.length; i++) {
      await up(videos[i], 'video', i);
    }
    for (var i = 0; i < refs.length; i++) {
      await up(refs[i], 'reference', i);
    }
    return out;
  }

  /// 受付待ちの依頼の添付を変える（依頼者本人だけ）。[keep] が変更後に残す既存の添付、
  /// [add] が新しく足すファイル。外した添付は、Storage からも消す（消せなくても変更は成立）。
  Future<void> updateAttachments({
    required String requestId,
    required String uid,
    required List<Attachment> keep,
    List<({UploadFile file, String kind})> add = const [],
  }) async {
    final ref = _requests.doc(requestId);
    final snap = await ref.get();
    final data = snap.data();
    if (data == null) throw RequestStateException('依頼が見つかりません');
    if (data['requesterId'] != uid) {
      throw RequestStateException('この依頼の添付は変更できません');
    }
    final status = data['status'];
    final inReview =
        status == RequestStatus.review.name && data['approvedVersion'] == null;
    if (status != RequestStatus.pending.name && !inReview) {
      throw RequestStateException('受付待ちと、動画の確認中だけ、添付を変更できます');
    }
    if (keep.length + add.length < 1) {
      throw RequestStateException('添付は1件以上必要です。入れ替えるときは「変更」を使ってください');
    }
    final before = [
      for (final m in (data['attachments'] as List? ?? const []))
        Attachment.fromMap(Map<String, Object?>.from(m as Map))
    ];
    // 動画の確認中は、追加だけできる（これまでの添付は外せない）。
    if (inReview && keep.length != before.length) {
      throw RequestStateException('動画の確認中は、添付の追加だけできます');
    }
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final added = <Attachment>[];
    for (var i = 0; i < add.length; i++) {
      final f = add[i].file;
      final kind = add[i].kind;
      final path = 'uploads/$uid/$requestId/${kind}_$stamp$i-${_safe(f.name)}';
      final type =
          StorageService.contentTypeFor(f.name, video: kind == 'video');
      try {
        await _storage.upload(path, f, contentType: type);
      } catch (e) {
        throw StateError('${f.name}（$type）を保存できませんでした：$e');
      }
      added.add(Attachment(name: f.name, path: path, size: f.size, kind: kind));
    }
    final next = [...keep, ...added];
    await ref.update({
      'attachments': [for (final a in next) a.toMap()],
      'updatedAt': FieldValue.serverTimestamp(),
    });
    // 外した添付は、保存領域からも消す。消せなくても、依頼の変更は済んでいる。
    final kept = {for (final a in next) a.path};
    for (final a in before) {
      if (!kept.contains(a.path)) await _storage.delete(a.path);
    }
  }

  /// 要確認の依頼の指示書を直して再送信する。再送信後は暫定で「受付待ち」。
  Future<void> resubmitBrief({
    required String requestId,
    required String uid,
    required Brief brief,
    required DateTime dueDate,
    String? answer,
  }) async {
    // 要確認への回答のとき：回答を問合せ履歴に残し、問い合わせた編集者全員に通知する。
    final hasAnswer = answer != null && answer.trim().isNotEmpty;
    final answererName = hasAnswer ? await _displayName(uid) : null;
    var wasNeedsInfo = false;
    final asked = <String>{};
    final open = <QueryDocumentSnapshot<Map<String, dynamic>>>[];
    final pre = await _requests.doc(requestId).get();
    if (pre.data()?['status'] == RequestStatus.needsInfo.name) {
      wasNeedsInfo = true;
      final all = await _requests.doc(requestId).collection('inquiries').get();
      open.addAll(all.docs.where((d) => d.data()['answer'] == null));
      open.sort((x, y) => ((x.data()['round'] as num?) ?? 0)
          .compareTo((y.data()['round'] as num?) ?? 0));
      for (final d in open) {
        final id = d.data()['editorId'] as String?;
        if (id != null) asked.add(id);
      }
    }
    await _transition(
      requestId: requestId,
      uid: uid,
      role: UserRole.requester,
      action: RequestAction.resubmit,
      update: (r) => {
        'title': brief.title.trim(),
        'brief': brief.toMap(),
        'dueDate': Timestamp.fromDate(dueDate),
        'reviewReason': null,
        if (r.inquiryFromRevision) 'inquiryFrom': null,
      },
      // 要確認への回答のときだけ通知する（受付待ちの内容編集は通知しない）。
      // 担当がいる場合は現在の担当に、担当がいない場合は問合せをした編集者全員に通知する。
      extra: (tx, r) {
        if (r.status != RequestStatus.needsInfo) return;
        final recipients = r.editorId == null ? asked : {r.editorId!};
        for (final id in recipients) {
          tx.set(
              _notifications.doc('${requestId}_resubmit_${r.reviewRound}_$id'),
              {
                'requestId': requestId,
                'type': NotificationType.resubmitted.name,
                'audience': 'user',
                'recipientId': id,
                'actorId': uid,
                'message': hasAnswer
                    ? '${answererName == null ? '依頼者' : '$answererName様'}から回答がありました：${brief.title.trim()}\n${answer.trim()}'
                    : '指示書が再送信されました：${brief.title.trim()}',
                'createdAt': FieldValue.serverTimestamp(),
              });
        }
      },
    );
    // 再送信は成立している。履歴に回答を残せなかったときは、理由を伝える（黙って捨てない）。
    if (wasNeedsInfo && hasAnswer) {
      try {
        if (open.isEmpty) {
          throw StateError('回答を書き込む問合せが見つかりません');
        }
        // 回答は、まだ回答のない最新の問合せに書く。それ以前の未回答の問合せは、
        // 同じ回答でまとめて答えたものとして閉じる（回答は空。履歴には出さない）。
        final batch = _db.batch();
        for (var i = 0; i < open.length; i++) {
          final last = i == open.length - 1;
          batch.update(open[i].reference, {
            'answer': last ? answer.trim() : '',
            'answeredAt': FieldValue.serverTimestamp(),
          });
        }
        await batch.commit();
      } catch (e) {
        throw RequestStateException('回答は送信しましたが、履歴を保存できませんでした。\n$e');
      }
    }
  }

  /// 修正指示を送る（初稿確認 → 修正）。
  Future<void> requestRevision({
    required String requestId,
    required String uid,
    required String instruction,
    String? notice,
  }) async {
    if (instruction.trim().isEmpty) {
      throw RequestStateException('修正内容を入力してください');
    }
    await _transition(
      requestId: requestId,
      uid: uid,
      role: UserRole.requester,
      action: RequestAction.requestRevision,
      update: (r) => {'revisionNote': instruction.trim()},
      extra: (tx, r) => tx.set(
        _requests
            .doc(requestId)
            .collection('revisions')
            .doc('${r.submissionCount}'),
        {
          'version': r.submissionCount,
          'instruction': instruction.trim(),
          'createdBy': uid,
          'createdAt': FieldValue.serverTimestamp(),
        },
      ),
      notification: (r) => _Notice(
        id: '${requestId}_revision_${r.submissionCount}',
        type: NotificationType.revisionRequested,
        recipientId: r.editorId,
        message: '修正指示：${r.title}\n${(notice ?? instruction).trim()}',
      ),
    );
  }

  /// 動画を承認する。状態は「初稿確認」のまま、承認結果だけを保存し編集者へ通知。
  /// 投稿済にはしない（投稿は編集者の操作）。
  /// 動画を承認する。承認できたら、Storageに残っている添付素材と、承認されなかった提出動画を削除し、
  /// 承認された動画だけを残す。削除に失敗したものがあれば false（承認自体は完了している）。
  Future<bool> approve({
    required String requestId,
    required String uid,
  }) async {
    await _transition(
      requestId: requestId,
      uid: uid,
      role: UserRole.requester,
      action: RequestAction.approve,
      update: (r) => {
        'approvedVersion': r.submissionCount,
        'approvedAt': FieldValue.serverTimestamp(),
      },
      notification: (r) => _Notice(
        id: '${requestId}_approved',
        type: NotificationType.approved,
        recipientId: r.editorId,
        message: '承認されました：${r.title}（投稿をお願いします）',
      ),
    );
    return _deleteUnapprovedFiles(requestId);
  }

  /// 承認後の整理：依頼時の添付素材（動画・画像・BGM・資料）と、承認されなかった提出動画を、
  /// Storage から消す。承認されなかった提出動画の記録（Firestore の submissions）も消す。
  /// Storage から消せなかった動画の記録は、あとでやり直せるように残す。
  Future<bool> _deleteUnapprovedFiles(String requestId) async {
    try {
      final snap = await _requests.doc(requestId).get();
      final data = snap.data();
      if (data == null) return false;
      final r = VideoRequest.fromDoc(snap.id, data);
      if (r.approvedVersion == null) return false;
      var ok = true;
      for (final a in r.attachments) {
        if (a.path.isNotEmpty && !await _storage.delete(a.path)) ok = false;
      }
      final unapproved = [
        for (final d
            in (await _requests.doc(requestId).collection('submissions').get())
                .docs)
          if (Submission.fromMap(d.data()).version != r.approvedVersion) d
      ];
      final batch = _db.batch();
      for (final d in unapproved) {
        final path = Submission.fromMap(d.data()).path;
        if (path.isEmpty || await _storage.delete(path)) {
          batch.delete(d.reference);
        } else {
          ok = false;
        }
      }
      await batch.commit();
      return ok;
    } catch (_) {
      return false;
    }
  }

  // ---- 編集者 ----

  /// 依頼者へ問い合わせる。問合せは担当の決定ではない（担当になるのは「受注」だけ）。
  /// 担当がいない間は、複数の編集者が続けて問い合わせられる。問合せは履歴に積み、全員が見られる。
  Future<void> askForInfo({
    required String requestId,
    required String uid,
    required String reason,
  }) async {
    if (reason.trim().isEmpty) {
      throw RequestStateException('確認したい内容（理由）を入力してください');
    }
    final name = await _displayName(uid);
    await _transition(
      requestId: requestId,
      uid: uid,
      role: UserRole.editor,
      action: RequestAction.askForInfo,
      update: (r) => {
        'reviewReason': reason.trim(),
        'reviewRound': r.reviewRound + 1,
        // 問合せ中の依頼を開けるのは、依頼主と、問合せをした編集者だけ。
        'inquirerIds': FieldValue.arrayUnion([uid]),
        // 修正の依頼への問合せは、回答のあと修正に戻す印を付ける。
        if (r.status == RequestStatus.revision) 'inquiryFrom': 'revision',
      },
      // 問合せの履歴は、状態の更新と同時に記録する（番号は更新後の回数）。
      extra: (tx, r) => tx.set(
        _requests
            .doc(requestId)
            .collection('inquiries')
            .doc('r${r.reviewRound + 1}'),
        {
          'round': r.reviewRound + 1,
          'question': reason.trim(),
          'editorId': uid,
          'editorName': name,
          'askedAt': FieldValue.serverTimestamp(),
          'answer': null,
          'answeredAt': null,
        },
      ),
      notification: (r) => _Notice(
        id: '${requestId}_needsinfo_${r.reviewRound + 1}',
        type: NotificationType.needsInfo,
        recipientId: r.requesterId,
        message: '${name ?? '編集者'}様より問合せ：${r.title}\n${reason.trim()}',
      ),
    );
  }

  /// 編集を開始する。担当編集者の決定方法は未確定のため、暫定で最初に
  /// 編集を開始した編集者を担当とする。
  Future<void> startEditing(
      {required String requestId, required String uid}) async {
    final name = await _displayName(uid);
    await _transition(
      requestId: requestId,
      uid: uid,
      role: UserRole.editor,
      action: RequestAction.startEditing,
      // 編集を開始した人のログイン名を、編集担当として残す。
      update: (r) => {'editorId': uid, if (name != null) 'editorName': name},
      // 担当が決まったことを、依頼者へ知らせる。
      notification: (r) => _Notice(
        id: '${requestId}_assigned',
        type: NotificationType.assigned,
        recipientId: r.requesterId,
        message: '担当が決まりました：${r.title}'
            '${name == null ? '' : '（担当：$name）'}',
      ),
    );
  }

  /// ログイン中のスタッフの表示名（投稿者名の初期値など）。分からなければ null。
  Future<String?> displayName(String uid) => _displayName(uid);

  /// ログイン中のスタッフの表示名。プロフィールの名前 → 認証の表示名 → メールの順。
  Future<String?> _displayName(String uid) async {
    final profile = await userName(uid);
    if (profile != null) return profile;
    try {
      final u = FirebaseAuth.instance.currentUser;
      final n = u?.displayName?.trim();
      if (n != null && n.isNotEmpty) return n;
      final mail = u?.email;
      return mail?.split('@').first;
    } catch (_) {
      return null;
    }
  }

  /// 初稿・修正動画を保存して提出する。保存に失敗した場合は状態も通知も変えない。
  Future<void> submitVideo({
    required String requestId,
    required String uid,
    required UploadFile file,
  }) async {
    final snap = await _requests.doc(requestId).get();
    if (!snap.exists) throw RequestStateException('依頼が見つかりません');
    final cur = _Snapshot.from(snap);
    final check = nextStatus(
        current: cur.status,
        action: RequestAction.submitVideo,
        role: UserRole.editor);
    if (check == null || cur.editorId != uid) {
      throw RequestStateException('この依頼は現在、動画を提出できない状態です');
    }
    final version = cur.submissionCount + 1;
    final path = 'videos/$requestId/v$version/${_safe(file.name)}';
    await _storage.upload(path, file,
        contentType: StorageService.contentTypeFor(file.name, video: true));
    // 一覧用の静止画サムネイル（承認後のライブラリで使う）。
    final thumbPath =
        await _uploadThumbnail('videos/$requestId/v$version/thumb.jpg', file);
    await _transition(
      requestId: requestId,
      uid: uid,
      role: UserRole.editor,
      action: RequestAction.submitVideo,
      // 保存中に別の提出が入っていないことを確認する。
      guard: (r) => r.submissionCount == cur.submissionCount,
      update: (r) => {'submissionCount': version, 'revisionNote': null},
      extra: (tx, r) => tx.set(
        _requests.doc(requestId).collection('submissions').doc('v$version'),
        {
          'version': version,
          'name': file.name,
          'path': path,
          'size': file.size,
          if (thumbPath != null) 'thumbPath': thumbPath,
          'uploadedBy': uid,
          'createdAt': FieldValue.serverTimestamp(),
        },
      ),
      notification: (r) => _Notice(
        id: '${requestId}_review_$version',
        type: NotificationType.reviewRequested,
        recipientId: r.requesterId,
        message: r.status == RequestStatus.revision
            ? '修正動画が届きました：${r.title}'
            : '初稿が届きました：${r.title}',
      ),
    );
  }

  /// 承認済みの動画を「投稿済」にする。投稿先・自動投稿は未確定のため、
  /// 編集者が手動で投稿した結果を記録するだけで外部APIは呼ばない。
  Future<void> markPosted({required String requestId, required String uid}) =>
      _transition(
        requestId: requestId,
        uid: uid,
        role: UserRole.editor,
        action: RequestAction.markPosted,
        update: (r) => {'postedAt': FieldValue.serverTimestamp()},
      );

  /// 依頼者が、承認前の依頼を取り消す（完全に削除する）。元には戻せない。
  /// 提出動画・修正指示・問合せ履歴の記録も一緒に消す。担当の編集者がいれば通知する。
  /// Storage に保存した添付・動画のファイルは、ここでは消さない。
  Future<void> cancelRequest(
      {required String requestId, required String uid}) async {
    final ref = _requests.doc(requestId);
    final snap = await ref.get();
    if (!snap.exists) throw RequestStateException('依頼が見つかりません');
    final r = _Snapshot.from(snap);
    if (r.requesterId != uid) {
      throw RequestStateException('依頼者本人だけが取り消せます');
    }
    if (r.status == RequestStatus.posted || r.approvedVersion != null) {
      throw RequestStateException('承認後の依頼は取り消せません');
    }
    final subs = await ref.collection('submissions').get();
    final editor = r.editorId;
    await _deleteRecords(ref, subs.docs, notify: (batch) {
      if (editor == null) return;
      batch.set(_notifications.doc('${requestId}_cancelled'), {
        'requestId': requestId,
        'type': NotificationType.cancelled.name,
        'audience': 'user',
        'recipientId': editor,
        'actorId': uid,
        'message': '依頼が取り消されました：${r.title}',
        'createdAt': FieldValue.serverTimestamp(),
      });
    });
  }

  /// 投稿済み（ライブラリにある）依頼を削除する。依頼者（直接追加した動画は追加した人）本人と、
  /// 管理者だけ。元には戻せない。
  /// Storage の動画を消してから、提出動画・修正指示・問合せ履歴の記録と、依頼を消す。
  /// Storage から消せなかったときは、記録を残したまま失敗にする（あとでやり直せる）。
  Future<void> deletePostedRequest(
      {required String requestId, required String uid}) async {
    final ref = _requests.doc(requestId);
    final snap = await ref.get();
    if (!snap.exists) throw RequestStateException('依頼が見つかりません');
    final r = _Snapshot.from(snap);
    if (r.requesterId != uid && !await _isManager(uid)) {
      throw RequestStateException('削除できるのは、依頼した本人と管理者だけです');
    }
    if (r.status != RequestStatus.posted) {
      throw RequestStateException('投稿済みの依頼だけ削除できます');
    }
    final subs = await ref.collection('submissions').get();
    for (final d in subs.docs) {
      final video = Submission.fromMap(d.data());
      if (video.path.isNotEmpty && !await _storage.delete(video.path)) {
        throw RequestStateException('動画を削除できませんでした。通信を確認して、もう一度お試しください');
      }
      // ライブラリから追加した動画は、静止画も消す（消せなくても、削除は続ける）。
      final thumb = video.thumbPath;
      if (thumb != null &&
          (thumb.startsWith('library/') || thumb.startsWith('direct/'))) {
        await _storage.delete(thumb);
      }
    }
    await _deleteRecords(ref, subs.docs);
  }

  Future<bool> _isManager(String uid) async =>
      (await _db.collection('roles').doc(uid).get()).data()?['manager'] == true;

  // ---- 共通 ----

  Future<void> _transition({
    required String requestId,
    required String uid,
    required UserRole role,
    required RequestAction action,
    required Map<String, Object?> Function(_Snapshot) update,
    bool Function(_Snapshot)? guard,
    void Function(Transaction, _Snapshot)? extra,
    _Notice? Function(_Snapshot)? notification,
  }) {
    return _db.runTransaction((tx) async {
      final ref = _requests.doc(requestId);
      final snap = await tx.get(ref);
      if (!snap.exists) throw RequestStateException('依頼が見つかりません');
      final r = _Snapshot.from(snap);
      final owner = role == UserRole.requester
          ? r.requesterId == uid
          : (r.editorId == uid ||
              (r.editorId == null &&
                  (action == RequestAction.startEditing ||
                      action == RequestAction.askForInfo)));
      final next = nextStatus(
          current: r.status,
          action: action,
          role: role,
          approved: r.approvedVersion != null,
          inquiryFromRevision: r.inquiryFromRevision);
      if (!owner || next == null || (guard != null && !guard(r))) {
        throw RequestStateException('依頼の状態が変わっています。画面を更新して確認してください');
      }
      tx.update(ref, {
        ...update(r),
        'status': next.name,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      extra?.call(tx, r);
      final n = notification?.call(r);
      if (n != null) {
        tx.set(_notifications.doc(n.id), {
          'requestId': requestId,
          'type': n.type.name,
          'audience': 'user',
          'recipientId': n.recipientId,
          'actorId': uid,
          'message': n.message,
          'createdAt': FieldValue.serverTimestamp(),
        });
      }
    });
  }

  static List<VideoRequest> _toRequests(
      List<QueryDocumentSnapshot<Map<String, dynamic>>> docs) {
    final list = [for (final d in docs) VideoRequest.fromDoc(d.id, d.data())];
    list.sort((a, b) => (b.createdAt ?? DateTime.now())
        .compareTo(a.createdAt ?? DateTime.now()));
    return list;
  }

  static String _safe(String name) =>
      name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
}

class _Notice {
  _Notice({
    required this.id,
    required this.type,
    required this.message,
    this.recipientId,
  });
  final String id;
  final NotificationType type;
  final String message;
  final String? recipientId;
}

class _Snapshot {
  _Snapshot.from(DocumentSnapshot<Map<String, dynamic>> s)
      : status =
            RequestStatus.parse(s.data()!['status']) ?? RequestStatus.pending,
        requesterId = (s.data()!['requesterId'] as String?) ?? '',
        editorId = s.data()!['editorId'] as String?,
        title = (s.data()!['title'] as String?) ?? '',
        submissionCount = (s.data()!['submissionCount'] as num?)?.toInt() ?? 0,
        approvedVersion = (s.data()!['approvedVersion'] as num?)?.toInt(),
        reviewRound = (s.data()!['reviewRound'] as num?)?.toInt() ?? 0,
        inquiryFromRevision = s.data()!['inquiryFrom'] == 'revision',
        direct = s.data()!['source'] == 'direct';

  final RequestStatus status;
  final String requesterId;
  final String? editorId;
  final String title;
  final int submissionCount;
  final int? approvedVersion;
  final int reviewRound;
  final bool inquiryFromRevision;
  final bool direct;
}

/// 2つのクエリ購読を結合し、どちらかが更新されるたびに重複なしで流す。
Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _merge(
  Stream<QuerySnapshot<Map<String, dynamic>>> a,
  Stream<QuerySnapshot<Map<String, dynamic>>> b,
) {
  late StreamController<List<QueryDocumentSnapshot<Map<String, dynamic>>>> c;
  final subs = <StreamSubscription<Object?>>[];
  List<QueryDocumentSnapshot<Map<String, dynamic>>>? la, lb;
  void emit() {
    if (la == null || lb == null) return;
    final byId = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{
      for (final d in [...la!, ...lb!]) d.id: d,
    };
    c.add(byId.values.toList());
  }

  c = StreamController(
    onListen: () {
      subs.add(a.listen((q) {
        la = q.docs;
        emit();
      }, onError: c.addError));
      subs.add(b.listen((q) {
        lb = q.docs;
        emit();
      }, onError: c.addError));
    },
    onCancel: () async {
      for (final s in subs) {
        await s.cancel();
      }
    },
  );
  return c.stream;
}
