import 'package:flutter/material.dart' hide Text;

import '../core/app_colors.dart';
import '../core/app_text.dart';
import '../core/responsive.dart';
import 'ruby_text.dart';

/// 権限のカード（「管理者権限」）。スタッフカード、編集ダイアログ、招待画面で共有する。
/// 選択中は blue 塗り＋White文字。[onChanged] を渡すと押して切り替えられる（未選択は枠だけ）。
/// 渡さないと表示だけで、未選択（権限がない）はグレーアウトする。
class RoleChip extends StatelessWidget {
  const RoleChip(this.label,
      {super.key, required this.selected, this.onChanged});

  final String label;
  final bool selected;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final r = context.r;
    // 表示だけで権限がないときは、押せるボタンに見えないよう、枠をやめてグレーの塗りにする。
    final grayedOut = !selected && onChanged == null;
    final box = Container(
      // 標準は高さ32。文字が大きいときは、文字に合わせて広がる。
      constraints: BoxConstraints(minHeight: r.x(32)),
      padding: EdgeInsets.symmetric(horizontal: r.x(12)),
      decoration: BoxDecoration(
        color: selected
            ? AppColors.blue
            : grayedOut
                ? AppColors.white.withValues(alpha: 0.16)
                : null,
        border: selected || grayedOut
            ? null
            : Border.all(color: AppColors.white.withValues(alpha: 0.55)),
        borderRadius: BorderRadius.circular(r.x(8)),
      ),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: Text(label,
            style: AppText.dark(r.x(14),
                color: selected
                    ? AppColors.on(AppColors.blue)
                    : AppColors.white.withValues(alpha: 0.7))),
      ),
    );
    return Semantics(
      button: onChanged != null,
      selected: selected,
      // 色だけに頼らず、読み上げでは権限がないことを言葉で伝える。
      label: grayedOut ? '$label なし' : label,
      child: ExcludeSemantics(
        child: onChanged == null
            ? box
            : GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onChanged!(!selected),
                child: box,
              ),
      ),
    );
  }
}
