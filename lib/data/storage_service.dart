import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:firebase_storage/firebase_storage.dart';

import 'upload_source.dart';

export 'upload_source.dart' show uploadPickerWebOptions;

/// 1ファイルの上限。容量制限はFigJamで未確定のため暫定値（storage.rulesと揃える）。
const int kMaxFileBytes = 500 * 1024 * 1024;

/// 選択したファイル（名前・サイズ・読み出し）。ピッカーの実装に依存させない。
class UploadFile {
  UploadFile(
      {required this.name,
      required this.size,
      required this.read,
      this.path,
      this.uri});

  final String name;

  /// 端末上のファイルの場所（Webでは無し）。動画のプレビューに使う。
  final String? path;
  final Uri? uri;
  final int size;
  final Future<Uint8List> Function() read;

  static Future<UploadFile> fromPicked(PlatformFile f) async => UploadFile(
        name: f.name,
        size: f.lengthSync() ?? await f.length() ?? 0,
        read: f.readAsBytes,
        path: kIsWeb ? null : f.path,
        uri: f.uri,
      );
}

/// 動画として扱うファイル名か。
bool isVideoFileName(String name) {
  final lower = name.toLowerCase();
  return const ['.mp4', '.mov', '.m4v', '.webm'].any(lower.endsWith);
}

class StorageService {
  StorageService([this._injected]);

  final FirebaseStorage? _injected;
  FirebaseStorage get _storage => _injected ?? FirebaseStorage.instance;

  /// 選択したファイルを [path] に保存する。失敗時は例外を投げる。
  Future<void> upload(String path, UploadFile file,
      {required String contentType}) async {
    if (file.size > kMaxFileBytes) {
      throw StateError('ファイルが大きすぎます（上限 ${kMaxFileBytes ~/ 1024 ~/ 1024}MB）');
    }
    final reference = _storage.ref(path);
    final metadata = SettableMetadata(contentType: contentType);
    final uri = file.uri;
    if (uri?.scheme == (kIsWeb ? 'blob' : 'file')) {
      await uploadFromUri(reference, uri!, metadata);
    } else {
      // 生成したサムネイルなど、ファイルを持たないデータ。
      await reference.putData(await file.read(), metadata);
    }
  }

  /// [path] のファイルを削除する。すでに無い場合も成功とみなし、消せなかったときだけ false。
  Future<bool> delete(String path) async {
    try {
      await _storage.ref(path).delete();
      return true;
    } on FirebaseException catch (e) {
      return e.code == 'object-not-found';
    } catch (_) {
      return false;
    }
  }

  /// [path] のファイルの中身を読み込む（端末へ保存するため）。
  Future<Uint8List> readBytes(String path) async {
    final data = await _storage.ref(path).getData(kMaxFileBytes);
    if (data == null) throw StateError('ファイルを読み込めませんでした');
    return data;
  }

  Future<String> downloadUrl(String path) =>
      _storage.ref(path).getDownloadURL();

  static String contentTypeFor(String name, {required bool video}) {
    final ext = name.split('.').last.toLowerCase();
    if (video) {
      return switch (ext) {
        'mov' => 'video/quicktime',
        'webm' => 'video/webm',
        _ => 'video/mp4',
      };
    }
    return switch (ext) {
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'pdf' => 'application/pdf',
      'mp3' => 'audio/mpeg',
      'mp4' => 'video/mp4',
      'mov' => 'video/quicktime',
      _ => 'application/octet-stream',
    };
  }
}
