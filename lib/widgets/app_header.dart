import 'package:flutter/material.dart' hide Text;

import '../core/app_colors.dart';
import '../core/app_text.dart';
import '../core/desktop.dart';
import '../core/responsive.dart';
import '../data/services.dart';
import '../domain/request_status.dart';
import '../domain/staff_access.dart';
import 'app_icon.dart';
import 'desktop_shell.dart';
import 'notification_bell.dart';
import 'ruby_text.dart';

/// 画面上部のAppBar（ダークテイスト）。高さ61。背景は ink、下端だけ accent へ変わる線。
/// 左に戻る（前の画面へ。[leadingIcon] で差し替え可）、中央にタイトル、右に [actions] とハンバーガー（ドロワーを開く）を置く。
/// 設定へはドロワーのメニューからのみ入る（ヘッダーには設定アイコンを置かない）。
/// ボタンは必ず左端・右端に寄せ、タイトルだけを中央にする。アイコンには label（tooltip）を付ける。
class AppHeader extends StatelessWidget {
  const AppHeader({
    super.key,
    required this.title,
    this.onMenu,
    this.actions = const [],
    this.leadingIcon,
    this.leadingTooltip,
    this.onLeading,
    this.alwaysBack = true,
  });

  final String title;
  final VoidCallback? onMenu;

  /// 右端（ハンバーガー・設定の手前）に並べるボタン。
  final List<Widget> actions;

  /// 左端のアイコン。省略すると「戻る」（戻れる画面のみ）。
  final AppIcons? leadingIcon;
  final String? leadingTooltip;
  final VoidCallback? onLeading;

  /// true のとき、戻れる画面が下に無くても戻るボタンを消さない（メイン画面へ戻る）。
  /// 画面の積み重なりが崩れた（ドロワーからの遷移・再読み込みなど）ときに、
  /// 戻るボタンが消えて行き場がなくなるのを防ぐ。ログイン前の登録画面だけ false。
  final bool alwaysBack;

  /// 左端ボタンの操作。次の2つの誤操作を防ぐ。
  /// - 戻る操作の途中（画面が閉じていく間）の二重タップ：2画面分戻ってしまう。
  /// - 画面が切り替わっている最中のタップ：戻った先の画面の同じ位置にある
  ///   ボタン（メイン画面ではログアウト）を、意図せず押してしまう。
  void _onLeading(BuildContext context) => _leave(context, onLeading);

  /// ヘッダーを出さない画面の「戻る」。ヘッダーの戻るボタンと同じ動き。
  static void back(BuildContext context) => _leave(context, null);

