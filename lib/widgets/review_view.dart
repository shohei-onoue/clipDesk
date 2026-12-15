import 'dart:math' as math;

import 'package:flutter/material.dart' hide Text;

import '../core/app_colors.dart';
import '../core/app_text.dart';
import '../core/app_tokens.dart';
import '../core/night_theme.dart';
import '../core/part_colors.dart';
import '../core/web_platform.dart';
import '../data/services.dart';
import '../domain/request_status.dart';
import '../domain/review_comment.dart';
import '../domain/video_request.dart';
import 'ruby_text.dart';
import 'submission_player.dart';
import 'voice_input.dart';

/// この人が、この版の動画に指示を書けるか：承認を依頼された人で、承認待ちの最新版。
bool canAnnotate(VideoRequest r, String uid, int version) =>
    r.requesterId == uid &&
    r.status == RequestStatus.review &&
    !r.approved &&
    r.submissionCount == version;

/// この人が、この版の指示に「対応済み」を付けられるか：担当の編集者が修正している間。
bool canResolve(VideoRequest r, String uid, int version) =>
    r.editorId == uid &&
    r.requesterId != uid &&
    r.submissionCount == version &&
    (r.status == RequestStatus.revision ||
        (r.status == RequestStatus.needsInfo && r.inquiryFromRevision));

/// 提出された動画を見ながら、時間を指定した指示を書く・読む画面の中身。
/// 動画を全面に出し、操作は動画の上に重ねる。指示の入力と一覧は、動画の下（横に広い画面では右）に開く。
class ReviewView extends StatefulWidget {
  const ReviewView(
      {super.key,
      required this.request,
      required this.uid,
      required this.submission,
      required this.title,
      required this.onClose,
      this.closeIcon = Icons.arrow_back,
      this.closeLabel = '戻る',
      this.notice,
      this.onDocs,
      this.actions,
      this.player});

  final VideoRequest request;
  final String uid;
  final Submission submission;

  /// 上に重ねる題名と、状況を伝える一文。
  final String title;
  final String? notice;

  /// 左上のボタン。
  final VoidCallback onClose;
  final IconData closeIcon;
  final String closeLabel;

  /// 右上の「依頼の詳細」。
  final VoidCallback? onDocs;

  /// 動画の下端に重ねるボタン（修正依頼・承認など）。
  final Widget? actions;

  /// テスト用：再生位置を外から与える。
  final VideoPanelController? player;

  @override
  State<ReviewView> createState() => _ReviewViewState();
}

/// 入力中の指示1件。[editing] があれば、その指示の書き直し。
class _Draft {
  _Draft({required this.start, this.end, this.editing});
  int start;
  int? end;
  final ReviewComment? editing;
}

class _ReviewViewState extends State<ReviewView> {
  late final VideoPanelController _player =
      widget.player ?? VideoPanelController();
  final _playerKey = GlobalKey();
  final _text = TextEditingController();
  final _voice = VoiceInput();
  late var _comments = Services.repo.watchComments(widget.request.id);

  _Draft? _draft;

  /// 指示の一覧を開いているか。修正する編集者には、最初から開いておく。
  late bool _listOpen = _canResolve;
  String? _error;
  bool _saving = false;

  /// 範囲を指定し始めたときの、終了の初期値（開始からの長さ）。
  static const _defaultRange = 5000;

  /// 1点の指示を「今の指示」として強調する時間。
  static const _highlight = 3000;

  @override
  void initState() {
    super.initState();
    _voice.addListener(_onVoice);
  }

