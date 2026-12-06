import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart' hide Text;

import '../core/app_colors.dart';
import '../core/app_text.dart';
import '../core/app_update.dart';
import '../core/desktop.dart';
import '../core/part_colors.dart';
import '../data/push_open.dart';
import '../data/services.dart';
import '../domain/request_status.dart';
import '../domain/staff_access.dart';
import 'app_icon.dart';
import 'confirm_logout.dart';
import 'ruby_text.dart';

/// サイドバーの項目・トップバーの「新しい依頼」から画面を開く。
/// メイン画面（/menu）を土台に残して進む（AppDrawer と同じ）。
void desktopOpen(String route, {UserRole? mode}) {
  final nav = PushOpen.navigatorKey.currentState;
  if (nav == null) return;
  if (mode != null) Services.repo.staffMode = mode;
  nav.pushNamedAndRemoveUntil(route, (r) => r.settings.name == '/menu');
}

/// パソコン向けの枠。窓が [DesktopLayout.breakpoint] 以上で、サインイン後の画面のとき、
/// 左にサイドバーを出し、右の本文を [DesktopScope] で包む（AppHeader がトップバーの形になる）。
/// 狭いとき、ログイン・登録のときは [child]（画面の入れ物）をそのまま返す。
class DesktopShell extends StatelessWidget {
  const DesktopShell({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth < DesktopLayout.breakpoint) return child;
        return ValueListenableBuilder<String?>(
          valueListenable: DesktopNav.route,
          builder: (context, route, _) {
            if (route == null || !DesktopNav.shellRoutes.contains(route)) {
              return child;
            }
            final media = MediaQuery.of(context);
            final contentWidth = box.maxWidth - DesktopLayout.sidebarWidth;
            return Row(
              children: [
                DesktopSidebar(route: route),
                Expanded(
                  child: MediaQuery(
                    data: media.copyWith(
                        size: Size(contentWidth, media.size.height)),
                    child: DesktopScope(child: child),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

/// 左のサイドバー（幅260）。スマホのドロワーと下部バーを常設にしたもの。
/// 項目・出し分け（権限）・移動先は AppDrawer と同じ。今いる画面は面の色と琥珀のアイコンで示す。
class DesktopSidebar extends StatelessWidget {
  const DesktopSidebar({super.key, required this.route});

  final String route;

  @override
  Widget build(BuildContext context) {
    final uid = Services.uid;
    final current = DesktopNav.sidebarTarget(route);
    return SizedBox(
      width: DesktopLayout.sidebarWidth,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [AppColors.ink, AppColors.ink, AppColors.amber],
            stops: const [0, 0.55, 1],
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: LayoutBuilder(
            builder: (context, box) => SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: box.maxHeight - 48),
                child: IntrinsicHeight(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Clip Desk',
                                textScaler: TextScaler.noScaling,
                                style: AppText.noto(20,
                                    color: AppColors.white, height: 30 / 20)),
                            Text('動画編集の依頼管理',
                                textScaler: TextScaler.noScaling,
                                style: AppText.noto(12,
                                    weight: FontWeight.w400,
                                    color:
                                        AppColors.white.withValues(alpha: 0.7),
                                    height: 20 / 12)),
                          ],
                        ),
                      ),
                      StreamBuilder<StaffAccess>(
                        stream:
                            uid == null ? null : Services.repo.watchAccess(uid),
                        builder: (context, snap) {
                          final a = snap.data ?? StaffAccess.none;
                          Widget item(AppIcons? icon, IconData? material,
                                  String label, String target,
                                  {UserRole? mode}) =>
                              _SidebarItem(
                                icon: icon,
                                materialIcon: material,
                                label: label,
                                selected: current == target,
                                onTap: () {
                                  if (current == target) return;
                                  desktopOpen(target, mode: mode);
                                },
                              );
                          return Column(children: [
                            if (a.canRequest)
                              item(AppIcons.addCircle, null, '依頼する', '/chat',
                                  mode: UserRole.requester),
                            if (a.canRequest || a.canEdit)
                              item(AppIcons.viewCozy, null, 'ダッシュボード', '/home',
                                  mode: a.canEdit
                                      ? UserRole.editor
                                      : UserRole.requester),
                            if (a.canRequest || a.canEdit)
                              item(AppIcons.notificationsFill, null, '通知',
                                  '/notifications'),
                            item(AppIcons.bookshelf, null, 'ライブラリ', '/library'),
                            if (a.approved)
                              item(null, Icons.group_outlined, '登録スタッフ',
                                  '/staff'),
                            item(AppIcons.settings, null, '設定', '/settings'),
                          ]);
                        },
                      ),
                      const Spacer(),
                      Divider(
                          color: AppColors.on(Colors.black),
                          height: 1,
                          thickness: 1),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 12, 0, 0),
                        child: Row(children: [
                          Expanded(child: SidebarUserName(uid: uid, size: 16)),
                          _LogoutButton(),
                        ]),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 0, 8, 0),
                        child: Text(
                            AppUpdate.buildNumber.isEmpty
                                ? 'Version 1.0.0'
                                : 'Version 1.0.0 (${AppUpdate.buildNumber})',
                            textScaler: TextScaler.noScaling,
                            style: AppText.noto(12,
                                weight: FontWeight.w400,
                                color: PartColors.drawerVersion,
                                height: 16 / 12)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SidebarItem extends StatelessWidget {
  const _SidebarItem({
    this.icon,
    this.materialIcon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final AppIcons? icon;
  final IconData? materialIcon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? AppColors.amber : AppColors.white;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        child: ExcludeSemantics(
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            child: Container(
              constraints: const BoxConstraints(minHeight: 56),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: selected ? AppColors.gray : null,
                border: selected
                    ? Border.all(color: AppColors.white.withValues(alpha: 0.16))
                    : null,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(children: [
                SizedBox(
                  width: 28,
                  height: 28,
                  child: icon != null
                      ? AppIcon(icon!, size: 28, color: color)
                      : Icon(materialIcon, size: 28, color: color),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(label,
                      style: AppText.noto(16,
                          color: AppColors.white, height: 24 / 16)),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class _LogoutButton extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'ログアウト',
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: () {
          final ctx = PushOpen.navigatorKey.currentContext;
          if (ctx != null) confirmAndLogout(ctx);
        },
        child: SizedBox(
          width: 48,
          height: 48,
          child: Center(
            child: ExcludeSemantics(
              child: AppIcon(AppIcons.logout,
                  size: 28, color: PartColors.drawerFooter),
            ),
          ),
        ),
      ),
    );
  }
}

/// ログイン中の人の名前。サイドバーとトップバーで使う。
class SidebarUserName extends StatelessWidget {
  const SidebarUserName(
      {super.key, required this.uid, this.size = 16, this.color});

  final String? uid;
  final double size;
  final Color? color;

  /// 名前が読めないときに使う表示名（メールアドレス）。
  static String fallbackName() {
    User? user;
    try {
      user = FirebaseAuth.instance.currentUser;
    } catch (_) {}
    return (user?.displayName?.trim().isNotEmpty ?? false)
        ? user!.displayName!.trim()
        : (user?.email ?? '');
  }

  @override
  Widget build(BuildContext context) {
    final fallback = fallbackName();
    return FutureBuilder<String?>(
      future: uid == null ? Future.value(null) : Services.repo.userName(uid!),
      builder: (context, snap) {
        final name = snap.data ?? fallback;
        if (name.isEmpty) return const SizedBox.shrink();
        return Text(name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textScaler: TextScaler.noScaling,
            style: AppText.noto(size,
                color: color ?? PartColors.drawerFooter, height: 1.4));
      },
    );
  }
}
