import 'package:flutter/material.dart' hide Text;

import '../core/app_colors.dart';
import '../core/app_text.dart';
import '../core/app_tokens.dart';
import '../core/responsive.dart';
import '../data/push_open.dart';
import '../data/push_service.dart';
import '../data/services.dart';
import 'ruby_text.dart';

/// メイン画面に置く、スマホへの通知の案内。まだ許可を聞いていない端末と、
/// 宛先の登録に失敗した端末にだけ出す。
/// 置いたときに、この端末の宛先を今の状態に合わせ、タップされた通知があれば開く。
class PushNotice extends StatefulWidget {
  const PushNotice({super.key});

  @override
  State<PushNotice> createState() => _PushNoticeState();
}

class _PushNoticeState extends State<PushNotice> {
  bool _busy = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _sync();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) PushOpen.openPending();
    });
  }

  Future<void> _sync() async {
    final uid = Services.uid;
    if (uid == null) return;
    final result = await PushService.instance.sync(uid);
    if (mounted && result == PushResult.failed) {
      setState(() => _failed = true);
    }
  }

  Future<void> _enable() async {
    final uid = Services.uid;
    if (uid == null || _busy) return;
    final messenger = ScaffoldMessenger.of(context);
    // 許可の確認は、ボタンを押した操作の中で始める（先に待つ処理を入れない）。
    final pending = PushService.instance.enable(uid);
    setState(() => _busy = true);
    final result = await pending;
    messenger.showSnackBar(SnackBar(content: Text(result.message)));
    if (!mounted) return;
    setState(() {
      _busy = false;
      _failed = result == PushResult.failed;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!PushService.instance.canAsk && !_failed) {
      return const SizedBox.shrink();
    }
    final r = context.r;
    final message = Text(_failed ? 'エラー：通知を設定できませんでした' : '通知をスマホでも受け取れます',
        style: AppText.dark(r.x(14), height: 24 / 14));
    final button = ElevatedButton(
      onPressed: _busy ? null : _enable,
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.blue,
        foregroundColor: AppColors.on(AppColors.blue),
        disabledBackgroundColor: AppColors.white.withValues(alpha: 0.16),
        minimumSize: const Size(88, 44),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md)),
      ),
      child: Text(
          _busy
              ? '設定中'
              : _failed
                  ? '再試行'
                  : '受け取る',
          style: AppText.dark(r.x(14), color: AppColors.on(AppColors.blue))),
    );
    return Container(
      width: double.infinity,
      margin:
          const EdgeInsets.fromLTRB(AppSpace.s4, 0, AppSpace.s4, AppSpace.s6),
      padding: const EdgeInsets.all(AppSpace.s3),
      decoration: BoxDecoration(
        color: AppColors.gray,
        border: Border.all(color: AppColors.white.withValues(alpha: 0.16)),
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      // 文字が大きいとき（中・大）は、ボタンを下の段に置いて全幅にする。
      child: r.large
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                message,
                const SizedBox(height: AppSpace.s2),
                button,
              ],
            )
          : Row(
              children: [
                Expanded(child: message),
                const SizedBox(width: AppSpace.s3),
                button,
              ],
            ),
    );
  }
}
