import 'package:clipdesk/data/invite_mailer.dart';
import 'package:clipdesk/data/request_repository.dart';
import 'package:clipdesk/data/services.dart';
import 'package:clipdesk/screens/staff_invite_screen.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// 本来はライブラリが作る例外を、テストで作る。
FirebaseFunctionsException _error(String code) =>
    // ignore: invalid_use_of_protected_member
    FirebaseFunctionsException(code: code, message: 'x');

void main() {
  late FakeFirebaseFirestore db;

  setUp(() {
    db = FakeFirebaseFirestore();
    Services.repo = RequestRepository(db: db);
    Services.uidOverride = 'boss';
  });

  tearDown(() {
    Services.uidOverride = null;
    InviteMailer.sendOverride = null;
  });

  test('送れなかった理由ごとに、次の操作を知らせる', () {
    String message(String code) => InviteMailer.errorMessage(_error(code));
    expect(message('unauthenticated'), contains('ログインし直して'));
    expect(message('permission-denied'), contains('責任者に確認'));
    expect(message('invalid-argument'), contains('入力を確認'));
    expect(message('failed-precondition'), contains('もう一度招待'));
    // 通信の失敗（Web では internal）と、そのほかの例外は同じ案内。
    expect(message('internal'), contains('通信を確認'));
    expect(InviteMailer.errorMessage(Exception('x')), contains('通信を確認'));
    for (final code in ['unauthenticated', 'internal']) {
      expect(message(code), startsWith('エラー：'));
    }
  });

  Future<void> sendFromScreen(WidgetTester t) async {
    await t.pumpWidget(const MaterialApp(home: StaffInviteScreen()));
    await t.enterText(find.byType(TextField), 'New@Example.com');
    await t.tap(find.text('招待メールを送る', findRichText: true));
    await t.pumpAndSettle();
  }

  testWidgets('招待を保存してから、メールを送る', (t) async {
    final sent = <String>[];
    InviteMailer.sendOverride = (email) async {
      expect(
          (await db.collection('invites').doc('new@example.com').get()).exists,
          isTrue);
      sent.add(email);
    };
    await sendFromScreen(t);
    expect(sent, ['New@Example.com']);
    expect(
        find.textContaining('招待メールを送りました', findRichText: true), findsOneWidget);
  });

  testWidgets('送れないときは、エラーの文を出して画面に残る', (t) async {
    InviteMailer.sendOverride = (_) async => throw _error('internal');
    await sendFromScreen(t);
    expect(find.textContaining('招待メールを送れませんでした', findRichText: true),
        findsOneWidget);
    expect(find.byType(StaffInviteScreen), findsOneWidget);
  });
}
