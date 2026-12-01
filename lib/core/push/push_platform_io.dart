import 'push_platform.dart';

/// アプリ版の通知は、まだ対応していない。
PushPlatform createPushPlatform() => _Unsupported();

class _Unsupported implements PushPlatform {
  @override
  bool get supported => false;

  @override
  bool get needsHomeScreen => false;

  @override
  bool get sessionOnly => false;

  @override
  String get permission => 'denied';

  @override
  Future<String> requestPermission() async => 'denied';

  @override
  Future<String?> token(String publicKey) async => null;

  @override
  Future<void> deleteToken() async {}

  @override
  Future<PushTarget?> takeOpened() async => null;

  @override
  void listenOpened(void Function() onOpened) {}
}
