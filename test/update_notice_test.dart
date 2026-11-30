import 'package:clipdesk/core/app_settings.dart';
import 'package:clipdesk/core/app_update.dart';
import 'package:clipdesk/widgets/ruby_text.dart' as ruby;
import 'package:clipdesk/widgets/update_notice.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  var published = '200';

  setUp(() {
    // 文字の大きさの保存先（端末）を、テスト用の空のものにする。
    SharedPreferences.setMockInitialValues({});
    published = '200';
    AppUpdate.available.value = false;
    AppUpdate.buildNumberOverride = '100';
    AppUpdate.fetchOverride = () async => '{"build_number":"$published"}';
  });

  tearDown(() {
    AppUpdate.available.value = false;
    AppUpdate.buildNumberOverride = null;
    AppUpdate.fetchOverride = null;
    AppUpdate.reloadOverride = null;
  });

  Finder label(String text) =>
      find.byWidgetPredicate((w) => w is ruby.Text && w.data == text,
          description: text);

  Future<void> open(WidgetTester t, {double scale = 1}) async {
    await t.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!),
      home: const Scaffold(body: Column(children: [UpdateNotice()])),
    ));
    await t.pumpAndSettle();
  }

  testWidgets('公開中の版が新しいと「更新」を出し、タップで読み込み直す', (t) async {
    var reloaded = 0;
    AppUpdate.reloadOverride = () => reloaded++;
    await open(t);
    expect(label('新しいバージョンがあります'), findsOneWidget);
    await t.tap(label('更新'));
    expect(reloaded, 1);
  });

  testWidgets('同じ版・古い版が公開中なら出さない', (t) async {
    for (final n in ['100', '1']) {
      published = n;
      await open(t);
      expect(label('更新'), findsNothing);
    }
  });

  testWidgets('アプリに戻ってきたときに確認し直す', (t) async {
    published = '100';
    await open(t);
    expect(label('更新'), findsNothing);
    published = '200';
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await t.pumpAndSettle();
    expect(label('更新'), findsOneWidget);
  });

  testWidgets('番号のない版では確認しない。読めないときは出さない', (t) async {
    AppUpdate.buildNumberOverride = '';
    await open(t);
    expect(label('更新'), findsNothing);

    AppUpdate.buildNumberOverride = '100';
    AppUpdate.fetchOverride = () async => throw Exception('offline');
    await AppUpdate.check();
    expect(AppUpdate.available.value, isFalse);
    AppUpdate.fetchOverride = () async => '<!DOCTYPE html>';
    await AppUpdate.check();
    expect(AppUpdate.available.value, isFalse);
  });

  testWidgets('文字が大きい狭い画面でも、はみ出さない', (t) async {
    t.view.physicalSize = const Size(320, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await AppSettings.instance.setTextSize(TextSizeLevel.large);
    addTearDown(() => AppSettings.instance.setTextSize(TextSizeLevel.small));
    await open(t, scale: TextSizeLevel.large.scale);
    expect(label('更新'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
