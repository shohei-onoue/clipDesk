import 'package:flutter/material.dart';

import '../core/app_colors.dart';
import '../data/services.dart';

/// ログインが必要な画面を包む。ログインしていないときに開かれたら
/// （アドレスの直接入力、ブラウザの「戻る」など）、オープニングへ戻す。
class RequireLogin extends StatefulWidget {
  const RequireLogin({super.key, required this.child});

  final Widget child;

  @override
  State<RequireLogin> createState() => _RequireLoginState();
}

class _RequireLoginState extends State<RequireLogin> {
  /// 画面を開いたときに一度だけ調べる（ログアウト中の画面の描き直しでは、移動しない）。
  late final bool _signedIn = Services.isSignedIn;

  @override
  void initState() {
    super.initState();
    if (_signedIn) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Navigator.of(context).pushNamedAndRemoveUntil('/', (_) => false);
    });
  }

  @override
  Widget build(BuildContext context) =>
      _signedIn ? widget.child : ColoredBox(color: AppColors.ink);
}
