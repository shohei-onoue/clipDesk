import 'package:firebase_auth/firebase_auth.dart';

import 'request_repository.dart';

/// 画面から使う共有の保存層。テストでは [repo] を差し替える。
class Services {
  Services._();

  static RequestRepository? _repo;
  // 概要・名簿の移行と担当引き継ぎ関数の公開後に有効化する。
  static const migratedBackend = bool.fromEnvironment('CLIPDESK_MIGRATED_BACKEND');

  static RequestRepository get repo =>
      _repo ??= RequestRepository(useRequestSummaries: migratedBackend);
  static set repo(RequestRepository v) => _repo = v;

  /// テスト用：ログイン中のユーザーIDを差し替える（Firebase なしで画面を開くため）。
  static String? uidOverride;

  static String? get uid =>
      uidOverride ?? FirebaseAuth.instance.currentUser?.uid;

  /// ログインしているか（端末に残っているログインを含む）。認証の準備ができていないときは false。
  static bool get isSignedIn {
    try {
      return uid != null;
    } catch (_) {
      return false;
    }
  }

  /// テスト用：ログアウトを差し替える。
  static Future<void> Function()? signOutOverride;

  /// 認証（Firebase Authentication）からログアウトする。
  static Future<void> signOut() =>
      signOutOverride?.call() ?? FirebaseAuth.instance.signOut();

  /// テスト用：認証の表示名の変更を差し替える。
  static Future<void> Function(String name)? displayNameOverride;

  /// ログイン中のユーザーの、認証（Firebase Authentication）側の表示名を変える。
  static Future<void> updateDisplayName(String name) async {
    final override = displayNameOverride;
    if (override != null) return override(name);
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) throw FirebaseAuthException(code: 'no-current-user');
    await user.updateDisplayName(name);
  }
}
