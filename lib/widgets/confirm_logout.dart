import 'package:flutter/material.dart' hide Text;

import '../core/app_colors.dart';
import '../core/app_text.dart';
import '../core/app_tokens.dart';
import '../data/push_open.dart';
import '../data/push_service.dart';
import '../data/services.dart';
import 'ruby_text.dart';

/// ログアウトの確認ポップアップ。「ログアウト」を選んだときだけログアウトし、最初の画面へ戻る。
/// やめる場合は何も起きない。
Future<void> confirmAndLogout(BuildContext context) async {
  final radius = BorderRadius.circular(AppRadius.md);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: AppColors.ink,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: AppColors.white.withValues(alpha: 0.16)),
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      title: Text('ログアウトしますか？', style: AppText.dark(18)),
      content: Text('ログアウトすると、ログイン画面に戻ります。',
          style: AppText.dark(14, weight: FontWeight.w400, height: 1.5)),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.pop(ctx, false),
          style: OutlinedButton.styleFrom(
            foregroundColor: AppColors.white,
            side: BorderSide(color: AppColors.white.withValues(alpha: 0.55)),
            minimumSize: const Size(96, 44),
            shape: RoundedRectangleBorder(borderRadius: radius),
          ),
          child: const Text('キャンセル'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.blue,
            foregroundColor: AppColors.on(AppColors.blue),
            minimumSize: const Size(96, 44),
            shape: RoundedRectangleBorder(borderRadius: radius),
          ),
          child: const Text('ログアウト'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;
  final navigator = Navigator.of(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  // 通知の宛先を消す間（通信が悪いと数秒）は、操作を止めて、状況を知らせる。
  final waiting = PushService.instance.hasDevice;
  if (waiting) {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _LoggingOut(),
    );
  }
  try {
    // 開いていない通知は捨て、ログアウトした端末には通知を送らない。
    PushOpen.clear();
    await PushService.instance.unregister();
    await Services.signOut();
  } catch (e) {
    debugPrint('ログアウトできませんでした: $e');
    if (waiting && navigator.mounted) navigator.pop();
    messenger?.showSnackBar(
        const SnackBar(content: Text('エラー：ログアウトできませんでした。通信を確認して、もう一度お試しください')));
    return;
  }
  if (navigator.mounted) {
    navigator.pushNamedAndRemoveUntil('/', (_) => false);
  }
}

/// ログアウトの処理中の表示。閉じる操作はできない。
class _LoggingOut extends StatelessWidget {
  const _LoggingOut();

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: AlertDialog(
        backgroundColor: AppColors.ink,
        shape: RoundedRectangleBorder(
          side: BorderSide(color: AppColors.white.withValues(alpha: 0.16)),
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
        content: Row(children: [
          CircularProgressIndicator(color: AppColors.white),
          const SizedBox(width: AppSpace.s4),
          Expanded(
              child: Text('ログアウトしています…',
                  style: AppText.dark(14, weight: FontWeight.w400))),
        ]),
      ),
    );
  }
}
