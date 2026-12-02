import 'dart:js_interop';

import 'package:file_picker_web/file_picker_web.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:web/web.dart' as web;

// 固定中の file_picker 13 は既定で先読みするため、明示的に無効にする。
// ignore: deprecated_member_use
const uploadPickerWebOptions = FilePickerWebOptions(withData: false);

Future<void> uploadFromUri(
    Reference reference, Uri uri, SettableMetadata metadata) async {
  // ピッカーの Blob URL から Blob を取り出す。Dart 側に全バイトをコピーしない。
  final response = await web.window.fetch(uri.toString().toJS).toDart;
  if (!response.ok) throw StateError('選択したファイルを開けませんでした');
  final blob = await response.blob().toDart;
  await reference.putBlob(blob, metadata);
}
