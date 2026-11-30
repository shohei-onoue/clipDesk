import 'dart:typed_data';

import 'package:clipdesk/core/app_settings.dart';
import 'package:clipdesk/data/request_repository.dart';
import 'package:clipdesk/data/services.dart';
import 'package:clipdesk/data/storage_service.dart';
import 'package:clipdesk/screens/delivery_library_screen.dart';
import 'package:clipdesk/widgets/library_upload_dialog.dart';
import 'package:clipdesk/widgets/ruby_text.dart';
import 'package:clipdesk/widgets/swipe_actions.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:flutter_test/flutter_test.dart';

class _FakeStorage extends StorageService {
  @override
  Future<void> upload(String path, UploadFile file,
      {required String contentType}) async {}

  @override
  Future<String> downloadUrl(String path) async => 'https://example.com/$path';
}

void main() {
  testWidgets('ライブラリのアップロードボタンから動画を追加すると、カードに題名・日時・投稿者名が出る', (tester) async {
    AppSettings.instance.resetForTest();
    final db = FakeFirebaseFirestore();
    Services.repo = RequestRepository(db: db, storage: _FakeStorage());
    Services.uidOverride = 'u1';
    final original = pickLibraryVideo;
    addTearDown(() {
      pickLibraryVideo = original;
      Services.uidOverride = null;
    });
    pickLibraryVideo = () async => UploadFile(
        name: 'finished.mp4', size: 3, read: () async => Uint8List(3));
    await db.collection('roles').doc('u1').set({'role': 'staff'});
    await db.collection('users').doc('u1').set({'name': '山田 花子'});

    Future<void> settle() async {
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(seconds: 1));
      }
    }

    await tester.pumpWidget(const MaterialApp(home: DeliveryLibraryScreen()));
    await settle();
    await tester.tap(find.byTooltip('完成した動画を追加'));
    await settle();
    // 投稿者名には、自分の名前が入る。
    expect(find.widgetWithText(TextField, '山田 花子'), findsOneWidget);

    await tester.tap(find.text('動画を選ぶ'));
    await settle();
    expect(find.text('finished.mp4'), findsOneWidget);
    // タイトルが空なら、追加しない。
    await tester.tap(find.text('アップロード'));
    await settle();
    expect(find.text('エラー：動画タイトルが未入力です。入力してください'), findsOneWidget);
    expect((await db.collection('requests').get()).docs, isEmpty);

    await tester.enterText(find.byType(TextField).first, '会社紹介の完成版');
    await tester.tap(find.text('アップロード'));
    await settle();

    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('ライブラリに追加しました'), findsOneWidget);
    expect(find.text('会社紹介の完成版'), findsOneWidget);
    expect(find.text('山田 花子'), findsOneWidget);
    final saved = (await db.collection('requests').get()).docs.single.data();
    final at = (saved['approvedAt'] as dynamic).toDate() as DateTime;
    String two(int n) => n.toString().padLeft(2, '0');
    expect(
        find.text(
            '${at.year}/${two(at.month)}/${two(at.day)} ${two(at.hour)}:${two(at.minute)}'),
        findsOneWidget);
    expect(DateTime.now().difference(at).inMinutes, lessThan(1));

    // カードのダウンロードアイコンから、保存先のメニューが出る（動画の再生は始まらない）。
    await tester.tap(find.byTooltip('ダウンロード（保存先を選ぶ）'));
    await settle();
    for (final d in ['この端末に保存', 'Dropbox', 'Google ドライブ', 'OneDrive']) {
      expect(find.text(d), findsOneWidget);
    }
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('ダウンロードアイコンがあっても、文字「大」＋ふりがなではみ出さない', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = AppSettings.instance..resetForTest();
    settings.setTextSize(TextSizeLevel.large);
    settings.setRuby(true);
    addTearDown(settings.resetForTest);
    final db = FakeFirebaseFirestore();
    final repo = RequestRepository(db: db, storage: _FakeStorage());
    Services.repo = repo;
    Services.uidOverride = 'u1';
    addTearDown(() => Services.uidOverride = null);
    await db.collection('roles').doc('u1').set({'role': 'staff'});
    await repo.addLibraryVideo(
        requestId: 'lib1',
        uid: 'u1',
        title: '新商品紹介動画の完成版をお届けします',
        posterName: '投稿 太郎',
        uploadedAt: DateTime(2026, 11, 26),
        file:
            UploadFile(name: 'a.mp4', size: 3, read: () async => Uint8List(3)));

    await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!),
        home: const DeliveryLibraryScreen()));
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.byTooltip('ダウンロード（保存先を選ぶ）'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('左へのスライドの削除ボタンは、依頼した本人と管理者のカードに出る', (tester) async {
    AppSettings.instance.resetForTest();
    for (final (uid, manager, expected) in [
      ('owner', false, 1),
      ('other', false, 0),
      ('boss', true, 1),
    ]) {
      final db = FakeFirebaseFirestore();
      final repo = RequestRepository(db: db, storage: _FakeStorage());
      Services.repo = repo;
      Services.uidOverride = uid;
      addTearDown(() => Services.uidOverride = null);
      await db
          .collection('roles')
          .doc(uid)
          .set({'role': 'staff', 'manager': manager});
      await repo.addLibraryVideo(
          requestId: 'lib1',
          uid: 'owner',
          title: '完成版',
          posterName: '投稿 太郎',
          uploadedAt: DateTime(2026, 11, 26),
          file: UploadFile(
              name: 'a.mp4', size: 3, read: () async => Uint8List(3)));

      await tester.pumpWidget(
          MaterialApp(home: DeliveryLibraryScreen(key: ValueKey(uid))));
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.byType(SwipeActions), findsNWidgets(expected), reason: uid);
    }
  });
}
