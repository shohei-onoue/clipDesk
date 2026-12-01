import 'dart:async';

import 'package:clipdesk/core/app_settings.dart';
import 'package:clipdesk/core/push/push_platform.dart';
import 'package:clipdesk/data/push_open.dart';
import 'package:clipdesk/data/push_service.dart';
import 'package:clipdesk/data/request_repository.dart';
import 'package:clipdesk/data/services.dart';
import 'package:clipdesk/data/storage_service.dart';
import 'package:clipdesk/screens/settings_screen.dart';
import 'package:clipdesk/widgets/confirm_logout.dart';
import 'package:clipdesk/widgets/push_notice.dart';
import 'package:clipdesk/widgets/ruby_text.dart' as ruby;
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakePush implements PushPlatform {
  @override
  bool supported = true;
  @override
  bool needsHomeScreen = false;
  @override
  bool sessionOnly = false;
  @override
  String permission = 'default';

  /// 許可を求めたときの答え。
  String answer = 'granted';
  PushTarget? opened;
  int deleted = 0;

  /// 返事を遅らせるときに使う。
  Completer<String?>? tokenReply;
  Completer<void>? deleteReply;
  Completer<PushTarget?>? openedReply;
  bool tokenFails = false;

  @override
  Future<String> requestPermission() async {
    // 閉じただけ（未回答）なら、許可の状態は変わらない。
    permission = answer;
    return answer;
  }

  @override
  Future<String?> token(String publicKey) {
    if (tokenFails) return Future.error(StateError('offline'));
    return tokenReply?.future ?? Future.value('device-1');
  }

  @override
  Future<void> deleteToken() {
    deleted++;
    return deleteReply?.future ?? Future.value();
  }

  @override
  Future<PushTarget?> takeOpened() {
    if (openedReply != null) return openedReply!.future;
    final target = opened;
    opened = null;
    return Future.value(target);
  }

  @override
  void listenOpened(void Function() onOpened) {}
}

/// 通信できないとき：宛先の記録の削除が終わらない。
class _OfflineRepo extends RequestRepository {
  _OfflineRepo(FakeFirebaseFirestore db)
      : super(db: db, storage: StorageService());

  @override
  Future<void> deletePushToken(String token) => Completer<void>().future;
}