  static void _leave(BuildContext context, VoidCallback? onLeading) {
    final route = ModalRoute.of(context);
    if (route != null) {
      if (!route.isCurrent) return;
      final moving = route.animation?.status != AnimationStatus.completed ||
          route.secondaryAnimation?.status != AnimationStatus.dismissed;
      if (moving) return;
    }
    if (onLeading != null) {
      onLeading();
    } else if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      // 戻り先が無いときは、メイン画面（/menu）へ。
      Navigator.of(context).pushNamedAndRemoveUntil('/menu', (_) => false);
    }
  }

  /// パソコン向けの枠の中では、トップバー（高さ72）の形にする。
  /// 左に戻る、タイトル、右に [actions]・通知・ユーザー・「新しい依頼」。
  /// メニュー（ハンバーガー）はサイドバーが代わりをするので出さない。
  Widget _desktop(BuildContext context) {
    final route = ModalRoute.of(context)?.settings.name;
    // 左端が「戻る」以外（メイン画面のログアウトなど）のときは、サイドバーにあるので出さない。
    final showBack = (leadingIcon == null || leadingIcon == AppIcons.back) &&
        Navigator.of(context).canPop();
    return Container(
      height: DesktopLayout.topBarHeight,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [AppColors.ink, AppColors.ink, AppColors.amber],
          stops: const [0, 0.95833, 1],
        ),
      ),
      padding: EdgeInsets.fromLTRB(
          showBack ? 16 : DesktopLayout.pagePadding, 0, 24, 3),
      child: Row(
        children: [
          if (showBack)
            SizedBox(
              width: 48,
              height: 48,
              child: IconButton(
                tooltip: leadingTooltip ?? '戻る',
                onPressed: () => _onLeading(context),
                icon: AppIcon(leadingIcon ?? AppIcons.back,
                    size: 28, color: AppColors.white),
              ),
            ),
          if (showBack) const SizedBox(width: 8),
          Expanded(
            child: Text(title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textScaler: TextScaler.noScaling,
                style: AppText.noto(24,
                    weight: FontWeight.w400, color: AppColors.white)),
          ),
          ...actions,
          const SizedBox(width: 72, height: 72, child: NotificationBell()),
          const SizedBox(width: 8),
          _DesktopUser(newRequest: route != '/chat' && route != '/brief'),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (DesktopScope.of(context)) return _desktop(context);
    final r = context.r;
    final hasDrawer = Scaffold.maybeOf(context)?.hasDrawer ?? false;
    final canPop = Navigator.of(context).canPop();
    final showMenu = hasDrawer || onMenu != null;
    final showLeading = leadingIcon != null || canPop || alwaysBack;
    final tap = r.x(48); // タップ領域
    return Container(
      height: r.x(61),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [AppColors.ink, AppColors.ink, AppColors.amber],
          stops: [0, 0.92308, 1],
        ),
      ),
      padding: EdgeInsets.symmetric(horizontal: r.x(1)),
      child: Stack(
        children: [
          if (showLeading)
            Align(
              alignment: Alignment.centerLeft,
              child: SizedBox(
                width: tap,
                height: tap,
                child: IconButton(
                  tooltip: leadingTooltip ?? '戻る',
                  onPressed: () => _onLeading(context),
                  icon: AppIcon(leadingIcon ?? AppIcons.back,
                      size: r.x(26), color: AppColors.white),
                ),
              ),
            ),
          Center(
            child: Padding(
              // ボタンと重ならないよう、左右に余白をとる。
              padding: EdgeInsets.symmetric(horizontal: tap * 2),
              // タイトルの文字の大きさは、設定（文字の大きさ）に関わらず標準で固定。
              child: Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textScaler: TextScaler.noScaling,
                  style: AppText.noto(r.x(24),
                      weight: FontWeight.w400, color: AppColors.white)),
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ...actions,
                if (showMenu)
                  _HeaderIcon(
                    icon: AppIcons.menu,
                    tooltip: 'メニューを開く',
                    size: tap,
                    onTap:
                        onMenu ?? () => Scaffold.maybeOf(context)?.openDrawer(),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HeaderIcon extends StatelessWidget {
  const _HeaderIcon({
    required this.icon,
    required this.tooltip,
    required this.size,
    this.onTap,
  });

  final AppIcons icon;
  final String tooltip;
  final double size;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final r = context.r;
    return SizedBox(
      width: size,
      height: size,
      child: IconButton(
        tooltip: tooltip,
        onPressed: onTap,
        icon: AppIcon(icon, size: r.x(32), color: AppColors.white),
      ),
    );
  }
}

/// トップバー右のユーザー（頭文字の丸・名前）と「新しい依頼」ボタン。
/// 依頼する権限がある人だけにボタンを出す。
class _DesktopUser extends StatelessWidget {
  const _DesktopUser({required this.newRequest});

  final bool newRequest;

  @override
  Widget build(BuildContext context) {
    final uid = Services.uid;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      FutureBuilder<String?>(
        future: uid == null ? Future.value(null) : Services.repo.userName(uid),
        builder: (context, snap) {
          final name = snap.data ?? SidebarUserName.fallbackName();
          if (name.isEmpty) return const SizedBox.shrink();
          return Row(mainAxisSize: MainAxisSize.min, children: [
            ExcludeSemantics(
              child: Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.gray,
                  shape: BoxShape.circle,
                  border: Border.all(
                      color: AppColors.white.withValues(alpha: 0.16)),
                ),
                child: Text(name.characters.first,
                    textScaler: TextScaler.noScaling,
                    style: AppText.noto(16, color: AppColors.white)),
              ),
            ),
            const SizedBox(width: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 160),
              child: Text(name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textScaler: TextScaler.noScaling,
                  style: AppText.noto(14, color: AppColors.white)),
            ),
          ]);
        },
      ),
      if (newRequest && uid != null)
        StreamBuilder<StaffAccess>(
          stream: Services.repo.watchAccess(uid),
          builder: (context, snap) {
            if (!(snap.data?.canRequest ?? false)) {
              return const SizedBox.shrink();
            }
            return Padding(
              padding: const EdgeInsets.only(left: 16),
              child: Semantics(
                button: true,
                label: '新しい依頼',
                child: Material(
                  color: AppColors.blue,
                  borderRadius: BorderRadius.circular(12),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => desktopOpen('/chat', mode: UserRole.requester),
                    child: Container(
                      height: 44,
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      alignment: Alignment.center,
                      child: ExcludeSemantics(
                        child: Text('新しい依頼',
                            textScaler: TextScaler.noScaling,
                            style: AppText.noto(14,
                                color: AppColors.on(AppColors.blue))),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
    ]);
  }
}
