import 'package:flutter/material.dart' hide Text;

import '../core/app_colors.dart';
import '../core/app_text.dart';
import '../core/app_tokens.dart';
import '../core/app_update.dart';
import '../core/responsive.dart';
import 'ruby_text.dart';

/// 新しい版が公開されているときだけ出す、「更新」ボタンつきのお知らせ（メイン画面用）。
/// 置いたときと、アプリに戻ってきたときに確認する。
class UpdateNotice extends StatefulWidget {
  const UpdateNotice({super.key});

  @override
  State<UpdateNotice> createState() => _UpdateNoticeState();
}

class _UpdateNoticeState extends State<UpdateNotice>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AppUpdate.check();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) AppUpdate.check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: AppUpdate.available,
      builder: (context, available, _) {
        if (!available) return const SizedBox.shrink();
        final r = context.r;
        final message = Text('新しいバージョンがあります',
            style: AppText.dark(r.x(14), height: 24 / 14));
        final button = ElevatedButton(
          onPressed: AppUpdate.reload,
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.blue,
            foregroundColor: AppColors.on(AppColors.blue),
            minimumSize: const Size(88, 44),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.md)),
          ),
          child: Text('更新',
              style:
                  AppText.dark(r.x(14), color: AppColors.on(AppColors.blue))),
        );
        return Container(
          width: double.infinity,
          margin: const EdgeInsets.fromLTRB(
              AppSpace.s4, AppSpace.s3, AppSpace.s4, 0),
          padding: const EdgeInsets.all(AppSpace.s3),
          decoration: BoxDecoration(
            color: AppColors.gray,
            border: Border.all(color: AppColors.amber, width: 2),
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
      },
    );
  }
}
