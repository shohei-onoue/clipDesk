import 'push_platform_io.dart'
    if (dart.library.js_interop) 'push_platform_web.dart' as platform;

/// タップされた通知が指すもの。
class PushTarget {
  const PushTarget(
      {required this.requestId,
      required this.recipientUid,
      this.notificationId = '',
      this.type = '',
      this.tappedAt});

  final String requestId;

  /// 通知の宛先のユーザー。ログイン中のユーザーと違うときは、開かない。
  final String recipientUid;
  final String notificationId;

  /// 通知の種類（[NotificationType] の名前）。
  final String type;

  /// タップされた時刻。分からないときは null。
  final DateTime? tappedAt;

  /// 依頼の画面を開けるか。取り消された依頼は削除済みで、開けない。
  bool get canOpenRequest => requestId.isNotEmpty && type != 'cancelled';
}

/// 端末の通知の機能。Web 版だけで使う。
abstract class PushPlatform {
  /// この端末・ブラウザで、プッシュ通知を受け取れるか。
  /// iPhone は、ホーム画面に追加したアプリから開いたときだけ true。
  bool get supported;

  /// iPhone・iPad で、ホーム画面に追加せずに開いているか（追加すると受け取れる）。
  bool get needsHomeScreen;

  /// ログインが、タブを閉じると終わる状態か（「ログイン状態を維持する」がオフ）。
  bool get sessionOnly;

  /// 通知の許可の状態：`default`（未回答）・`granted`（許可）・`denied`（拒否）。
  String get permission;

  /// 許可を求める。利用者の操作（ボタン）の中で呼ぶ。
  Future<String> requestPermission();

  /// この端末の宛先。
  Future<String?> token(String publicKey);

  /// この端末の宛先を無効にする。通信できないときも、端末側の受け取りは止める。
  Future<void> deleteToken();

  /// タップされた通知があれば返し、記録を消す（同じ通知は1回だけ返る）。
  Future<PushTarget?> takeOpened();

  /// アプリを開いたまま通知がタップされたら呼ぶ。
  void listenOpened(void Function() onOpened);
}

PushPlatform createPushPlatform() => platform.createPushPlatform();
