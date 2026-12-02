import 'package:clipdesk/core/boot_loading.dart';
import 'package:clipdesk/data/request_repository.dart';
import 'package:clipdesk/data/services.dart';
import 'package:clipdesk/data/storage_service.dart';
import 'package:clipdesk/main.dart';
import 'package:clipdesk/screens/login_screen.dart';
import 'package:clipdesk/screens/menu_screen.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUp(() {
    Services.repo = RequestRepository(
        db: FakeFirebaseFirestore(), storage: StorageService());
  });

  tearDown(() => Services.uidOverride = null);

  /// アドレス [address]（#/menu など）でアプリを開く。
  Future<void> open(WidgetTester t, String address) async {
    t.platformDispatcher.defaultRouteNameTestValue = address;
    addTearDown(t.platformDispatcher.clearDefaultRouteNameTestValue);
    await t.pumpWidget(const ClipDeskApp());
    await t.pump();
  }

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 300));
    }
  }

  Future<void> close(WidgetTester t) => t.pumpWidget(const SizedBox.shrink());

  for (final address in ['/menu', '/home', '/library', '/staff', '/unknown']) {
    testWidgets('$address で開いても、オープニングから始まる（未ログイン）', (t) async {
      await open(t, address);
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(find.byType(MenuScreen), findsNothing);
      expect(find.text('SKIP'), findsOneWidget);
      await close(t);
    });
  }

  testWidgets('ログイン状態が残っていても、最初はオープニング。SKIPでホームへ進む', (t) async {
    Services.uidOverride = 'u1';
    await open(t, '/menu');
    await settle(t);
    expect(find.text('SKIP'), findsOneWidget);
    expect(find.byType(MenuScreen), findsNothing);
    await t.tap(find.text('SKIP'));
    await settle(t);
    expect(find.byType(MenuScreen), findsOneWidget);
    expect(find.byType(LoginScreen), findsNothing);
    // 最初の画面へ戻して、ホームでオンにした読み上げ情報（セマンティクス）を片づける。
    Services.uidOverride = null;
    t
        .state<NavigatorState>(find.byType(Navigator))
        .pushNamedAndRemoveUntil('/', (_) => false);
    await settle(t);
    await close(t);
  });

  testWidgets('未ログインでSKIPすると、入力欄が出る', (t) async {
    await open(t, '/');
    await t.tap(find.text('SKIP'));
    await settle(t);
    expect(find.byType(EditableText), findsNWidgets(2));
    await close(t);
  });

  testWidgets('オープニングの動画を出せないときも、読み込み中の画面は消す', (t) async {
    var hidden = 0;
    BootLoading.hideOverride = () => hidden++;
    addTearDown(() => BootLoading.hideOverride = null);
    await open(t, '/');
    await settle(t);
    expect(hidden, 1);
    await close(t);
  });

  testWidgets('起動後に、未ログインでほかの画面を開くと、オープニングへ戻る', (t) async {
    await open(t, '/');
    t.state<NavigatorState>(find.byType(Navigator)).pushNamed('/menu');
    await settle(t);
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.byType(MenuScreen), findsNothing);
    await close(t);
  });
}
