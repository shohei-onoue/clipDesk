import 'package:flutter/material.dart' hide Text;

import '../core/app_colors.dart';
import '../core/app_text.dart';
import '../core/app_tokens.dart';
import '../core/part_colors.dart';
import '../core/responsive.dart';
import 'hold_to_confirm.dart';
import 'ruby_text.dart';

/// 長押しで実行するボタンの、案内の文言。
class SwipeHold {
  const SwipeHold(
      {required this.popupMessage,
      required this.shortPressMessage,
      required this.assistiveLabel,
      required this.confirmTitle,
      required this.confirmMessage,
      required this.confirmButton});
  final String popupMessage;
  final String shortPressMessage;

  /// 画面読み上げ機能向けの操作の名前。長押しの代わりに、確認してから実行する。
  final String assistiveLabel;

  /// 画面読み上げ機能向けの確認の、見出し・本文・実行ボタン。
  final String confirmTitle;
  final String confirmMessage;
  final String confirmButton;
}

/// スワイプで現れるボタン1つ分。
class SwipeAction {
  const SwipeAction(
      {required this.icon,
      required this.label,
      required this.color,
      required this.onTap,
      this.hold});
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  /// 指定すると、タップではなく長押し（[HoldToConfirm]）で [onTap] を実行する。
  final SwipeHold? hold;
}

/// 左にスワイプすると、右端からボタン（編集・削除など）が現れる（Behind motion）。
/// 途中で離すと、半分を超えていれば開き、超えていなければ閉じる（アニメーションで動く）。
/// 開いているときにカードをタップすると閉じる。ボタンを押すと閉じてから実行する。
/// 別のカードをスワイプし始めると、開いていたカードは閉じる（開くのは常に1枚だけ）。
/// [SwipeAction.hold] を指定したボタンは、長押しし終わるまで開いたままにする。
/// 画面読み上げ機能では長押しできないため、カードの左上に、目に見えない操作を別に置く
/// （カードを開かなくても使える。確認してから実行する）。
class SwipeActions extends StatefulWidget {
  const SwipeActions({super.key, required this.child, required this.actions});
  final Widget child;
  final List<SwipeAction> actions;

  @override
  State<SwipeActions> createState() => _SwipeActionsState();
}

class _SwipeActionsState extends State<SwipeActions>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 220));
  late final Animation<double> _t =
      CurvedAnimation(parent: _c, curve: Curves.easeOutCubic);

  /// いま操作中（開いている）カード。別のカードを動かし始めたら閉じる。
  static _SwipeActionsState? _active;

  @override
  void dispose() {
    if (_active == this) _active = null;
    _c.dispose();
    super.dispose();
  }

  void _settle({double? velocity}) {
    final open = (velocity != null && velocity.abs() > 300)
        ? velocity < 0
        : _c.value > 0.5;
    _c.animateTo(open ? 1 : 0);
  }

  void _run(SwipeAction a) {
    _c.animateTo(0);
    a.onTap();
  }

  Widget _button(Responsive r, SwipeAction a, double one, double gap) {
    final face = Container(
      width: one,
      margin: EdgeInsets.only(left: gap),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: a.color,
        borderRadius: BorderRadius.circular(r.x(15)),
      ),
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        Icon(a.icon, color: AppColors.on(Colors.black), size: r.x(26)),
        Text(a.label,
            style: AppText.dark(r.x(12), color: AppColors.on(Colors.black))),
      ]),
    );
    final hold = a.hold;
    if (hold != null) {
      // 長押しのボタンは、画面読み上げ機能には出さない（[_assistive] が代わり）。
      // 出すと、Webでは短い押下が読み上げ用の操作として届き、案内が出なくなる。
      return ExcludeSemantics(
        key: ValueKey(a.label),
        child: HoldToConfirm(
            onConfirmed: () => _run(a),
            popupMessage: hold.popupMessage,
            shortPressMessage: hold.shortPressMessage,
            child: face),
      );
    }
    return Semantics(
      key: ValueKey(a.label),
      button: true,
      label: a.label,
      child: GestureDetector(onTap: () => _run(a), child: face),
    );
  }

  /// 画面読み上げ機能向けの操作。長押しの代わりに、確認してから実行する。
  Widget _assistive(SwipeAction a, SwipeHold hold) => Semantics(
        container: true,
        button: true,
        label: hold.assistiveLabel,
        onTap: () => _confirm(a, hold),
        child: const SizedBox.expand(),
      );

  Future<void> _confirm(SwipeAction a, SwipeHold hold) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        backgroundColor: AppColors.ink,
        shape: RoundedRectangleBorder(
            side: BorderSide(color: AppColors.white.withValues(alpha: 0.16)),
            borderRadius: BorderRadius.circular(AppRadius.lg)),
        title: Text(hold.confirmTitle, style: AppText.dark(16)),
        content: Text(hold.confirmMessage,
            style: AppText.dark(14, weight: FontWeight.w400)),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('キャンセル')),
          FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              style: FilledButton.styleFrom(
                  backgroundColor: AppColors.amber,
                  foregroundColor: PartColors.onAmber),
              child: Text(hold.confirmButton)),
        ],
      ),
    );
    if (ok == true && mounted) _run(a);
  }

  @override
  Widget build(BuildContext context) {
    final r = context.r;
    final one = r.x(80);
    final gap = r.x(4);
    // 開いたときに動く幅：ボタン全部と、ボタン同士・カードとの隙間。
    final width = one * widget.actions.length + gap * widget.actions.length;
    return GestureDetector(
      onHorizontalDragStart: (_) {
        if (_active != this) _active?._c.animateTo(0);
        _active = this;
      },
      onHorizontalDragUpdate: (d) =>
          _c.value = (_c.value - d.delta.dx / width).clamp(0.0, 1.0),
      onHorizontalDragEnd: (d) => _settle(velocity: d.primaryVelocity),
      child: Stack(children: [
        // 後ろにあるボタン。ボタンは動かず、カードが左へ滑って空いた分だけ見える。
        Positioned.fill(
          child: Align(
            alignment: Alignment.centerRight,
            child: AnimatedBuilder(
              animation: _t,
              builder: (_, child) => ClipRect(
                child: Align(
                    alignment: Alignment.centerRight,
                    widthFactor: _t.value,
                    child: child),
              ),
              // 高さは、後ろの Stack（カードの高さ）いっぱいにそろえる。
              child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final a in widget.actions) _button(r, a, one, gap),
                  ]),
            ),
          ),
        ),
        AnimatedBuilder(
          animation: _t,
          builder: (_, child) => Transform.translate(
              offset: Offset(-width * _t.value, 0), child: child),
          // 開いているときは、カードのタップは閉じるだけ。
          child: AnimatedBuilder(
            animation: _c,
            builder: (_, child) => Semantics(
              // 読み上げ用の範囲を、カードの上だけにする（後ろのボタンにかぶせない）。
              container: true,
              child: GestureDetector(
                // 開いているときは、カードの上の右へのスライドも受け取れるようにする
                // （中身は操作を受け付けないので、ここで受けないと閉じられない）。
                behavior: _c.value > 0.05
                    ? HitTestBehavior.opaque
                    : HitTestBehavior.translucent,
                onTap: _c.value > 0.05 ? () => _c.animateTo(0) : null,
                child: IgnorePointer(ignoring: _c.value > 0.05, child: child),
              ),
            ),
            child: widget.child,
          ),
        ),
        for (final a in widget.actions)
          if (a.hold case final hold?)
            Positioned(
                left: 0,
                top: 0,
                width: 1,
                height: 1,
                child: _assistive(a, hold)),
      ]),
    );
  }
}
