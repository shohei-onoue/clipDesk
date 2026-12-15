import 'dart:typed_data';

import 'package:clipdesk/core/app_settings.dart';
import 'package:clipdesk/data/request_repository.dart';
import 'package:clipdesk/data/services.dart';
import 'package:clipdesk/data/storage_service.dart';
import 'package:clipdesk/domain/brief.dart';
import 'package:clipdesk/domain/review_comment.dart';
import 'package:clipdesk/domain/video_request.dart';
import 'package:clipdesk/widgets/review_view.dart';
import 'package:clipdesk/widgets/submission_player.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeStorage extends StorageService {
  final saved = <String>[];
  final deleted = <String>[];
  bool fail = false;

  @override
  Future<void> upload(String path, UploadFile file,
      {required String contentType}) async {
    if (fail) throw StateError('network');
    saved.add(path);
  }

  @override
  Future<bool> delete(String path) async {
    deleted.add(path);
    return true;
  }
}

UploadFile _file(String n) =>
    UploadFile(name: n, size: 3, read: () async => Uint8List(3));

void main() {
  late FakeFirebaseFirestore db;
  late _FakeStorage storage;
  late RequestRepository repo;

  setUp(() async {
    db = FakeFirebaseFirestore();
    storage = _FakeStorage();
    repo = RequestRepository(db: db, storage: storage);
    Services.repo = repo;
    AppSettings.instance.resetForTest();
    for (final (id, name) in [('req', '依頼 太郎'), ('ed', '編集 花子')]) {
      await db.collection('roles').doc(id).set({'role': 'staff'});
      await db.collection('users').doc(id).set({'name': name});
    }
  });

  /// 受注して初稿を提出し、承認待ちにした依頼。
  Future<void> inReview() async {
    await repo.createRequest(
        requestId: 'r1',
        requesterId: 'req',
        brief: const Brief(title: '紹介', purpose: 'p', deliveryTerms: 'd'),
        dueDate: DateTime(2027, 1, 10),
        videos: [_file('a.mp4')],
        references: const []);
    await repo.startEditing(requestId: 'r1', uid: 'ed');
    await repo.submitVideo(requestId: 'r1', uid: 'ed', file: _file('v1.mp4'));
  }

  Future<VideoRequest> request([String id = 'r1']) async =>
      (await repo.watchRequest(id).first)!;

  Future<void> add(int start, String text,
          {int? end, String uid = 'req', int version = 1}) =>
      repo.addComment(
          requestId: 'r1',
          uid: uid,
          version: version,
          startMs: start,
          endMs: end,
          text: text);

  test('時間の表示は桁をそろえ、範囲は〜でつなぐ', () {
    expect(formatTimecode(0), '00:00');
    expect(formatTimecode(12999), '00:12');
    expect(formatTimecode(65000), '01:05');
    expect(formatTimecode(3661000), '1:01:01');
    expect(timeRangeLabel(5000, 8000), '00:05〜00:08');
  });

  test('指示は時間順に並び、修正依頼の文章になる', () async {
    await inReview();
    await add(30000, 'BGMを下げる', end: 45000);
    await add(12000, ' テロップを直す ');
    final list = await repo.watchComments('r1').first;
    expect(list.map((c) => c.startMs), [12000, 30000]);
    expect(list.first.text, 'テロップを直す');
    expect(revisionSummary(list, note: '全体に明るく'),
        '[00:12] テロップを直す\n[00:30〜00:45] BGMを下げる\n全体：全体に明るく');
  });

  test('指示を書けるのは、承認を依頼された人が承認待ちの最新版にだけ', () async {
    await inReview();
    final fails = throwsA(isA<RequestStateException>());
    await expectLater(add(0, '　'), fails);
    await expectLater(add(5000, '逆の範囲', end: 5000), fails);
    await expectLater(add(0, '編集者', uid: 'ed'), fails);
    await expectLater(add(0, '古い版', version: 2), fails);
    await add(1000, '直す');
    final c = (await repo.watchComments('r1').first).single;

    await repo.updateComment(
        requestId: 'r1',
        uid: 'req',
        comment: c,
        startMs: 2000,
        endMs: 4000,
        text: '直した');
    expect(
        (await repo.watchComments('r1').first).single.timeLabel, '00:02〜00:04');

    // 修正依頼を送ったあとは、書き足し・直し・削除ができない。
    await repo.requestRevision(
        requestId: 'r1', uid: 'req', instruction: '[00:02] 直した', notice: '1件');
    await expectLater(add(0, '後から'), fails);
    await expectLater(
        repo.deleteComment(requestId: 'r1', uid: 'req', comment: c), fails);

    // 担当の編集者は、対応済みの印を付けられる。
    await repo.setCommentResolved(
        requestId: 'r1', commentId: c.id, resolved: true);
    expect((await repo.watchComments('r1').first).single.resolved, isTrue);
    final q = await request();
    expect(canResolve(q, 'ed', 1), isTrue);
    expect(canResolve(q, 'req', 1), isFalse);
    expect(canAnnotate(q, 'req', 1), isFalse);
  });

  test('依頼の取り消しで、指示の記録も消える', () async {
    await inReview();
    await add(1000, '直す');
    await repo.cancelRequest(requestId: 'r1', uid: 'req');
    expect(await repo.watchComments('r1').first, isEmpty);
  });

  Future<void> direct({bool askReview = true, String reviewer = 'req'}) =>
      repo.createDirectUpload(
          requestId: 'd1',
          uid: 'ed',
          title: ' 告知動画 ',
          reviewerId: reviewer,
          reviewerName: '依頼 太郎',
          askReview: askReview,
          file: _file('告知.mp4'));

  test('直接アップロード（承認を依頼）：承認する人の承認待ちになり、通知が届く', () async {
    await direct();
    await direct(); // 再試行しても1件。
    final q = await request('d1');
    expect(q.directUpload, isTrue);
    expect(q.requesterId, 'req');
    expect(q.editorId, 'ed');
    expect(q.editorName, '編集 花子');
    expect(q.statusLabel, '初稿確認');
    expect(q.submissionCount, 1);
    final video = (await repo.watchSubmissions('d1').first).single;
    expect(video.path, startsWith('direct/ed/d1/'));
    final notes = (await db.collection('notifications').get()).docs;
    expect(notes.single.data()['recipientId'], 'req');
    expect(notes.single.data()['type'], 'reviewRequested');
    // ダッシュボードの一覧に出る。
    expect((await repo.watchActiveRequests().first).map((r) => r.id), ['d1']);
    // 承認する人は、そのまま指示を書いて修正を頼める。
    await repo.addComment(
        requestId: 'd1', uid: 'req', version: 1, startMs: 0, text: '冒頭を短く');
    await repo.requestRevision(
        requestId: 'd1', uid: 'req', instruction: '[00:00] 冒頭を短く');
    await repo.submitVideo(requestId: 'd1', uid: 'ed', file: _file('v2.mp4'));
    // 偽のFirestoreの購読は直後だと古い値を返すことがあるため、記録を直接読む。
    final saved = await db.collection('requests').doc('d1').get();
    expect(saved.data()!['submissionCount'], 2);
  });

  test('直接アップロード（編集中）：通知せず、本人が取り消すと動画も消える', () async {
    await direct(askReview: false);
    expect((await request('d1')).statusLabel, '編集中');
    expect((await db.collection('notifications').get()).docs, isEmpty);
    await expectLater(repo.cancelDirectUpload(requestId: 'd1', uid: 'req'),
        throwsA(isA<RequestStateException>()));
    await repo.cancelDirectUpload(requestId: 'd1', uid: 'ed');
    expect((await db.collection('requests').get()).docs, isEmpty);
    expect(storage.deleted.single, startsWith('direct/ed/d1/'));
  });

  test('直接アップロード：自分は承認する人にできず、保存に失敗したら記録を作らない', () async {
    await expectLater(
        direct(reviewer: 'ed'), throwsA(isA<RequestStateException>()));
    storage.fail = true;
    await expectLater(direct(), throwsA(isA<StateError>()));
    expect((await db.collection('requests').get()).docs, isEmpty);
  });

  test('承認を頼める相手は、自分以外の登録済みスタッフ', () async {
    await db.collection('users').doc('waiting').set({'name': '承認前'});
    final list = await repo.reviewerCandidates('ed', directory: false);
    expect(list.map((u) => u.uid), ['req']);
  });

  group('指示の画面', () {
    late VideoPanelController player;

    Future<void> open(WidgetTester tester,
        {String uid = 'req', Size size = const Size(390, 844)}) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      final q = (await tester.runAsync(request))!;
      final sub =
          (await tester.runAsync(() => repo.watchSubmissions('r1').first))!
              .single;
      player = VideoPanelController();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ReviewView(
              request: q,
              uid: uid,
              submission: sub,
              title: '告知動画',
              onClose: () {},
              actions: const SizedBox(height: 56),
              player: player),
        ),
      ));
      await tester.pump();
      // テストでは動画を再生できないため、再生位置を直接与える。
      player.duration.value = 60000;
      player.position.value = 12000;
      await tester.pump();
    }

    testWidgets('押した時間に指示を書き、範囲にして保存する', (tester) async {
      await tester.runAsync(inReview);
      await open(tester);
      await tester.tap(find.text('00:12 に指示を書く'));
      await tester.pump();
      expect(find.text('開始 00:12'), findsOneWidget);
      await tester.tap(find.text('範囲で指定する'));
      await tester.pump();
      // 範囲の終了は、開始の5秒後から始まる。
      expect(find.text('終了 00:17'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'ロゴを大きく');
      await tester.runAsync(() async {
        await tester.tap(find.text('指示を追加'));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      // 保存すると入力欄は閉じて、指示の文章が動画の上に出る。
      expect(find.byType(TextField), findsNothing);
      expect(find.text('00:12〜00:17'), findsOneWidget);
      expect(find.text('ロゴを大きく'), findsOneWidget);
      await tester.tap(find.text('指示 1件'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('指示を直す'), findsOneWidget);
      expect(find.text('ロゴを大きく'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('担当の編集者は、書き込めず、対応済みを付けられる', (tester) async {
      await tester.runAsync(() async {
        await inReview();
        await add(1000, '直す');
        await repo.requestRevision(
            requestId: 'r1', uid: 'req', instruction: '直す');
      });
      await open(tester, uid: 'ed');
      expect(find.byTooltip('指示を直す'), findsNothing);
      expect(find.textContaining('に指示を書く'), findsNothing);
      expect(find.text('指示 1件（対応済み 0件）'), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.byType(Checkbox));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(find.text('指示 1件（対応済み 1件）'), findsOneWidget);
    });

    for (final (name, size) in [
      ('縦長', const Size(360, 640)),
      ('横長', const Size(740, 360)),
      ('パソコン', const Size(1200, 800)),
    ]) {
      testWidgets('はみ出さない：$name', (tester) async {
        await tester.runAsync(() async {
          await inReview();
          await add(1000, '長い指示の文章です。' * 6, end: 9000);
        });
        await open(tester, size: size);
        expect(tester.takeException(), isNull);
        await tester.tap(find.textContaining('指示 1件'));
        await tester.pump();
        expect(tester.takeException(), isNull);
        await tester.tap(find.textContaining('に指示を書く'));
        await tester.pump();
        expect(tester.takeException(), isNull);
      });
    }
  });
}
