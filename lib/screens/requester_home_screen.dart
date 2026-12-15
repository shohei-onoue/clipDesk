import 'package:flutter/material.dart' hide Text;

import '../core/app_colors.dart';
import '../core/desktop.dart';
import '../core/part_colors.dart';
import '../core/app_text.dart';
import '../core/responsive.dart';
import '../data/services.dart';
import '../domain/home_logic.dart';
import '../domain/request_status.dart';
import '../domain/staff_access.dart';
import '../domain/video_request.dart';
import '../widgets/app_bottom_bar.dart';
import '../widgets/app_drawer.dart';
import '../widgets/app_header.dart';
import '../widgets/app_icon.dart';
import '../widgets/attachment_thumb.dart';
import '../widgets/direct_upload_dialog.dart';
import '../widgets/home_widgets.dart';
import '../widgets/list_helpers.dart';
import '../widgets/role_builder.dart';
import '../widgets/status_style.dart';
import '../widgets/ruby_text.dart';

/// 依頼者ページ（Figma 290:123「home_screen」）。画面のタイトルは「ダッシュボード」。
/// メイン画面の「依頼者ページ」「編集者ダッシュボード」から開く。依頼を2列の「進捗カード」で並べる。
/// カード：上に動画のサムネイルと状態バッジ、下に題名・概要・進捗バー・編集担当。
class RequesterHomeScreen extends StatefulWidget {
  const RequesterHomeScreen({super.key});

  @override
  State<RequesterHomeScreen> createState() => _RequesterHomeScreenState();
}

class _RequesterHomeScreenState extends State<RequesterHomeScreen> {
  DashboardTab _tab = DashboardTab.all;
  final _accessStreams = <String, Stream<StaffAccess>>{};

  /// タブごとの問い合わせ。表示中のタブの案件だけをサーバーから取る（投稿済みは取らない）。
  /// 同じタブに戻ったとき、作り直さない。
  final _streams = <(DashboardTab, String?), Stream<List<VideoRequest>>>{};

  Stream<List<VideoRequest>> _streamFor(DashboardTab tab, String uid) =>
      _streams.putIfAbsent(
        (tab, tab == DashboardTab.mine ? uid : null),
        () => tab == DashboardTab.mine
            ? Services.repo.watchMyActionRequests(uid)
            : Services.repo.watchActiveRequests(statuses: tab.statuses),
      );

  /// 依頼のない動画を、状態と承認する人を指定してアップロードする。
  Future<void> _uploadDirect(String uid) async {
    final messenger = ScaffoldMessenger.of(context);
    if (!await showDirectUploadDialog(context, uid: uid)) return;
    messenger.showSnackBar(const SnackBar(content: Text('アップロードしました')));
  }