void main() {
  late FakeFirebaseFirestore db;
  late _FakePush device;
  final original = PushService.instance;
  const short = Duration(milliseconds: 20);

  PushService service({String publicKey = 'key'}) => PushService(
      platform: device,
      publicKey: publicKey,
      limit: short,
      registerLimit: short);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    db = FakeFirebaseFirestore();
    Services.repo = RequestRepository(db: db, storage: StorageService());
    Services.uidOverride = 'u1';
    device = _FakePush();
    PushService.instance = service();
    PushOpen.reset();
  });

  tearDown(() {
    Services.uidOverride = null;
    Services.signOutOverride = null;
    PushService.instance = original;
    PushOpen.reset();
    AppSettings.instance.resetForTest();
  });

  Future<Map<String, dynamic>?> saved() async =>
      (await db.collection('pushTokens').doc('device-1').get()).data();

  Finder label(String text) =>
      find.byWidgetPredicate((w) => w is ruby.Text && w.data == text,
          description: text);

  PushTarget target(
          {String recipient = 'u1',
          String type = 'newRequest',
          DateTime? tappedAt}) =>
      PushTarget(
          requestId: 'r1',
          recipientUid: recipient,
          notificationId: 'r1_new',
          type: type,
          tappedAt: tappedAt);

  group('宛先の登録', () {
    test('許可されたら自分の名義で保存し、ログアウトで消す', () async {
      expect(await PushService.instance.enable('u1'), PushResult.registered);
      expect((await saved())!['uid'], 'u1');
      await PushService.instance.unregister();
      expect(await saved(), isNull);
      expect(device.deleted, 1);
    });

    test('拒否と、確認を閉じただけ（未回答）を区別して、どちらも保存しない', () async {
      device.answer = 'default';
      expect(await PushService.instance.enable('u1'), PushResult.dismissed);
      device.answer = 'denied';
      expect(await PushService.instance.enable('u1'), PushResult.denied);
      expect(await saved(), isNull);
    });

    test('公開鍵がないときや、使えない端末では何もしない', () async {
      device.permission = 'granted';
      expect(await service(publicKey: '').register('u1'), isFalse);
      device.supported = false;
      expect(await service().register('u1'), isFalse);
      expect(await saved(), isNull);
    });

    test('「ログイン状態を維持する」がオフなら、登録せず、残っている宛先を無効にする', () async {
      device
        ..permission = 'granted'
        ..sessionOnly = true;
      expect(await PushService.instance.sync('u1'), isNull);
      expect(await saved(), isNull);
      expect(device.deleted, 1);
      expect(PushService.instance.canAsk, isFalse);
    });

    test('オフにしたら登録し直さない。オンに戻すと登録する', () async {
      await PushService.instance.enable('u1');
      await PushService.instance.disable('u1');
      expect(await saved(), isNull);
      expect(await PushService.instance.sync('u1'), isNull);
      expect(await saved(), isNull);
      // ほかの人の設定には影響しない。
      expect(await PushService.instance.isOff('u2'), isFalse);
      expect(await PushService.instance.enable('u1'), PushResult.registered);
      expect(await PushService.instance.sync('u1'), PushResult.registered);
    });

    test('記録の削除が終わらなくても、宛先は無効にして、時間で区切る', () async {
      Services.repo = _OfflineRepo(db);
      await PushService.instance.enable('u1');
      await PushService.instance.unregister();
      expect(device.deleted, 1);
    });

    test('ログアウトより前に始まった登録は、保存しない', () async {
      device
        ..permission = 'granted'
        ..tokenReply = Completer<String?>();
      final push = PushService.instance;
      final registering = push.register('u1');
      final leaving = push.unregister();
      device.tokenReply!.complete('device-1');
      expect(await registering, isFalse);
      await leaving;
      expect(await saved(), isNull);
    });

    test('無効化が終わらないうちは、新しい宛先を登録しない', () async {
      device
        ..permission = 'granted'
        ..deleteReply = Completer<void>();
      final push = PushService.instance;
      await push.invalidate(); // 時間で区切って戻るが、処理は残っている。
      expect(await push.register('u1'), isFalse);
      expect(await saved(), isNull);
      device.deleteReply!.complete();
      await pumpEventQueue();
      expect(await push.register('u1'), isTrue);
    });
  });

  group('メイン画面の案内', () {
    Future<void> open(WidgetTester t, {double scale = 1}) async {
      await t.pumpWidget(MaterialApp(
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!),
          home: const Scaffold(body: Column(children: [PushNotice()]))));
      await t.pumpAndSettle();
    }

    testWidgets('「受け取る」で登録して、案内を消す', (t) async {
      await open(t);
      await t.tap(label('受け取る'));
      await t.pumpAndSettle();
      expect(label('受け取る'), findsNothing);
      expect(label('この端末に通知を届けます'), findsOneWidget);
      expect((await saved())!['uid'], 'u1');
    });

    testWidgets('確認を閉じただけなら、拒否とは知らせず、案内を残す', (t) async {
      device.answer = 'default';
      await open(t);
      await t.tap(label('受け取る'));
      await t.pumpAndSettle();
      expect(label(PushResult.dismissed.message), findsOneWidget);
      expect(label(PushResult.denied.message), findsNothing);
      expect(label('受け取る'), findsOneWidget);
    });

    testWidgets('許可済みなら案内を出さず、登録し直す', (t) async {
      device.permission = 'granted';
      await open(t);
      expect(label('受け取る'), findsNothing);
      expect((await saved())!['uid'], 'u1');
    });

    testWidgets('開いたときの登録に失敗したら、再試行できる', (t) async {
      device
        ..permission = 'granted'
        ..tokenFails = true;
      await open(t);
      expect(label('エラー：通知を設定できませんでした'), findsOneWidget);
      device.tokenFails = false;
      await t.tap(label('再試行'));
      await t.pumpAndSettle();
      expect(label('再試行'), findsNothing);
      expect((await saved())!['uid'], 'u1');
    });

    testWidgets('使えない端末では出さない', (t) async {
      device.supported = false;
      await open(t);
      expect(label('受け取る'), findsNothing);
    });

    testWidgets('文字「大」とふりがなでも、はみ出さない', (t) async {
      t.view.physicalSize = const Size(320, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await AppSettings.instance.setRuby(true);
      await open(t, scale: 2);
      expect(t.takeException(), isNull);
    });
  });

  group('設定画面の通知', () {
    Future<void> open(WidgetTester t,
        {Size size = const Size(390, 2400), double scale = 1}) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!),
          home: const SettingsScreen()));
      await t.pumpAndSettle();
    }

    Finder toggle() => find.descendant(
        of: find
            .ancestor(of: label('この端末の通知'), matching: find.byType(Row))
            .first,
        matching: find.byType(Switch));

    testWidgets('スイッチでオフ・オンを切り替える', (t) async {
      await PushService.instance.enable('u1');
      await open(t);
      expect(t.widget<Switch>(toggle()).value, isTrue);
      await t.tap(toggle());
      await t.pumpAndSettle();
      expect(t.widget<Switch>(toggle()).value, isFalse);
      expect(await saved(), isNull);
      await t.tap(toggle());
      await t.pumpAndSettle();
      expect(t.widget<Switch>(toggle()).value, isTrue);
      expect((await saved())!['uid'], 'u1');
    });

    testWidgets('公開鍵がなければ、通知の欄を出さない', (t) async {
      PushService.instance = service(publicKey: '');
      await open(t);
      expect(label('この端末の通知'), findsNothing);
    });

    final reasons = <String, void Function(_FakePush)>{
      'ホーム画面に追加': (d) => d
        ..supported = false
        ..needsHomeScreen = true,
      'この端末では': (d) => d.supported = false,
      'ログイン状態を維持する': (d) => d.sessionOnly = true,
      '端末の設定で許可': (d) => d.permission = 'denied',
    };
    for (final c in reasons.entries) {
      testWidgets('受け取れない理由を出す（${c.key}）。大きい文字でもはみ出さない', (t) async {
        c.value(device);
        await AppSettings.instance.setRuby(true);
        await open(t, size: const Size(320, 4000), scale: 2);
        expect(
            find.byWidgetPredicate(
                (w) => w is ruby.Text && w.data.contains(c.key)),
            findsOneWidget);
        expect(t.takeException(), isNull);
      });
    }
  });

  group('ログアウト', () {
    Future<void> logout(WidgetTester t) async {
      await t.pumpWidget(MaterialApp(
        routes: {
          '/': (_) => const Scaffold(body: Text('オープニング')),
          '/menu': (context) => Scaffold(
              body: TextButton(
                  onPressed: () => confirmAndLogout(context),
                  child: const Text('出る'))),
        },
        initialRoute: '/menu',
        onGenerateInitialRoutes: (_) => [
          MaterialPageRoute<void>(
              settings: const RouteSettings(name: '/menu'),
              builder: (context) => Scaffold(
                  body: TextButton(
                      onPressed: () => confirmAndLogout(context),
                      child: const Text('出る')))),
        ],
      ));
      await t.tap(find.text('出る'));
      await t.pumpAndSettle();
      await t.tap(label('ログアウト'));
    }

    testWidgets('通信できなくても、宛先を無効にしてログアウトする', (t) async {
      Services.repo = _OfflineRepo(db);
      await PushService.instance.enable('u1');
      var signedOut = false;
      Services.signOutOverride = () async => signedOut = true;
      device.opened = target(recipient: 'other');
      await PushOpen.load();
      await logout(t);
      await t.pump();
      expect(label('ログアウトしています…'), findsOneWidget);
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      expect(device.deleted, 1);
      expect(signedOut, isTrue);
      expect(PushOpen.hasPending, isFalse);
      expect(find.text('オープニング'), findsOneWidget);
    });

    testWidgets('失敗したら、画面に戻して知らせる', (t) async {
      device.permission = 'granted';
      Services.signOutOverride = () async => throw StateError('offline');
      await logout(t);
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      expect(label('ログアウトしています…'), findsNothing);
      expect(find.text('出る'), findsOneWidget);
      expect(label('エラー：ログアウトできませんでした。通信を確認して、もう一度お試しください'), findsOneWidget);
    });
  });

  group('通知のタップ', () {
    final shown = <String>[];

    Future<void> app(WidgetTester t, String first) async {
      shown.clear();
      await t.pumpWidget(MaterialApp(
        navigatorKey: PushOpen.navigatorKey,
        onGenerateInitialRoutes: (_) => [
          MaterialPageRoute<void>(
              settings: RouteSettings(name: first),
              builder: (_) => Scaffold(body: Text('画面:$first'))),
        ],
        onGenerateRoute: (s) => MaterialPageRoute<void>(
            settings: s,
            builder: (_) {
              final name = '${s.name} ${s.arguments ?? ''}'.trim();
              shown.add(name);
              return Scaffold(body: Text('画面:$name'));
            }),
        initialRoute: first,
      ));
      await t.pumpAndSettle();
    }

    Future<List<dynamic>?> read(String uid) async =>
        (await db.collection('users').doc(uid).get())
            .data()?['readNotificationIds'] as List<dynamic>?;

    testWidgets('オープニングでタップされたら、ホームの上に依頼を開き、既読にする', (t) async {
      await app(t, '/');
      device.opened = target();
      await PushOpen.receive();
      await t.pumpAndSettle();
      expect(find.text('画面:/request r1'), findsOneWidget);
      PushOpen.navigatorKey.currentState!.pop();
      await t.pumpAndSettle();
      expect(find.text('画面:/menu'), findsOneWidget);
      expect(PushOpen.navigatorKey.currentState!.canPop(), isFalse);
      expect(await read('u1'), ['r1_new']);
    });

    testWidgets('ほかの画面にいるときは、その上に開く', (t) async {
      await app(t, '/library');
      device.opened = target();
      await PushOpen.receive();
      await t.pumpAndSettle();
      PushOpen.navigatorKey.currentState!.pop();
      await t.pumpAndSettle();
      expect(find.text('画面:/library'), findsOneWidget);
    });

    testWidgets('続けて受け取っても、開くのは1回', (t) async {
      await app(t, '/menu');
      device.opened = target();
      await Future.wait([PushOpen.receive(), PushOpen.receive()]);
      await t.pumpAndSettle();
      expect(shown.where((s) => s == '/request r1'), hasLength(1));
    });

    testWidgets('未ログインなら開かずに覚えておき、本人がログインしたら開く', (t) async {
      Services.uidOverride = null;
      await app(t, '/');
      device.opened = target();
      await PushOpen.receive();
      await t.pumpAndSettle();
      expect(find.text('画面:/'), findsOneWidget);
      expect(PushOpen.hasPending, isTrue);
      Services.uidOverride = 'u1';
      PushOpen.openPending();
      await t.pumpAndSettle();
      expect(find.text('画面:/request r1'), findsOneWidget);
    });

    testWidgets('ほかの人がログインしたら、開かず、既読にもせず、捨てる', (t) async {
      Services.uidOverride = null;
      await app(t, '/');
      device.opened = target();
      await PushOpen.receive();
      Services.uidOverride = 'u2';
      expect(PushOpen.canOpen, isFalse);
      PushOpen.openPending();
      await t.pumpAndSettle();
      expect(find.text('画面:/'), findsOneWidget);
      expect(PushOpen.hasPending, isFalse);
      expect(await read('u2'), isNull);
    });

    testWidgets('時間がたった通知は、ログインしても開かない', (t) async {
      Services.uidOverride = null;
      await app(t, '/');
      final tapped = DateTime(2026, 11, 30, 12);
      PushOpen.now = () => tapped;
      device.opened = target(tappedAt: tapped);
      await PushOpen.receive();
      expect(PushOpen.hasPending, isTrue);
      PushOpen.now =
          () => tapped.add(PushOpen.lifetime + const Duration(seconds: 1));
      Services.uidOverride = 'u1';
      PushOpen.openPending();
      await t.pumpAndSettle();
      expect(find.text('画面:/'), findsOneWidget);
      expect(PushOpen.hasPending, isFalse);
    });

    testWidgets('起動のときの読み込みが遅くても待ちすぎず、読めたら開く', (t) async {
      await app(t, '/menu');
      device.openedReply = Completer<PushTarget?>();
      var started = false;
      PushOpen.loadForStartup(limit: short).then((_) => started = true);
      await t.pump(short * 2);
      expect(started, isTrue);
      device.openedReply!.complete(target());
      await t.pumpAndSettle();
      expect(find.text('画面:/request r1'), findsOneWidget);
    });

    testWidgets('取り消された依頼は、ホームを開くだけ', (t) async {
      await app(t, '/');
      device.opened = target(type: 'cancelled');
      await PushOpen.receive();
      await t.pumpAndSettle();
      expect(find.text('画面:/menu'), findsOneWidget);
    });
  });
}
