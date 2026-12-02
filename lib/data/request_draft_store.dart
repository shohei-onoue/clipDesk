import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// この端末の、ログイン中の利用者の新規依頼1件を保存する。
class RequestDraftStore {
  RequestDraftStore(this.uid);

  final String uid;
  String get _key => 'clipdesk.requestDraft.v1.$uid';

  Future<Map<String, dynamic>?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getString(_key);
    return value == null ? null : jsonDecode(value) as Map<String, dynamic>;
  }

  Future<void> save(Map<String, Object?> snapshot) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(_key, jsonEncode(snapshot))) {
      throw StateError('Could not save request draft');
    }
  }

  Future<void> remove(String requestId) async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getString(_key);
    if (value == null) return;
    final saved = jsonDecode(value) as Map<String, dynamic>;
    if (saved['requestId'] == requestId && !await prefs.remove(_key)) {
      throw StateError('Could not remove request draft');
    }
  }
}