  @override
  void didUpdateWidget(covariant ReviewView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.request.id != widget.request.id) {
      _comments = Services.repo.watchComments(widget.request.id);
    }
    // 状態が変わって書けなくなったら、入力欄は閉じる。
    if (_draft != null && !_canAnnotate) {
      _voice.cancel();
      _text.clear();
      _draft = null;
      _error = null;
    }
  }

  void _onVoice() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _voice.removeListener(_onVoice);
    _voice.dispose();
    _text.dispose();
    if (widget.player == null) _player.dispose();
    super.dispose();
  }

  bool get _canAnnotate =>
      canAnnotate(widget.request, widget.uid, widget.submission.version);
  bool get _canResolve =>
      canResolve(widget.request, widget.uid, widget.submission.version);

  /// 再生位置を動画の長さの中に収める。
  int _clamp(int ms) {
    final total = _player.duration.value;
    return ms.clamp(0, total > 0 ? total : math.max(ms, 0)).toInt();
  }

  /// 指示を書き始める。押した瞬間の再生位置で動画を止めて、開始の時間にする。
  Future<void> _stamp() async {
    final at = await _player.pause();
    if (!mounted) return;
    _text.clear();
    setState(() {
      _draft = _Draft(start: at);
      _error = null;
    });
  }

  Future<void> _edit(ReviewComment c) async {
    await _player.pause();
    await _player.seek(c.startMs);
    if (!mounted) return;
    _text.text = c.text;
    setState(() {
      _draft = _Draft(start: c.startMs, end: c.endMs, editing: c);
      _error = null;
    });
  }

  void _close() {
    _voice.cancel();
    _text.clear();
    _draft = null;
    _error = null;
    if (mounted) setState(() {});
  }

  /// 入力の途中で閉じようとしたときは、確かめる。
  Future<void> _confirmDiscard() async {
    final d = _draft;
    if (d == null) return;
    if (_text.text.trim().isEmpty && d.editing == null) return _close();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.ink,
        title: Text('入力中の指示を破棄しますか？', style: AppText.dark(18)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('入力に戻る', style: AppText.dark(14))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('破棄する',
                  style: AppText.dark(14, color: AppColors.amber))),
        ],
      ),
    );
    if (ok == true && mounted) _close();
  }

  /// 開始（[end] が false）か終了を [ms] にする。範囲がひっくり返らないよう、もう一方も動かす。
  void _setTime(int ms, {required bool end}) {
    final d = _draft!;
    final v = _clamp(ms);
    setState(() {
      _error = null;
      if (end) {
        d.end = v;
        if (v <= d.start) d.start = math.max(0, v - 1000);
      } else {
        d.start = v;
        if (d.end != null && d.end! <= v) d.end = _clamp(v + 1000);
      }
    });
    _player.seek(v);
  }

  void _toggleRange(bool on) {
    final d = _draft!;
    setState(() {
      _error = null;
      if (!on) {
        d.end = null;
        return;
      }
      final now = _player.position.value;
      d.end = _clamp(now > d.start ? now : d.start + _defaultRange);
      // 動画の最後で範囲にしたときは、開始を手前へ下げる。
      if (d.end! <= d.start) d.start = math.max(0, d.end! - _defaultRange);
    });
  }

  Future<void> _save() async {
    final d = _draft;
    if (d == null || _saving) return;
    await _voice.stop();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final edited = d.editing;
      if (edited == null) {
        await Services.repo.addComment(
            requestId: widget.request.id,
            uid: widget.uid,
            version: widget.submission.version,
            startMs: d.start,
            endMs: d.end,
            text: _text.text);
      } else {
        await Services.repo.updateComment(
            requestId: widget.request.id,
            uid: widget.uid,
            comment: edited,
            startMs: d.start,
            endMs: d.end,
            text: _text.text);
      }
      if (!mounted) return;
      _saving = false;
      _close();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.toString().startsWith('エラー') ? '$e' : 'エラー：指示を保存できませんでした。$e';
      });
    }
  }

  Future<void> _delete(ReviewComment c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.ink,
        title: Text('指示を削除しますか？', style: AppText.dark(18)),
        content: Text('${c.timeLabel}　${c.text}',
            style: AppText.dark(14, weight: FontWeight.w400)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('キャンセル', style: AppText.dark(14))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('削除する',
                  style: AppText.dark(14, color: AppColors.amber))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _guard(
        () => Services.repo.deleteComment(
            requestId: widget.request.id, uid: widget.uid, comment: c),
        '指示を削除できませんでした');
  }

  Future<void> _guard(Future<void> Function() action, String failed) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('エラー：$failed。$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // 端末の「戻る」では、まず入力欄か一覧を閉じる。
      canPop: _draft == null && !_listOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_draft != null) {
          _confirmDiscard();
        } else {
          setState(() => _listOpen = false);
        }
      },
      child: Theme(
        data: nightTheme,
        child: StreamBuilder<List<ReviewComment>>(
          stream: _comments,
          builder: (context, snap) {
            final comments = [
              for (final c in snap.data ?? const <ReviewComment>[])
                if (c.version == widget.submission.version) c
            ];
            return LayoutBuilder(builder: (context, box) {
              final wide = box.maxWidth >= 720 ||
                  (box.maxWidth >= 560 && box.maxWidth > box.maxHeight * 1.3);
              final Widget? panel = _draft != null
                  ? _composer()
                  : _listOpen
                      ? _list(comments, snap)
                      : null;
              // Flex の先頭を常に動画にして、入力欄の開閉や回転で動画を作り直さない。
              return Flex(
                  direction: wide ? Axis.horizontal : Axis.vertical,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: _video(comments, snap.hasError)),
                    if (panel != null) _sheet(panel, box, wide),
                  ]);
            });
          },
        ),
      ),
    );
  }

  /// 入力欄・一覧を載せる面。動画は隠さず、その分だけ縮める。
  Widget _sheet(Widget child, BoxConstraints box, bool wide) {
    const round = Radius.circular(AppRadius.xl);
    final sheet = Material(
      color: AppColors.ink,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
          borderRadius: wide
              ? const BorderRadius.horizontal(left: round)
              : const BorderRadius.vertical(top: round)),
      child: Padding(padding: const EdgeInsets.all(AppSpace.s3), child: child),
    );
    if (wide) {
      return SizedBox(
          width: math.min(400.0, box.maxWidth * 0.42), child: sheet);
    }
    // 高さが足りない（キーボードが出ている）ときは、入力欄を優先する。
    final tall = box.maxHeight >= 420;
    return _draft != null
        ? ConstrainedBox(
            constraints:
                BoxConstraints(maxHeight: box.maxHeight * (tall ? 0.65 : 0.85)),
            child: sheet)
        : SizedBox(height: box.maxHeight * 0.45, child: sheet);
  }

  /// 動画と、その上に重ねるもの。
  Widget _video(List<ReviewComment> comments, bool failed) {
    final d = _draft;
    final composing = d != null;
    return Material(
      color: Colors.black,
      child: Stack(fit: StackFit.expand, children: [
        VideoPanel(
          key: _playerKey,
          path: widget.submission.path,
          title: widget.title,
          controller: _player,
          immersive: true,
          markers: [
            for (final c in comments)
              if (c.id != d?.editing?.id) (startMs: c.startMs, endMs: c.endMs),
            // 入力中の指示の位置も、バーで確かめられるようにする。
            if (d != null) (startMs: d.start, endMs: d.end),
          ],
          above: composing ? null : _above(comments, failed),
          below: composing || widget.actions == null
              ? null
              : Padding(
                  padding: const EdgeInsets.fromLTRB(
                      AppSpace.s3, 0, AppSpace.s3, AppSpace.s3),
                  child: _center(widget.actions!),
                ),
        ),
        if (!composing)
          Positioned(
              left: 0, right: 0, top: 0, child: _topBar(comments.length)),
      ]),
    );
  }

  /// パソコンの広い画面で、ボタンが横に伸びすぎないようにする。
  Widget _center(Widget child) => Center(
        child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640), child: child),
      );

  Widget _topBar(int count) {
    final fg = AppColors.on(Colors.black);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.black.withValues(alpha: 0.85),
            Colors.black.withValues(alpha: 0.65),
            Colors.black.withValues(alpha: 0),
          ],
          stops: const [0, 0.65, 1],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
            AppSpace.s1, AppSpace.s1, AppSpace.s2, AppSpace.s4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          IconButton(
            tooltip: widget.closeLabel,
            color: fg,
            onPressed: widget.onClose,
            icon: Icon(widget.closeIcon),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: AppSpace.s2),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.dark(16, color: fg)),
                    if (widget.notice != null)
                      Text(widget.notice!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.dark(12,
                              weight: FontWeight.w400, color: fg)),
                  ]),
            ),
          ),
          if (widget.onDocs != null)
            IconButton(
              tooltip: '依頼の詳細を開く',
              color: fg,
              onPressed: widget.onDocs,
              icon: const Icon(Icons.description_outlined),
            ),
          if (count > 0 && !_listOpen)
            TextButton.icon(
              onPressed: () => setState(() => _listOpen = true),
              style: TextButton.styleFrom(
                foregroundColor: fg,
                backgroundColor: Colors.black.withValues(alpha: 0.55),
                minimumSize: const Size(44, 44),
              ),
              icon: const Icon(Icons.format_list_bulleted, size: 20),
              label: Text('指示 $count件', style: AppText.dark(13, color: fg)),
            ),
        ]),
      ),
    );
  }

  /// 再生位置のバーの上に重ねる：今の時間の指示（字幕のように出す）と、指示を書くボタン。
  Widget? _above(List<ReviewComment> comments, bool failed) {
    final fg = AppColors.on(Colors.black);
    final hint = failed
        ? 'エラー：指示を読み込めませんでした。通信を確認して、もう一度開いてください'
        : _canAnnotate && comments.isEmpty
            ? '直してほしい場面で下のボタンを押すと、その時間に指示を書けます。'
            : null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(AppSpace.s3, 0, AppSpace.s3, 0),
      child: _center(
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (!_listOpen) _caption(comments),
        if (hint != null)
          Text(hint,
              textAlign: TextAlign.center,
              style: AppText.dark(12, weight: FontWeight.w400, color: fg)),
        if (_canAnnotate)
          Padding(
            padding: const EdgeInsets.only(top: AppSpace.s2),
            child: _stampButton(),
          ),
      ])),
    );
  }

  /// 再生位置が指示の時間にあるとき、その文章を動画の上に出す。タップで一覧を開く。
  Widget _caption(List<ReviewComment> comments) => ValueListenableBuilder<int>(
        valueListenable: _player.position,
        builder: (context, now, _) {
          ReviewComment? current;
          for (final c in comments) {
            if (_isAt(c, now)) current = c;
          }
          if (current == null) return const SizedBox.shrink();
          final fg = AppColors.on(Colors.black);
          return Material(
            color: Colors.black.withValues(alpha: 0.7),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.md),
              side: BorderSide(color: AppColors.amber),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => setState(() => _listOpen = true),
              child: Padding(
                padding: const EdgeInsets.all(AppSpace.s2),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                          current.resolved
                              ? '${current.timeLabel}　対応済み'
                              : current.timeLabel,
                          style: AppText.dark(12, color: fg)),
                      Text(current.text,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.dark(14,
                              weight: FontWeight.w400, color: fg)),
                    ]),
              ),
            ),
          );
        },
      );

  bool _isAt(ReviewComment c, int now) =>
      now >= c.startMs && now <= (c.endMs ?? c.startMs + _highlight);

  Widget _list(
      List<ReviewComment> comments, AsyncSnapshot<List<ReviewComment>> snap) {
    final done = comments.where((c) => c.resolved).length;
    final showDone =
        _canResolve || (!_canAnnotate && comments.any((c) => c.resolved));
    final note = AppText.dark(13,
        weight: FontWeight.w400,
        color: AppColors.white.withValues(alpha: 0.7),
        height: 1.6);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: Text(
              showDone
                  ? '指示 ${comments.length}件（対応済み $done件）'
                  : '指示 ${comments.length}件',
              style: AppText.dark(14)),
        ),
        IconButton(
          tooltip: '一覧を閉じる',
          onPressed: () => setState(() => _listOpen = false),
          icon: Icon(Icons.close, color: AppColors.white),
        ),
      ]),
      Expanded(
        child: snap.hasError || comments.isEmpty
            ? Center(
                child: Text(
                    snap.hasError
                        ? 'エラー：指示を読み込めませんでした。通信を確認して、もう一度開いてください'
                        : 'この動画に、時間を指定した指示はありません。',
                    textAlign: TextAlign.center,
                    style: note))
            : ValueListenableBuilder<int>(
                valueListenable: _player.position,
                builder: (context, now, _) => ListView.separated(
                  itemCount: comments.length,
                  separatorBuilder: (_, __) =>
                      const SizedBox(height: AppSpace.s2),
                  itemBuilder: (_, i) => _tile(comments[i], now),
                ),
              ),
      ),
    ]);
  }

  /// 「今の時間に指示を書く」。押す時間が分かるように、再生位置も出す。
  Widget _stampButton() => ValueListenableBuilder<int>(
        valueListenable: _player.duration,
        builder: (context, total, _) => ValueListenableBuilder<int>(
          valueListenable: _player.position,
          builder: (context, now, _) => FilledButton.icon(
            onPressed: total > 0 ? _stamp : null,
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.amber,
              foregroundColor: PartColors.onAmber,
              disabledBackgroundColor: Colors.black.withValues(alpha: 0.55),
              disabledForegroundColor: AppColors.on(Colors.black),
              minimumSize: const Size.fromHeight(48),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md)),
            ),
            icon: const Icon(Icons.add_comment_outlined),
            label: Text(
                total > 0 ? '${formatTimecode(now)} に指示を書く' : '動画を読み込んでいます…',
                style: AppText.noto(14,
                    color: total > 0
                        ? PartColors.onAmber
                        : AppColors.on(Colors.black))),
          ),
        ),
      );

  Widget _tile(ReviewComment c, int now) {
    final active = _isAt(c, now);
    final faded = c.resolved ? 0.55 : 1.0;
    return Material(
      color: AppColors.gray,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(
            color: active
                ? AppColors.amber
                : AppColors.white.withValues(alpha: 0.16),
            width: active ? 2 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        // タップで、その時間へ移動して止める。
        onTap: () async {
          await _player.pause();
          await _player.seek(c.startMs);
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
              AppSpace.s2, AppSpace.s1, AppSpace.s1, AppSpace.s2),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: AppSpace.s2,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: AppSpace.s2, vertical: AppSpace.s1),
                      decoration: BoxDecoration(
                        color: AppColors.blue,
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                      ),
                      child: Text(c.timeLabel,
                          style: AppText.noto(13,
                              color: AppColors.on(AppColors.blue))),
                    ),
                    if (c.resolved)
                      Text('対応済み',
                          style: AppText.dark(12, color: AppColors.amber)),
                  ],
                ),
              ),
              if (c.isRange)
                IconButton(
                  tooltip: 'この区間を再生',
                  onPressed: () => _player.playRange(c.startMs, c.endMs!),
                  icon: const Icon(Icons.play_circle_outline),
                ),
              if (_canAnnotate) ...[
                IconButton(
                  tooltip: '指示を直す',
                  onPressed: () => _edit(c),
                  icon: const Icon(Icons.edit_outlined),
                ),
                IconButton(
                  tooltip: '指示を削除',
                  onPressed: () => _delete(c),
                  icon: const Icon(Icons.delete_outline),
                ),
              ],
              if (_canResolve)
                Checkbox(
                  value: c.resolved,
                  semanticLabel: '対応済みにする',
                  activeColor: AppColors.blue,
                  checkColor: AppColors.on(AppColors.blue),
                  onChanged: (v) => _guard(
                      () => Services.repo.setCommentResolved(
                          requestId: widget.request.id,
                          commentId: c.id,
                          resolved: v ?? false),
                      '対応済みを保存できませんでした'),
                ),
            ]),
            Padding(
              padding: const EdgeInsets.only(top: AppSpace.s1),
              child: Text(c.text,
                  style: AppText.dark(14,
                      weight: FontWeight.w400,
                      height: 1.5,
                      color: AppColors.white.withValues(alpha: faded))),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _composer() {
    final d = _draft!;
    final radius = BorderRadius.circular(AppRadius.md);
    final notice = _error ?? _voice.notice;
    return Stack(children: [
      Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
                child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _timeRow('開始', d.start, end: false),
                  if (d.end != null) _timeRow('終了', d.end!, end: true),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    activeTrackColor: AppColors.blue,
                    title: Text('範囲で指定する',
                        style: AppText.dark(14, weight: FontWeight.w400)),
                    value: d.end != null,
                    onChanged: _toggleRange,
                  ),
                  TextField(
                    controller: _text,
                    // スマートフォンのブラウザでは、自動でフォーカスするとキーボードが出なくなる。
                    autofocus: !isMobileWeb,
                    minLines: 2,
                    maxLines: 5,
                    maxLength: maxCommentLength,
                    style:
                        AppText.dark(15, weight: FontWeight.w400, height: 1.5),
                    cursorColor: AppColors.white,
                    decoration: InputDecoration(
                      hintText: '指示を入力（音声でも入力できます）',
                      counterText: '',
                      border: OutlineInputBorder(borderRadius: radius),
                    ),
                  ),
                  if (notice != null)
                    Padding(
                      padding: const EdgeInsets.only(top: AppSpace.s2),
                      child: Text(notice,
                          style: AppText.dark(12,
                              weight: FontWeight.w400, color: AppColors.amber)),
                    ),
                ],
              ),
            )),
            const SizedBox(height: AppSpace.s2),
            Row(children: [
              IconButton.filled(
                tooltip: _voice.listening ? '音声入力をとめる' : '音声で入力する',
                style: IconButton.styleFrom(
                  backgroundColor:
                      _voice.listening ? AppColors.amber : AppColors.blue,
                  foregroundColor: _voice.listening
                      ? PartColors.onAmber
                      : AppColors.on(AppColors.blue),
                  minimumSize: const Size(48, 48),
                ),
                onPressed: _saving ? null : () => _voice.toggle(_text),
                icon: Icon(_voice.listening ? Icons.stop : Icons.mic),
              ),
              const Spacer(),
              TextButton(
                onPressed: _saving ? null : _close,
                style: TextButton.styleFrom(
                    foregroundColor: AppColors.white,
                    minimumSize: const Size(64, 48)),
                child: const Text('キャンセル'),
              ),
              const SizedBox(width: AppSpace.s2),
              FilledButton(
                onPressed: _saving ? null : _save,
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.blue,
                  foregroundColor: AppColors.on(AppColors.blue),
                  minimumSize: const Size(96, 48),
                  shape: RoundedRectangleBorder(borderRadius: radius),
                ),
                child: Text(d.editing == null ? '指示を追加' : '保存する'),
              ),
            ]),
          ]),
      VoiceListeningOverlay(voice: _voice),
    ]);
  }

  /// 「開始 00:12　−1秒　+1秒　今の位置」。
  Widget _timeRow(String label, int ms, {required bool end}) {
    final style = TextButton.styleFrom(
      foregroundColor: AppColors.white,
      minimumSize: const Size(44, 44),
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.s2),
    );
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: AppSpace.s1,
      children: [
        Text('$label ${formatTimecode(ms)}', style: AppText.dark(16)),
        TextButton(
          onPressed: () => _setTime(ms - 1000, end: end),
          style: style,
          child: Text('−1秒', semanticsLabel: '$labelを1秒前へ'),
        ),
        TextButton(
          onPressed: () => _setTime(ms + 1000, end: end),
          style: style,
          child: Text('+1秒', semanticsLabel: '$labelを1秒後へ'),
        ),
        TextButton.icon(
          // 動画を動かしてから押すと、その位置を取り込む。
          onPressed: () async {
            final now = await _player.pause();
            if (mounted && _draft != null) _setTime(now, end: end);
          },
          style: style,
          icon: const Icon(Icons.my_location, size: 18),
          label: Text('今の位置', semanticsLabel: '$labelを再生中の位置にする'),
        ),
      ],
    );
  }
}

/// 提出された動画を開くダイアログ（全画面）。動画を見ながら、指示を読む・書く。
Future<void> showReviewDialog(BuildContext context,
    {required Stream<VideoRequest?> request,
    required VideoRequest initial,
    required String uid,
    required Submission submission}) {
  final version = submission.version;
  return showDialog<void>(
    context: context,
    useSafeArea: false,
    builder: (ctx) => Dialog.fullscreen(
      backgroundColor: Colors.black,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: StreamBuilder<VideoRequest?>(
            stream: request,
            initialData: initial,
            builder: (context, snap) => ReviewView(
              request: snap.data ?? initial,
              uid: uid,
              submission: submission,
              title: version == 1 ? '初稿（v1）' : '修正動画（v$version）',
              closeIcon: Icons.close,
              closeLabel: '閉じる',
              onClose: () => Navigator.of(ctx).pop(),
            ),
          ),
        ),
      ),
    ),
  );
}
