import 'package:clipdesk/core/app_settings.dart';
import 'package:clipdesk/core/boot.dart';
import 'package:clipdesk/core/boot_loading.dart';
import 'package:clipdesk/data/services.dart';
import 'package:clipdesk/main.dart';
import 'package:clipdesk/screens/login_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('PCでは動画の準備を待たず左側にログインフォームを表示する', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final previousHideOverride = BootLoading.hideOverride;
    final previousUid = Services.uidOverride;
    var loadingHidden = false;
    BootLoading.hideOverride = () => loadingHidden = true;
    Services.uidOverride = 'signed-in-user';
    addTearDown(() {
      BootLoading.hideOverride = previousHideOverride;
      Services.uidOverride = previousUid;
    });

    await tester.pumpWidget(MaterialApp(
      home: const LoginScreen(),
      routes: {'/menu': (_) => const Scaffold(body: Text('ホーム'))},
    ));
    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(2));
    expect(find.text('Clip Desk'), findsOneWidget);
    expect(tester.getTopLeft(fields.first).dx, closeTo(237.5, 1));
    expect(tester.getSize(fields.first), const Size(400, 56));
    expect(tester.getTopLeft(fields.first).dy, closeTo(450, 4));
    expect(find.text('SKIP'), findsNothing);
    expect(find.text('REPLAY'), findsNothing);
    expect(loadingHidden, isTrue);

    tester.view.physicalSize = const Size(1024, 360);
    await tester.pumpAndSettle();
    final continueButton = find.text('ログイン済みのアカウントで続ける');
    await tester.ensureVisible(continueButton);
    await tester.tap(continueButton);
    await tester.pumpAndSettle();
    expect(find.text('ホーム'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ログイン入力欄は文字サイズを大に設定しても標準で表示する', (tester) async {
    final settings = AppSettings.instance;
    final previousBootState = Boot.state.value;
    addTearDown(() {
      Boot.state.value = previousBootState;
      settings.resetForTest();
    });
    await tester.runAsync(() => settings.setTextSize(TextSizeLevel.large));
    Boot.state.value = BootState.ready;

    await tester.pumpWidget(const ClipDeskApp());
    await tester.pump();

    final skip = find.text('SKIP');
    expect(skip, findsOneWidget);
    expect(find.text('REPLAY'), findsOneWidget);
    expect(MediaQuery.textScalerOf(tester.element(skip)).scale(16), 16);
    await tester.tap(skip);
    await tester.pumpAndSettle();

    final fields = find.byType(EditableText);
    expect(fields, findsNWidgets(2));
    for (final field in tester.elementList(fields)) {
      expect(MediaQuery.textScalerOf(field).scale(16), 16);
    }

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
