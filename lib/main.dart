import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsBinding, SemanticsHandle;
import 'package:flutter_localizations/flutter_localizations.dart';

import 'core/app_settings.dart';
import 'core/boot.dart';
import 'core/boot_loading.dart';
import 'core/desktop.dart';
import 'core/web_platform.dart';
import 'data/push_open.dart';
import 'data/push_service.dart';
import 'screens/brief_confirm_screen.dart';
import 'screens/chat_screen.dart';
import 'screens/delivery_library_screen.dart';
import 'screens/notifications_screen.dart';
import 'screens/request_detail_screen.dart';
import 'screens/staff_invite_screen.dart';
import 'screens/requester_home_screen.dart';
import 'screens/menu_screen.dart';
import 'screens/register_screen.dart';
import 'screens/staff_admin_screen.dart';
import 'screens/login_screen.dart';
import 'screens/settings_screen.dart';
import 'widgets/desktop_shell.dart';
import 'widgets/require_login.dart';

/// Web でも、VoiceOver・TalkBack・ブラウザの読み上げ機能が画面の文字を読めるよう、
/// アクセシビリティ情報（セマンティクス）をオンにする。
/// ただし、iPhone・iPad のブラウザと、メール・パスワードの入力欄があるログイン・登録画面では
/// オンにしない。オンのままだと、iPhone Safari で入力欄をタップしてもキーボードが出ないことがあり、
/// 1文字入力するたびに入力欄が作り直されて、キーボードが英字からかなへ戻ることもある。
/// オフでも、VoiceOver の利用者は、画面の読み上げを有効にする操作（Flutter の標準）でオンにできる。
class _SemanticsSwitch extends NavigatorObserver {
  SemanticsHandle? _handle;

  void _sync(Route<dynamic>? route) {
    final name = route?.settings.name;
    if (name == null) return; // ダイアログなどは、直前の状態のまま。
    final off = isIOSWeb || name == '/' || name == '/register';
    if (off) {
      _handle?.dispose();
      _handle = null;
    } else {
      _handle ??= SemanticsBinding.instance.ensureSemantics();
    }
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _sync(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _sync(previousRoute);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _sync(newRoute);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 設定は端末から一瞬で読める。最初の画面から配色・文字の大きさを合わせるため、先に読む。
  await AppSettings.instance.load();
  // 起動したら、必ずオープニングを出す。ログイン状態が残っていれば、タップでホームへ進む。
  // ただしデバッグ実行（ポート 5001／5002）だけは、テスト用アカウントで自動ログインする。
  // プッシュ通知をタップして開いたかも、最初の画面を決める前に調べる（端末のキャッシュを読むだけで
  // Firebase は使わない）。順に待つと遅いので、Firebase の準備と同時に進める。読めないときも画面は出す。
  await Future.wait([Boot.run(), PushOpen.loadForStartup()]);
  runApp(const ClipDeskApp());
}

final _semanticsSwitch = _SemanticsSwitch();
final _desktopNav = DesktopNav();

class ClipDeskApp extends StatefulWidget {
  const ClipDeskApp({super.key});

  @override
  State<ClipDeskApp> createState() => _ClipDeskAppState();
}

class _ClipDeskAppState extends State<ClipDeskApp> with WidgetsBindingObserver {
  /// 招待リンクなら登録、デバッグの自動ログイン済みならメイン、それ以外はオープニングから始める。
  /// 通知のタップで開き、宛先の人がログイン済みなら、オープニングを飛ばしてメイン（その上に依頼）。
  final String _initialRoute =
      Boot.takeInitialRoute() ?? (PushOpen.canOpen ? '/menu' : '/');

  @override
  void initState() {
    super.initState();
    AppSettings.instance.addListener(_onSettings);
    WidgetsBinding.instance.addObserver(this);
    PushService.instance.platform.listenOpened(PushOpen.receive);
    // オープニングは、動画の準備ができてから読み込み中の画面を消す（login_screen.dart）。
    // ほかの画面から始まるときは、最初の画面を描いたら消す。
    if (_initialRoute != '/') BootLoading.hideAfterFrame();
  }

  /// 通知をタップしてアプリに戻ってきたときも、依頼の画面を開く。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) PushOpen.receive();
  }

  @override
  void dispose() {
    AppSettings.instance.removeListener(_onSettings);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// 設定（文字の大きさ・色の組み合わせ・ふりがな）が変わったら、画面全体を作り直す。
  /// 色は const ではなく、const のウィジェットや State に残った値もあるため、全部を再構築する。
  void _onSettings() {
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      void mark(Element e) {
        e.markNeedsBuild();
        e.visitChildren(mark);
      }

      WidgetsBinding.instance.rootElement?.visitChildren(mark);
    });
  }

  @override
  Widget build(BuildContext context) {
    // ログインが必要な画面。ログインしていなければ、オープニングへ戻す。
    WidgetBuilder signedIn(Widget Function() screen) =>
        (_) => RequireLogin(child: screen());
    final routes = <String, WidgetBuilder>{
      // ログイン画面の入力欄は、アプリの文字サイズ設定にかかわらず標準で表示する。
      '/': (_) => MediaQuery.withNoTextScaling(child: const LoginScreen()),
      '/register': (_) => const RegisterScreen(),
      '/staff': signedIn(() => const StaffAdminScreen()),
      '/staff/invite': signedIn(() => const StaffInviteScreen()),
      '/menu': signedIn(() => const MenuScreen()),
      '/home': signedIn(() => const RequesterHomeScreen()),
      '/chat': signedIn(() => const ChatScreen()),
      '/brief': signedIn(() => const BriefConfirmScreen()),
      '/notifications': signedIn(() => const NotificationsScreen()),
      '/library': signedIn(() => const DeliveryLibraryScreen()),
      '/settings': signedIn(() => const SettingsScreen()),
    };
    return MaterialApp(
      title: 'Clip Desk',
      navigatorKey: PushOpen.navigatorKey,
      debugShowCheckedModeBanner: false,
      // ログイン以外の文字の大きさ。「小」は1倍、「中」は1.5倍、「大」は2倍。
      // 窓が広いパソコンでは、サインイン後の画面にサイドバーを付ける（DesktopShell）。
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(AppSettings.instance.textSize.scale)),
        child: DesktopShell(child: child ?? const SizedBox.shrink()),
      ),
      theme: ThemeData(useMaterial3: true),
      // 日付選択（カレンダー）などの標準部品を日本語にする。
      locale: const Locale('ja'),
      supportedLocales: const [Locale('ja')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      initialRoute: _initialRoute,
      navigatorObservers: [_semanticsSwitch, _desktopNav],
      routes: routes,
      // 開いたアドレス（#/menu など）にかかわらず、決めた最初の画面を1枚だけ出す。
      // 通常はオープニング。招待メールのリンクは登録フォーム、デバッグの自動ログインはメイン。
      onGenerateInitialRoutes: (_) => [
        MaterialPageRoute<void>(
          settings: RouteSettings(name: _initialRoute),
          builder: routes[_initialRoute]!,
        ),
      ],
      onGenerateRoute: (settings) {
        if (settings.name == '/request' && settings.arguments is String) {
          return MaterialPageRoute<void>(
            settings: settings,
            builder: (_) => RequireLogin(
                child: RequestDetailScreen(
                    requestId: settings.arguments as String)),
          );
        }
        return null;
      },
    );
  }
}
