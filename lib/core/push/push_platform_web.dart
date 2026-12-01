import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:web/web.dart' as web;

import '../web_platform.dart';
import 'push_platform.dart';

PushPlatform createPushPlatform() => _WebPush();

/// タップされた通知の置き場所。web/firebase-messaging-sw.js と同じ名前にする。
const _cacheName = 'clipdesk-push';
const _openedKey = '/__opened_notification';

/// Firebase の部品が、通知用の Service Worker を登録する範囲。
const _pushScope = '/firebase-cloud-messaging-push-scope';

/// Firebase Authentication が、ログイン中のユーザーを保存する名前の先頭。
/// タブを閉じると消える保存先（sessionStorage）にあれば、「ログイン状態を維持する」がオフ。
const _authUserPrefix = 'firebase:authUser:';

class _WebPush implements PushPlatform {
  @override
  bool get supported {
    try {
      return globalContext.has('Notification') &&
          globalContext.has('PushManager') &&
          globalContext.has('caches') &&
          (web.window.navigator as JSObject).has('serviceWorker');
    } catch (_) {
      return false;
    }
  }

  @override
  bool get needsHomeScreen {
    if (!isIOSWeb) return false;
    try {
      final standalone =
          (web.window.navigator as JSObject)['standalone'].dartify() == true;
      return !standalone &&
          !web.window.matchMedia('(display-mode: standalone)').matches;
    } catch (_) {
      return false;
    }
  }

  @override
  bool get sessionOnly {
    try {
      final storage = web.window.sessionStorage;
      for (var i = 0; i < storage.length; i++) {
        if (storage.key(i)?.startsWith(_authUserPrefix) ?? false) return true;
      }
    } catch (_) {
      // 保存先を使えない端末では、タブごとのログインも残らない。
    }
    return false;
  }

  @override
  String get permission => supported ? web.Notification.permission : 'denied';

  @override
  Future<String> requestPermission() async {
    if (!supported) return 'denied';
    // iPhone では、利用者の操作の中ですぐに呼ばないと、確認の画面が出ない。
    final result = web.Notification.requestPermission();
    return (await result.toDart).toDart;
  }

  @override
  Future<String?> token(String publicKey) async {
    if (!await FirebaseMessaging.instance.isSupported()) return null;
    // getToken・deleteToken は、firebase_messaging 17 で非推奨（後継は register／unregister）。
    // 送る側（functions/）が宛先（登録トークン）を指定する方式のため、当面はこのまま使う。
    // 後継へ移るときは、宛先の保存形式と functions/push.js を一緒に直す。
    // ignore: deprecated_member_use
    return FirebaseMessaging.instance.getToken(vapidKey: publicKey);
  }

  @override
  Future<void> deleteToken() async {
    if (!supported || !await FirebaseMessaging.instance.isSupported()) return;
    // Firebase の削除は、通信できないと端末側の受け取りも止まらない。
    // 端末側の停止（通信は不要）を、並行して行う。
    await Future.wait([
      _unsubscribe(),
      // ignore: deprecated_member_use
      FirebaseMessaging.instance.deleteToken(),
    ]);
  }

  Future<void> _unsubscribe() async {
    final registration = await web.window.navigator.serviceWorker
        .getRegistration(_pushScope)
        .toDart;
    final subscription =
        await registration?.pushManager.getSubscription().toDart;
    await subscription?.unsubscribe().toDart;
  }

  @override
  Future<PushTarget?> takeOpened() async {
    if (!supported) return null;
    final cache = await web.window.caches.open(_cacheName).toDart;
    final found = await cache.match(_openedKey.toJS).toDart;
    if (found == null) return null;
    await cache.delete(_openedKey.toJS).toDart;
    final json = jsonDecode((await found.text().toDart).toDart);
    if (json is! Map) return null;
    final at = json['at'];
    return PushTarget(
      requestId: '${json['requestId'] ?? ''}',
      recipientUid: '${json['recipientUid'] ?? ''}',
      tappedAt:
          at is num ? DateTime.fromMillisecondsSinceEpoch(at.toInt()) : null,
      notificationId: '${json['notificationId'] ?? ''}',
      type: '${json['type'] ?? ''}',
    );
  }

  @override
  void listenOpened(void Function() onOpened) {
    if (!supported) return;
    final container = web.window.navigator.serviceWorker;
    container.addEventListener(
        'message',
        ((web.MessageEvent event) {
          final data = event.data.dartify();
          if (data is Map && data['type'] == 'clipdesk-open') onOpened();
        }).toJS);
    container.startMessages();
  }
}
