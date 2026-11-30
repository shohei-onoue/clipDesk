import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// 公開中の version.json を読む。
Future<String?> fetchVersionJson() async {
  // 時刻を付け、保存しない指定にして、端末や途中に残った古い内容を読まないようにする。
  final url = Uri.base
      .resolve('version.json?t=${DateTime.now().millisecondsSinceEpoch}');
  final res = await web.window
      .fetch(url.toString().toJS, web.RequestInit(cache: 'no-store'))
      .toDart;
  if (!res.ok) return null;
  return (await res.text().toDart).toDart;
}

void reloadApp() => web.window.location.reload();
