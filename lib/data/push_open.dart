import 'package:flutter/material.dart';

import '../core/push/push_platform.dart';
import 'push_service.dart';
import 'services.dart';

/// タップされたプッシュ通知の依頼の画面を開く。
/// ログイン済みなら、オープニングを飛ばして開く。ログインしていなければ、ログインしたあとに開く。
/// 宛先の人がログイン中のときだけ開き、時間がたったタップは捨てる。
class PushOpen {
  PushOpen._();

  static final GlobalKey<NavigatorState> navigatorKey =
      GlobalKey<NavigatorState>();

  /// タップからこの時間がたった通知は開かない（あとから画面が移らないように）。
  static const lifetime = Duration(minutes: 10);

  /// テスト用：現在の時刻を差し替える。
  @visibleForTesting
  static DateTime Function() now = DateTime.now;

  static PushTarget? _pending;
  static DateTime? _tappedAt;
  static Future<void>? _loading;

  /// まだ開いていない通知があるか（期限切れは含まない）。
  static bool get hasPending {
    final since = _tappedAt;
    if (_pending != null &&
        since != null &&
        now().difference(since) > lifetime) {
      clear();
    }
    return _pending != null;
  }

  /// ログイン中の人が、いま開ける通知があるか。
  static bool get canOpen =>
      hasPending &&
      Services.isSignedIn &&
      _pending!.recipientUid == Services.uid;

  /// 開いていない通知を捨てる（ログアウトのとき）。
  static void clear() {
    _pending = null;
    _tappedAt = null;
  }

  /// タップされた通知を読み込む。読み込み中に呼ばれたら、同じ読み込みを待つ。
  static Future<void> load() =>
      _loading ??= _read().whenComplete(() => _loading = null);

  /// 起動のときの読み込み。時間がかかるときは、待たずに画面を出し、読めたら開く。
  static Future<void> loadForStartup(
      {Duration limit = const Duration(seconds: 2)}) {
    final loading = load();
    return loading.timeout(limit, onTimeout: () {
      loading.then((_) => openPending());
    });
  }

  static Future<void> _read() async {
    try {
      final target = await PushService.instance.platform.takeOpened();
      if (target != null) {
        _pending = target;
        _tappedAt = target.tappedAt ?? now();
      }
    } catch (e) {
      debugPrint('タップされた通知を読めませんでした: $e');
    }
  }

  /// アプリを開いたまま（または戻ってきて）通知がタップされたとき。
  static Future<void> receive() async {
    await load();
    openPending();
  }

  /// 開いていない通知があり、宛先の人がログイン中なら、依頼の画面へ進む。
  static void openPending() {
    final navigator = navigatorKey.currentState;
    if (navigator == null || !hasPending || !Services.isSignedIn) return;
    String? current;
    navigator.popUntil((route) {
      current = route.settings.name;
      return true; // 画面は閉じない。いまの画面の名前を調べるだけ。
    });
    // 招待の登録中は、移らない。
    if (current == '/register') return;
    final target = _pending!;
    final uid = Services.uid;
    clear();
    // ほかの人宛ての通知は、開かずに捨てる（同じ端末で人が替わったとき）。
    if (uid == null || target.recipientUid != uid) return;
    // オープニング・ログインの画面からは、ホームを下に置いて開く（戻るとホーム）。
    if (current == '/') {
      navigator.pushNamedAndRemoveUntil('/menu', (_) => false);
    }
    if (target.notificationId.isNotEmpty) {
      // 通知の内容の画面へ移ると、既読にする。
      Services.repo
          .markNotificationRead(uid, target.notificationId)
          .catchError((Object e) => debugPrint('通知を既読にできませんでした: $e'));
    }
    if (target.canOpenRequest) {
      navigator.pushNamed('/request', arguments: target.requestId);
    }
  }

  @visibleForTesting
  static void reset() {
    clear();
    _loading = null;
    now = DateTime.now;
  }
}
