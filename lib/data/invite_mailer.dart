import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

/// 招待メール（登録フォームへのリンク）の送信。
/// [customMail] が true なら、サーバー（functions/invite.js）が functions/invite_mail.js の文章で送る。
/// false のあいだは、Firebase Authentication の標準のメール（本文は変えられない）で送る。
class InviteMailer {
  const InviteMailer();

  /// 関数 sendStaffInvite を公開してから true にする（公開前に true にすると送れない）。
  static const customMail = true;

  static const _baseUrl = 'https://clipdesk-app.web.app/';

  /// テスト用：送る処理を差し替える。
  @visibleForTesting
  static Future<void> Function(String email)? sendOverride;

  Future<void> send(String email) =>
      sendOverride?.call(email) ??
      (customMail ? _sendCustom(email) : _sendStandard(email));

  Future<void> _sendCustom(String email) =>
      FirebaseFunctions.instanceFor(region: 'asia-northeast1')
          .httpsCallable('sendStaffInvite',
              options:
                  HttpsCallableOptions(timeout: const Duration(seconds: 40)))
          .call<Object?>({'email': email});

  Future<void> _sendStandard(String email) =>
      FirebaseAuth.instance.sendSignInLinkToEmail(
        email: email,
        actionCodeSettings: ActionCodeSettings(
          // リンクを開くと、このURLで登録フォームが開く。メールアドレスは入力欄に自動で入る。
          url: '$_baseUrl?email=${Uri.encodeQueryComponent(email)}',
          handleCodeInApp: true,
        ),
      );

  /// 送れなかったときに、画面に出す文。
  static String errorMessage(Object error) =>
      switch (error is FirebaseFunctionsException ? error.code : null) {
        'unauthenticated' => 'エラー：ログインが切れています。ログインし直してください',
        'permission-denied' => 'エラー：招待する権限がありません。責任者に確認してください',
        'invalid-argument' => 'エラー：メールアドレスが正しくありません。入力を確認してください',
        'failed-precondition' => 'エラー：招待が見つかりません。もう一度招待してください',
        _ => 'エラー：招待メールを送れませんでした。通信を確認して、もう一度お試しください',
      };
}
