import 'package:clipdesk/data/request_repository.dart';
import 'package:clipdesk/data/services.dart';
import 'package:clipdesk/data/storage_service.dart';
import 'package:clipdesk/screens/staff_admin_screen.dart';
import 'package:clipdesk/widgets/role_chip.dart';
import 'package:clipdesk/widgets/ruby_text.dart' as ruby;
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late FakeFirebaseFirestore db;

  setUp(() async {
    db = FakeFirebaseFirestore();
    Services.repo = RequestRepository(db: db, storage: StorageService());
    Services.uidOverride = 'u1';
    for (final u in [('u1', '依頼 太郎', true), ('e1', '編集 花子', false)]) {
      await db
          .collection('roles')
          .doc(u.$1)
          .set({'role': 'staff', 'manager': u.$3});
      await db
          .collection('users')
          .doc(u.$1)
          .set({'name': u.$2, 'email': '${u.$1}@example.com'});
      await db.collection('staffDirectory').doc(u.$1).set({'name': u.$2});
    }
  });

  tearDown(() {
    Services.uidOverride = null;
    Services.displayNameOverride = null;
  });

  Finder label(String text) =>
      find.byWidgetPredicate((w) => w is ruby.Text && w.data == text,
          description: text);

  Future<void> open(WidgetTester t, String name) async {
    await t.pumpWidget(const MaterialApp(home: StaffAdminScreen()));
    await t.pumpAndSettle();
    await t.drag(label(name), const Offset(-300, 0));
    await t.pumpAndSettle();
  }

  /// 開いたカードの「削除」ボタン（閉じたカードのボタンは、押せないので除く）。
  Finder delete() => label('削除').hitTestable();

  Future<bool> exists(String uid) async =>
      (await db.collection('users').doc(uid).get()).exists &&
      (await db.collection('roles').doc(uid).get()).exists;

  testWidgets('権限がないカードにもグレーのバッジを出し、削除ボタンの高さをそろえる', (t) async {
    final handle = t.ensureSemantics();
    await open(t, '編集 花子');
    final chips = t.widgetList<RoleChip>(find.byType(RoleChip)).toList();
    // 一覧は本人（権限あり）が先頭。
    expect([for (final c in chips) c.selected], [true, false]);
    // 本人のカード（編集）と、権限がないカード（削除）のボタンは同じ高さ。
    expect(t.getSize(find.byKey(const ValueKey('削除'))).height,
        t.getSize(find.byKey(const ValueKey('編集'))).height);
    expect(find.bySemanticsLabel(RegExp('管理者権限 なし')), findsOneWidget);
    handle.dispose();
  });

  testWidgets('ほかのスタッフのカードには、編集ボタンがない', (t) async {
    await open(t, '編集 花子');
    expect(label('編集').hitTestable(), findsNothing);
    expect(delete(), findsOneWidget);
  });

  testWidgets('自分のカードは編集できて、削除ボタンがない', (t) async {
    await open(t, '依頼 太郎');
    expect(delete(), findsNothing);
    await t.tap(label('編集').hitTestable());
    await t.pumpAndSettle();
    expect(label('スタッフ情報を編集'), findsOneWidget);
    expect(label('パスワードの変更（変えない場合は空欄）'), findsOneWidget);
  });

  testWidgets('管理者権限がないスタッフは、一覧を見られて、自分の編集だけできる（招待・削除は出ない）', (t) async {
    Services.uidOverride = 'e1';
    await t.pumpWidget(const MaterialApp(home: StaffAdminScreen()));
    await t.pumpAndSettle();
    expect(label('依頼 太郎'), findsOneWidget);
    expect(label('編集 花子'), findsOneWidget);
    expect(find.byTooltip('スタッフを招待'), findsNothing);
    // ほかの人のカードは、スワイプしても削除ボタンが出ない。
    await t.drag(label('依頼 太郎'), const Offset(-300, 0));
    await t.pumpAndSettle();
    expect(delete(), findsNothing);
    // 自分のカードは、編集できる。
    await t.drag(label('編集 花子'), const Offset(-300, 0));
    await t.pumpAndSettle();
    await t.tap(label('編集').hitTestable());
    await t.pumpAndSettle();
    expect(label('スタッフ情報を編集'), findsOneWidget);
  });

  testWidgets('権限のない（承認前の）アカウントには、一覧を出さない', (t) async {
    Services.uidOverride = 'x1';
    await t.pumpWidget(const MaterialApp(home: StaffAdminScreen()));
    await t.pumpAndSettle();
    expect(label('依頼 太郎'), findsNothing);
    expect(find.text('この画面は登録済みのスタッフだけが使えます'), findsOneWidget);
  });

  testWidgets('削除は5秒の長押し。途中で離すと削除せず、案内を出す', (t) async {
    await open(t, '編集 花子');
    final g = await t.startGesture(t.getCenter(delete()));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('このまま押し続けると'), findsOneWidget);
    await g.up();
    await t.pump(const Duration(seconds: 6));
    expect(await exists('e1'), isTrue);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.textContaining('長押しするとスタッフ情報を削除します'), findsOneWidget);
  });

  testWidgets('押したまま指を動かすと、削除しない', (t) async {
    await open(t, '編集 花子');
    final g = await t.startGesture(t.getCenter(delete()));
    await t.pump(const Duration(seconds: 2));
    await g.moveBy(const Offset(0, -60));
    await t.pump(const Duration(seconds: 6));
    await g.up();
    await t.pumpAndSettle();
    expect(find.textContaining('このまま押し続けると'), findsNothing);
    expect(await exists('e1'), isTrue);
  });

  testWidgets('5秒押し続けると削除する', (t) async {
    await open(t, '編集 花子');
    // 文字の外側（ボタンの余白）を押しても反応する。
    final button = find.byKey(const ValueKey('削除')).hitTestable();
    final g = await t
        .startGesture(t.getRect(button).bottomCenter - const Offset(0, 4));
    await t.pump();
    await t.pump(const Duration(milliseconds: 4900));
    expect(await exists('e1'), isTrue);
    await t.pump(const Duration(milliseconds: 200));
    await g.up();
    await t.pumpAndSettle();
    expect((await db.collection('users').doc('e1').get()).exists, isFalse);
    expect((await db.collection('roles').doc('e1').get()).exists, isFalse);
    expect(label('編集 花子'), findsNothing);
    expect(label('スタッフ情報を削除しました'), findsOneWidget);
  });

  testWidgets('マウスの右ボタンを押し続けても、削除しない', (t) async {
    await open(t, '編集 花子');
    final g = await t.startGesture(t.getCenter(delete()),
        kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await t.pump(const Duration(seconds: 6));
    expect(find.textContaining('このまま押し続けると'), findsNothing);
    await g.up();
    await t.pumpAndSettle();
    expect(await exists('e1'), isTrue);
  });

  testWidgets('押している途中で別のボタンを押すと、削除しない', (t) async {
    await open(t, '編集 花子');
    final g = await t.startGesture(t.getCenter(delete()),
        pointer: 7, kind: PointerDeviceKind.mouse);
    await t.pump(const Duration(seconds: 2));
    await g.updateWithCustomEvent(PointerMoveEvent(
        pointer: 7,
        kind: PointerDeviceKind.mouse,
        position: t.getCenter(delete()),
        buttons: kPrimaryButton | kSecondaryMouseButton));
    await t.pump(const Duration(seconds: 6));
    await g.up();
    await t.pumpAndSettle();
    expect(await exists('e1'), isTrue);
  });

  testWidgets('押している間に別の指で別のカードを動かすと、削除しない', (t) async {
    await open(t, '編集 花子');
    final first = await t.startGesture(t.getCenter(delete()));
    await t.pump(const Duration(seconds: 2));
    await t.drag(label('依頼 太郎'), const Offset(-300, 0), pointer: 99);
    await t.pump(const Duration(seconds: 6));
    expect(find.textContaining('このまま押し続けると'), findsNothing);
    await first.up();
    await t.pumpAndSettle();
    expect(await exists('e1'), isTrue);
    // やめたあとも、もう一度長押しすれば削除できる。
    await t.drag(label('編集 花子'), const Offset(-300, 0));
    await t.pumpAndSettle();
    final g = await t.startGesture(t.getCenter(delete()));
    await t.pump();
    await t.pump(const Duration(milliseconds: 5100));
    await g.up();
    await t.pumpAndSettle();
    expect(await exists('e1'), isFalse);
  });

  testWidgets('画面読み上げ機能では、カードを開かずに、確認してから削除できる', (t) async {
    final handle = t.ensureSemantics();
    await t.pumpWidget(const MaterialApp(home: StaffAdminScreen()));
    await t.pumpAndSettle();
    final action = find.semantics.byLabel('編集 花子 の情報を削除（確認してから実行します）');
    expect(action, findsOne);
    // 自分の分はない。
    expect(find.semantics.byLabel(RegExp('依頼 太郎 の情報を削除')), findsNothing);

    t.semantics.tap(action);
    await t.pumpAndSettle();
    expect(label('スタッフ情報を削除します'), findsOneWidget);
    await t.tap(label('キャンセル'));
    await t.pumpAndSettle();
    expect(await exists('e1'), isTrue);

    t.semantics.tap(action);
    await t.pumpAndSettle();
    await t.tap(label('削除する'));
    await t.pumpAndSettle();
    expect(await exists('e1'), isFalse);
    handle.dispose();
  });

  testWidgets('長押しのボタンの上に、読み上げ用の押す操作を重ねない', (t) async {
    // Web では、押す操作を持つ読み上げ用の要素があると、短い押下がそこへ届く。
    final handle = t.ensureSemantics();
    await open(t, '編集 花子');
    final center = t.getCenter(delete()) * t.view.devicePixelRatio;
    final covering = <String>[];
    void visit(SemanticsNode node, Matrix4 parent) {
      final m = parent.clone();
      if (node.transform != null) m.multiply(node.transform!);
      final rect = MatrixUtils.transformRect(m, node.rect);
      if (node.getSemanticsData().hasAction(SemanticsAction.tap) &&
          rect.contains(center)) {
        covering.add(node.label);
      }
      node.visitChildren((c) {
        visit(c, m);
        return true;
      });
    }

    visit(
        t.binding.renderViews.single.owner!.semanticsOwner!.rootSemanticsNode!,
        Matrix4.identity());
    expect(covering, isEmpty);
    handle.dispose();
  });

  testWidgets('自分の名前を直すと、認証側の名前も同じにする', (t) async {
    final names = <String>[];
    Services.displayNameOverride = (name) async => names.add(name);
    await open(t, '依頼 太郎');
    await t.tap(label('編集').hitTestable());
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).at(0), '新しい');
    await t.enterText(find.byType(TextField).at(1), '名前');
    await t.ensureVisible(label('保存する'));
    await t.tap(label('保存する'));
    await t.pumpAndSettle();
    expect(names, ['新しい 名前']);
    expect((await db.collection('users').doc('u1').get()).data()!['name'],
        '新しい 名前');
  });

  testWidgets('認証側の名前を変えられないときは、保存せずに知らせる', (t) async {
    Services.displayNameOverride = (_) async =>
        throw FirebaseAuthException(code: 'network-request-failed');
    await open(t, '依頼 太郎');
    await t.tap(label('編集').hitTestable());
    await t.pumpAndSettle();
    await t.ensureVisible(label('保存する'));
    await t.tap(label('保存する'));
    await t.pumpAndSettle();
    expect(
        find.textContaining('名前を保存できませんでした', findRichText: true), findsWidgets);
    expect(label('スタッフ情報を編集'), findsOneWidget);
    expect((await db.collection('users').doc('u1').get()).data()!['name'],
        '依頼 太郎');
  });
}