  @override
  Widget build(BuildContext context) {
    final r = context.r;
    // パソコン向けの枠の中：タブは左寄せ、カードは窓の幅に合わせて何列も並べる。
    final desktop = DesktopScope.of(context);
    return Scaffold(
      backgroundColor: AppColors.ink,
      drawer: const AppDrawer(),
      drawerScrimColor: const Color(0x8A000000),
      bottomNavigationBar: const AppBottomBar(),
      body: SafeArea(
        child: Column(
          children: [
            // 依頼者・編集者どちらの立場でも、タイトルは「ダッシュボード」。
            const AppHeader(title: 'ダッシュボード'),
            Expanded(
              child: RoleBuilder(
                dark: true,
                builder: (context, uid, role) => StreamBuilder<StaffAccess>(
                  stream: _accessStreams.putIfAbsent(
                      uid, () => Services.repo.watchAccess(uid)),
                  builder: (context, access) => Stack(children: [
                    Column(children: [
                      // タブは、データを取っている間も消さない。
                      Align(
                        alignment: Alignment.centerLeft,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                              maxWidth: desktop ? 480 : double.infinity),
                          child: TopTabs(
                            items: [
                              for (final t in DashboardTab.values) t.label,
                            ],
                            active: _tab.index,
                            onSelect: (i) =>
                                setState(() => _tab = DashboardTab.values[i]),
                          ),
                        ),
                      ),
                      Expanded(
                        child: StreamBuilder<List<VideoRequest>>(
                          // 登録スタッフは、権限に関わらず全案件のカードを見られる（投稿済みはライブラリ）。
                          key: ValueKey((_tab, uid)),
                          stream: _streamFor(_tab, uid),
                          builder: (context, snap) {
                            if (snap.hasError) {
                              return Center(
                                  child: Text(
                                      'エラー：読み込みに失敗しました。通信を確認して、もう一度開いてください',
                                      textAlign: TextAlign.center,
                                      style: AppText.dark(14,
                                          weight: FontWeight.w400)));
                            }
                            if (!snap.hasData) {
                              return Center(
                                  child: CircularProgressIndicator(
                                      color: AppColors.white));
                            }
                            final list = sortForHome(
                                applyDashboardTab(snap.data!, _tab), role,
                                uid: uid);
                            // カードがないときは、メッセージを出さず空のまま。
                            return list.isEmpty
                                ? (_tab == DashboardTab.mine
                                    ? Center(
                                        child: Text(_tab.emptyText,
                                            textAlign: TextAlign.center,
                                            style: AppText.dark(14)),
                                      )
                                    : const SizedBox.shrink())
                                : Align(
                                    alignment: Alignment.topCenter,
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                          maxWidth: desktop
                                              ? DesktopLayout.contentMaxWidth
                                              : r.x(393)),
                                      child: GridView.builder(
                                        // 下は、右下のボタンがカードに重ならない分をあける。
                                        padding: desktop
                                            ? const EdgeInsets.fromLTRB(
                                                DesktopLayout.pagePadding,
                                                DesktopLayout.pagePadding,
                                                DesktopLayout.pagePadding,
                                                88)
                                            : EdgeInsets.fromLTRB(
                                                r.x(14), r.x(16), r.x(14), 88),
                                        // 文字が大きいときは、カードの文字が入るよう高さを広げる。
                                        // 「中」「大」は幅が足りないので、1列の全幅にする（A案）。
                                        gridDelegate: desktop
                                            // カードの幅は220まで。窓が広いほど列が増える。
                                            ? SliverGridDelegateWithMaxCrossAxisExtent(
                                                maxCrossAxisExtent:
                                                    r.large ? 400 : 220,
                                                crossAxisSpacing: 20,
                                                mainAxisSpacing: 29,
                                                mainAxisExtent: r.x(330) +
                                                    r.x(140) *
                                                        (r.textScale - 1) +
                                                    (r.ruby
                                                        ? r.x(45) * r.textScale
                                                        : 0),
                                              )
                                            : SliverGridDelegateWithFixedCrossAxisCount(
                                                crossAxisCount: r.large ? 1 : 2,
                                                crossAxisSpacing: r.x(17),
                                                mainAxisSpacing: r.x(29),
                                                // ふりがなのときは、行が高くなる分も広げる。
                                                mainAxisExtent: r.x(330) +
                                                    r.x(140) *
                                                        (r.textScale - 1) +
                                                    (r.ruby
                                                        ? r.x(45) * r.textScale
                                                        : 0),
                                              ),
                                        itemCount: list.length,
                                        itemBuilder: (context, i) {
                                          final q = list[i];
                                          // 依頼主と編集担当が決まった依頼は、本人たちだけが開ける。
                                          // それ以外の人には、暗くして開けないようにする（「新規依頼」を除く）。
                                          final locked = !canOpenRequestDetails(
                                              q, uid,
                                              manager: access.data?.manager ??
                                                  false);
                                          return ProgressCard(
                                            request: q,
                                            viewerId: Services.uid,
                                            locked: locked,
                                            onTap: locked
                                                ? null
                                                : () =>
                                                    openRequest(context, q.id),
                                          );
                                        },
                                      ),
                                    ),
                                  );
                          },
                        ),
                      ),
                    ]),
                    if (access.data?.canEdit ?? false)
                      Positioned(
                        right: 16,
                        bottom: 16,
                        child: FloatingActionButton(
                          tooltip: '動画を直接アップロード',
                          backgroundColor: PartColors.toggleFill,
                          foregroundColor: AppColors.on(PartColors.toggleFill),
                          onPressed: () => _uploadDirect(uid),
                          child: AppIcon(AppIcons.upload,
                              size: 32,
                              color: AppColors.on(PartColors.toggleFill)),
                        ),
                      ),
                  ]),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 進捗カード（174×292、角丸10）。状態バッジは語句つき。
class ProgressCard extends StatelessWidget {
  const ProgressCard(
      {super.key,
      required this.request,
      this.onTap,
      this.now,
      this.viewerId,
      this.locked = false});

  final VideoRequest request;

  /// true なら黒の透過率50%をかぶせ、開けないものとして扱う（`canOpenRequestDetails`）。
  final bool locked;
  final VoidCallback? onTap;

  /// 見ている人のuid。問合せ中のカードで、依頼主本人には「回答待ち」と出すために使う。
  final String? viewerId;

  /// 「新規依頼」の判定に使う今日。テスト用（省略時は現在時刻）。
  final DateTime? now;

  /// バッジ（文言・色・塗りか枠か）。タブごとに：
  /// 依頼＝新規依頼／受付待ち／問合せ中（依頼主には回答待ち）、編集＝編集中／修正依頼、確認＝承認待ち／承認済、完了。
  (String, Color, bool) get _badge => switch (request.status) {
        RequestStatus.pending => (
            isNewRequest(request, now ?? DateTime.now()) ? '新規依頼' : '受付待ち',
            AppColors.amber,
            true
          ),
        RequestStatus.needsInfo => (
            // 問い合わせを受けた依頼主には「回答待ち」、それ以外の人には「問合せ中」。
            viewerId != null && request.requesterId == viewerId
                ? '回答待ち'
                : '問合せ中',
            AppColors.amber,
            false
          ),
        RequestStatus.editing => ('編集中', AppColors.blue, true),
        RequestStatus.revision => ('修正依頼', AppColors.blue, true),
        RequestStatus.review => request.approved
            ? ('承認済', AppColors.blue, false)
            : ('承認待ち', AppColors.amber, false),
        RequestStatus.posted => ('完了', AppColors.blue, false),
      };

  @override
  Widget build(BuildContext context) {
    final r = context.r;
    final done = request.status == RequestStatus.posted;
    final (badgeText, badgeColor, badgeFilled) = _badge;
    final b = request.brief;
    final value = request.status == RequestStatus.pending
        ? 0.0
        : progressValue(request.status);
    // 黒の透過率50%をかぶせるのは、そのユーザーが開けないカード（`locked`）だけ。
    // 担当した編集者の「編集中」のカードは暗転しない。バッジは右上のまま。
    final dim = locked;
    // 情報の1行（ラベルなし）。内容は1行で、あふれたら省略する。
    Widget info(String value) => Padding(
          padding: EdgeInsets.only(top: r.x(2)),
          child: Text(value.isEmpty ? '未設定' : value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style:
                  AppText.noto(r.x(12), weight: FontWeight.w400, height: 1.3)),
        );
    // 人の行（依頼者名・編集担当）。
    Widget person(String label, String value) => Padding(
          padding: EdgeInsets.only(top: r.x(3)),
          child: Row(children: [
            SizedBox(
                width: r.tx(62),
                child: Text(label, style: AppText.noto(r.x(11), height: 1.3))),
            Expanded(
              child: Text(value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.noto(r.x(13), height: 1.3)),
            ),
          ]),
        );
    Widget badge() => Container(
          constraints: BoxConstraints(minWidth: r.x(70), minHeight: r.x(30)),
          padding: EdgeInsets.symmetric(horizontal: r.x(6)),
          decoration: BoxDecoration(
            color: badgeFilled ? badgeColor : AppColors.white,
            border: badgeFilled ? null : Border.all(color: badgeColor),
            borderRadius: BorderRadius.circular(r.x(10)),
          ),
          // 標準は70×30の枠の中央。文字が大きいときは、文字に合わせて広がる。
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Text(badgeText,
                style: AppText.noto(r.x(14),
                    color: badgeFilled
                        ? (badgeColor == AppColors.amber
                            ? PartColors.onAmber
                            : AppColors.on(AppColors.blue))
                        : PartColors.outlinedBadgeText(badgeColor))),
          ),
        );
    return Semantics(
      button: true,
      child: GestureDetector(
        onTap: onTap,
        child: Stack(fit: StackFit.expand, children: [
          Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: AppColors.ink,
              borderRadius: BorderRadius.circular(r.x(10)),
            ),
            child: Column(
              children: [
                // サムネイル：最初に添付された動画または画像。
                SizedBox(
                  height: r.x(160),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      AttachmentThumb(
                          key: ValueKey(request.id),
                          attachment: thumbnailAttachment(request)),
                    ],
                  ),
                ),
                Expanded(
                  child: Container(
                    width: double.infinity,
                    color: AppColors.white,
                    padding: EdgeInsets.all(r.x(5)),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(b.title.isEmpty ? '（題名なし）' : b.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.noto(r.x(12), height: 1.3)),
                        SizedBox(height: r.x(2)),
                        info(request.directUpload ? '直接アップロード' : b.videoType),
                        if (!request.directUpload) info(b.platform),
                        const Spacer(),
                        Text('進捗状況', style: AppText.noto(r.x(12), height: 1.3)),
                        SizedBox(height: r.x(4)),
                        Container(
                          height: r.x(10),
                          alignment: Alignment.centerLeft,
                          decoration: BoxDecoration(
                            color: AppColors.ink.withValues(alpha: 0.85),
                            borderRadius: BorderRadius.circular(r.x(3)),
                          ),
                          child: FractionallySizedBox(
                            widthFactor: value,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: done ? AppColors.blue : AppColors.amber,
                                borderRadius: BorderRadius.circular(r.x(3)),
                              ),
                            ),
                          ),
                        ),
                        SizedBox(height: r.x(2)),
                        person('依頼者名', request.requesterName ?? '未設定'),
                        person(
                            '編集担当',
                            request.editorName ??
                                (request.editorId == null ? '未定' : '決定済')),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (dim)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(r.x(10)),
                  ),
                ),
              ),
            ),
          // バッジは暗転の上、カードの右上に置く。
          Positioned(right: 0, top: 0, child: IgnorePointer(child: badge())),
        ]),
      ),
    );
  }
}
