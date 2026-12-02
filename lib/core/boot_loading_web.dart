import 'dart:js_interop';
import 'dart:js_interop_unsafe';

/// web/index.html の読み込み中の画面を消す。
void hideLoading() {
  if (globalContext.has('clipdeskHideLoading')) {
    globalContext.callMethod('clipdeskHideLoading'.toJS);
  }
}
