import 'package:flutter/widgets.dart';

import 'boot_loading_io.dart'
    if (dart.library.js_interop) 'boot_loading_web.dart' as platform;

/// Web版の読み込み中の画面（web/index.html のオープニング動画と「ローディング中」）。
/// アプリの最初の画面を見せられるようになったら消す。アプリ版では何もしない。
class BootLoading {
  BootLoading._();

  @visibleForTesting
  static VoidCallback? hideOverride;

  /// 次の画面を描き終えてから消す。何回呼んでもよい。
  static void hideAfterFrame() {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => (hideOverride ?? platform.hideLoading)())
      ..ensureVisualUpdate();
  }
}
