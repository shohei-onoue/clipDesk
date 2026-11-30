import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'app_update_io.dart' if (dart.library.js_interop) 'app_update_web.dart'
    as platform;

/// Web版で、公開中の版が、いま動いている版より新しいかを調べる。
/// 番号（日時）は、公開するときに scripts/deploy_web.sh が、アプリと version.json の両方に入れる。
class AppUpdate {
  AppUpdate._();

  /// 番号なしでビルドしたとき（デバッグ実行・アプリ版）は空で、確認しない。
  static const String _builtNumber = String.fromEnvironment('BUILD_NUMBER');

  @visibleForTesting
  static String? buildNumberOverride;

  @visibleForTesting
  static Future<String?> Function()? fetchOverride;

  @visibleForTesting
  static VoidCallback? reloadOverride;

  /// いま動いている版の番号。
  static String get buildNumber => buildNumberOverride ?? _builtNumber;

  /// 新しい版が公開されているか。一度 true になったら、読み込み直すまで変わらない。
  static final ValueNotifier<bool> available = ValueNotifier<bool>(false);

  /// 公開中の番号を読み、いまの番号より大きければ [available] を true にする。
  /// 読めないとき（通信の失敗など）は何もしない。
  static Future<void> check() async {
    final current = int.tryParse(buildNumber);
    if (current == null || available.value) return;
    try {
      final body = await (fetchOverride ?? platform.fetchVersionJson)();
      if (body == null) return;
      final json = jsonDecode(body);
      if (json is! Map) return;
      final published = int.tryParse('${json['build_number']}');
      if (published != null && published > current) available.value = true;
    } catch (e) {
      debugPrint('新しい版を確認できませんでした: $e');
    }
  }

  /// 読み込み直して、公開中の版にする。
  static void reload() => (reloadOverride ?? platform.reloadApp)();
}
