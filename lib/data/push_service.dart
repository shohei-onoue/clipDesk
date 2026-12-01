import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/push/push_config.dart';
import '../core/push/push_platform.dart';
import 'services.dart';

/// 「受け取る」操作の結果。[message] は利用者向けの知らせ。
enum PushResult {
  registered('この端末に通知を届けます'),
  dismissed('通知の許可がまだです。受け取るときは、もう一度操作して、許可を選んでください'),
  denied('通知はオフです。受け取るには、端末の設定で許可してください'),
  failed('エラー：通知を設定できませんでした。通信を確認して、もう一度お試しください');

  const PushResult(this.message);
  final String message;
}

/// この端末で、通知を受け取れる状態か。
enum PushAvailability {
  /// 公開鍵が未設定。通知の機能そのものを出さない。
  hidden,

  /// iPhone・iPad で、ホーム画面に追加していない。
  needsHomeScreen,

  /// この端末・ブラウザは、通知に対応していない。
  unsupported,

  /// 「ログイン状態を維持する」がオフ。タブを閉じたあとも届かないように、登録しない。
  sessionOnly,

  /// 端末の設定で、通知を拒否している。
  denied,

  /// 受け取れる（許可していなければ、これから聞く）。
  ready,
}

/// この端末をプッシュ通知の宛先として登録・解除する。
/// 送る処理は、通知の記録が作られたときにサーバー（functions/）が行う。
class PushService {
  PushService(
      {PushPlatform? platform,
      String publicKey = webPushPublicKey,
      this.limit = const Duration(seconds: 3),
      this.registerLimit = const Duration(seconds: 15)})
      : platform = platform ?? createPushPlatform(),
        _publicKey = publicKey;

  /// テストで差し替える。
  static PushService instance = PushService();

  final PushPlatform platform;
  final String _publicKey;

  /// 解除の1つの処理を待つ長さ。超えたら、待たずに次へ進む。
  final Duration limit;

  /// 登録の1つの処理を待つ長さ。超えたら、失敗にする。
  final Duration registerLimit;

  /// 登録した宛先（ログアウトのときに消す）。
  String? _token;

  /// 解除するたびに増やす。解除より前に始まった登録は、保存しない。
  int _generation = 0;

  /// 終わっていない無効化。終わる前に登録すると、新しい宛先まで消えるおそれがある。
  Future<void>? _invalidating;

  PushAvailability get availability {
    if (_publicKey.isEmpty) return PushAvailability.hidden;
    if (platform.needsHomeScreen) return PushAvailability.needsHomeScreen;
    if (!platform.supported) return PushAvailability.unsupported;
    if (platform.sessionOnly) return PushAvailability.sessionOnly;
    if (platform.permission == 'denied') return PushAvailability.denied;
    return PushAvailability.ready;
  }

  /// まだ許可を聞いていないか。
  bool get canAsk =>
      availability == PushAvailability.ready &&
      platform.permission == 'default';

  /// この端末に、無効にする宛先がありうるか（許可したことがある）。
  bool get hasDevice =>
      _publicKey.isNotEmpty &&
      platform.supported &&
      platform.permission == 'granted';

  static String _offKey(String uid) => 'push.off.$uid';

  /// [uid] が、この端末の通知をオフにしたか。
  Future<bool> isOff(String uid) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_offKey(uid)) ?? false;
    } catch (e) {
      debugPrint('通知の設定を読めませんでした: $e');
      return false;
    }
  }

  Future<void> _setOff(String uid, bool off) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_offKey(uid), off);
    } catch (e) {
      debugPrint('通知の設定を保存できませんでした: $e');
    }
  }

  /// 許可を求めて登録する。利用者の操作（ボタン・スイッチ）の中で呼ぶ。
  Future<PushResult> enable(String uid) async {
    final String answer;
    try {
      // iPhone では、先に待つ処理を入れると、確認の画面が出ない。
      answer = await platform.requestPermission();
    } catch (e) {
      debugPrint('通知の許可を確認できませんでした: $e');
      return PushResult.failed;
    }
    if (answer == 'denied') return PushResult.denied;
    if (answer != 'granted') return PushResult.dismissed;
    await _setOff(uid, false);
    return await register(uid) ? PushResult.registered : PushResult.failed;
  }

  /// この端末の通知をオフにする。
  Future<void> disable(String uid) async {
    await _setOff(uid, true);
    await unregister();
  }

  /// ログイン後の画面を開いたときに、宛先を今の状態に合わせる。
  /// 受け取る端末は登録し直し、受け取らない端末は残っている宛先を無効にする。
  /// 何もしなかったときは null。
  Future<PushResult?> sync(String uid) async {
    final state = availability;
    if (state == PushAvailability.sessionOnly) {
      await invalidate();
      return null;
    }
    if (state != PushAvailability.ready || platform.permission != 'granted') {
      return null;
    }
    if (await isOff(uid)) {
      await invalidate();
      return null;
    }
    return await register(uid) ? PushResult.registered : PushResult.failed;
  }

  /// 許可されていれば、この端末の宛先を [uid] のものとして保存する。
  Future<bool> register(String uid) async {
    if (availability != PushAvailability.ready ||
        platform.permission != 'granted') {
      return false;
    }
    final generation = _generation;
    try {
      await _invalidating?.timeout(registerLimit);
      final token = await platform.token(_publicKey).timeout(registerLimit);
      if (token == null || generation != _generation) return false;
      // 保存の途中でログアウトしても消せるように、先に覚えておく。
      _token = token;
      await Services.repo.savePushToken(uid, token).timeout(registerLimit);
      return true;
    } catch (e) {
      debugPrint('通知の宛先を登録できませんでした: $e');
      return false;
    }
  }

  /// この端末に通知が届かないようにする。ログアウトの前（ログイン中）に呼ぶ。
  /// 失敗や時間切れでも例外にせず、ログアウトは止めない。
  Future<void> unregister() async {
    _generation++;
    if (!hasDevice) return;
    var token = _token;
    if (token == null) {
      try {
        token = await platform.token(_publicKey).timeout(limit);
      } catch (e) {
        debugPrint('通知の宛先を調べられませんでした: $e');
      }
    }
    // 記録の削除は、通信できないと終わらない。宛先の無効化は、それを待たずに始める。
    await Future.wait([
      if (token != null) _deleteRecord(token),
      invalidate(),
    ]);
  }

  Future<void> _deleteRecord(String token) async {
    try {
      await Services.repo.deletePushToken(token).timeout(limit);
    } catch (e) {
      debugPrint('通知の宛先を削除できませんでした: $e');
    }
  }

  /// この端末の宛先そのものを無効にする（記録には触れない）。
  Future<void> invalidate() {
    if (!hasDevice) return Future.value();
    _token = null;
    final running = () async {
      try {
        await platform.deleteToken();
      } catch (e) {
        debugPrint('通知の宛先を無効にできませんでした: $e');
      }
    }();
    final previous = _invalidating;
    final all =
        Future.wait([running, if (previous != null) previous]).then((_) {});
    _invalidating = all;
    all.whenComplete(() {
      if (identical(_invalidating, all)) _invalidating = null;
    });
    return running.timeout(limit, onTimeout: () {});
  }
}
