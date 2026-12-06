import 'dart:math' as math;

import 'package:flutter/material.dart';

/// パソコン向けレイアウトの基準値（Figma「パソコンUI」）。
/// 窓の幅が [breakpoint] 以上のとき、左にサイドバー、上にトップバーのある画面に切り替わる。
/// スマホ・タブレットの縦向きなど、狭い画面は従来のままです。
class DesktopLayout {
  DesktopLayout._();

  /// この幅以上でパソコン向けの画面にする。
  static const double breakpoint = 1024;

  /// サイドバー（スマホのドロワーと下部バーを常設にしたもの）。
  static const double sidebarWidth = 260;

  /// トップバー（スマホの AppHeader を広げたもの）。
  static const double topBarHeight = 72;

  /// 本文の左右の余白。
  static const double pagePadding = 32;

  /// 本文の最大幅（サイドバーを除く）。
  static const double contentMaxWidth = 1180;

  /// 1列で読む画面（チャット・設定・詳細など）の本文の幅。
  static const double columnMaxWidth = 760;
}

/// パソコン向けの枠（サイドバー・トップバー）の中にいることを示す。
/// [DesktopScope.of] が true のとき、AppHeader はトップバーの形になり、下部バーは出さない。
class DesktopScope extends InheritedWidget {
  const DesktopScope({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DesktopScope>() != null;

  @override
  bool updateShouldNotify(DesktopScope oldWidget) => false;
}

/// 今開いている画面（ルート名）を知らせる。サイドバーの現在地の表示と、枠を出す画面の判定に使う。
class DesktopNav extends NavigatorObserver {
  static final ValueNotifier<String?> route = ValueNotifier<String?>(null);

  /// サイドバーとトップバーを出す画面。ログイン・登録は含めない。
  static const shellRoutes = {
    '/menu',
    '/home',
    '/chat',
    '/brief',
    '/notifications',
    '/library',
    '/settings',
    '/staff',
    '/staff/invite',
    '/request',
  };

  /// ルート名から、サイドバーで選択中にする項目の移動先を決める。
  static String? sidebarTarget(String? name) => switch (name) {
        '/chat' || '/brief' => '/chat',
        '/home' || '/request' => '/home',
        '/notifications' => '/notifications',
        '/library' => '/library',
        '/staff' || '/staff/invite' => '/staff',
        '/settings' => '/settings',
        _ => null,
      };

  void _set(Route<dynamic>? r) {
    final name = r?.settings.name;
    // ダイアログなど名前のないルートは、直前の状態のまま。
    if (name == null) return;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => route.value = name)
      ..ensureVisualUpdate();
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _set(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _set(previousRoute);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _set(newRoute);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _set(previousRoute);
}

/// 本文を中央の1列にそろえる。パソコン向けの枠の中だけで効き、スマホでは何もしない。
/// 中の部品には、狭めた幅を MediaQuery で伝える（幅の割合で大きさを決める部品が広がりすぎないように）。
class DesktopBody extends StatelessWidget {
  const DesktopBody(
      {super.key,
      required this.child,
      this.maxWidth = DesktopLayout.columnMaxWidth});

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    if (!DesktopScope.of(context)) return child;
    return LayoutBuilder(
      builder: (context, box) {
        final w = math.min(box.maxWidth, maxWidth);
        final media = MediaQuery.of(context);
        return Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            width: w,
            height: box.hasBoundedHeight ? box.maxHeight : null,
            child: MediaQuery(
              data: media.copyWith(size: Size(w, media.size.height)),
              child: child,
            ),
          ),
        );
      },
    );
  }
}
