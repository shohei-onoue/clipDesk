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
/// 上に動画（バーに指示の位置）、下に指示の一覧。横に広い画面では左右に並べる。
class ReviewView extends StatefulWidget {
  const ReviewView(
      {super.key,
      required this.request,
      required this.uid,
      required this.submission,
      this.onDocs,
      this.onComposing,
      this.player});

  final VideoRequest request;
  final String uid;
  final Submission submission;

  /// 動画の操作列の「依頼の詳細」。
  final VoidCallback? onDocs;

  /// 指示の入力を始めた・終えたとき（周りのボタンを隠して、入力欄を広く使うため）。
  final ValueChanged<bool>? onComposing;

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
    if (_draft != null && !_canAnnotate) _close();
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
    widget.onComposing?.call(true);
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
    widget.onComposing?.call(true);
  }

  void _close() {
    _voice.cancel();
    _text.clear();
    _draft = null;
    _error = null;
    // 画面の組み立て中にも呼ばれるため、親への通知は次のコマで行う。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onComposing?.call(false);
    });
    if (mounted) setState(() {});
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
    return Theme(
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
            final video = _video(comments, box, wide);
            final panel = _panel(comments, snap);
            if (wide) {
              return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(flex: 3, child: video),
                    const SizedBox(width: AppSpace.s3),
                    Expanded(flex: 2, child: panel),
                  ]);
            }
            // 縦に並べるとき：動画は高さの約半分。入力中は、入力欄のために少し低くする。
            final share = _draft == null ? 0.52 : 0.42;
            final height = math.min(
                box.maxHeight * 0.75, math.max(190.0, box.maxHeight * share));
            return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(height: height, child: video),
                  const SizedBox(height: AppSpace.s2),
                  Expanded(child: panel),
                ]);
          });
        },
      ),
    );
  }

  Widget _video(List<ReviewComment> comments, BoxConstraints box, bool wide) {
    final title = widget.request.brief.title;
    final d = _draft;
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: Material(
        color: Colors.black,
        child: VideoPanel(
          key: _playerKey,
          path: widget.submission.path,
          title: title.isEmpty ? '（題名なし）' : title,
          onDocs: widget.onDocs,
          controller: _player,
          showTitle: d == null && (wide || box.maxHeight >= 420),
          markers: [
            for (final c in comments)
              if (c.id != d?.editing?.id) (startMs: c.startMs, endMs: c.endMs),
            // 入力中の指示の位置も、バーで確かめられるようにする。
            if (d != null) (startMs: d.start, endMs: d.end),
          ],
        ),
      ),
    );
  }

  Widget _panel(
      List<ReviewComment> comments, AsyncSnapshot<List<ReviewComment>> snap) {
    if (_draft != null) return _composer();
    final done = comments.where((c) => c.resolved).length;
    final showDone =
        _canResolve || (!_canAnnotate && comments.any((c) => c.resolved));
    final note = AppText.dark(13,
        weight: FontWeight.w400,
        color: AppColors.white.withValues(alpha: 0.7),
        height: 1.6);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (_canAnnotate) _stampButton(),
      if (comments.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: AppSpace.s2),
          child: Text(
              showDone
                  ? '指示 ${comments.length}件（対応済み $done件）'
                  : '指示 ${comments.length}件',
              style: AppText.dark(14)),
        ),
      Expanded(
        child: snap.hasError
            ? Center(
                child: Text('エラー：指示を読み込めませんでした。通信を確認して、もう一度開いてください',
                    textAlign: TextAlign.center, style: note))
            : comments.isEmpty
                ? Center(
                    child: SingleChildScrollView(
                      child: Text(
                          _canAnnotate
                              ? '直してほしい場面で上のボタンを押すと、その時間に指示を書けます。\n書いた指示は「修正依頼」でまとめて送ります。'
                              : 'この動画に、時間を指定した指示はありません。',
                          textAlign: TextAlign.center,
                          style: note),
                    ),
                  )
                : ValueListenableBuilder<int>(
                    valueListenable: _player.position,
                    builder: (context, now, _) => ListView.separated(
                      padding:
                          const EdgeInsets.symmetric(vertical: AppSpace.s2),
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
              minimumSize: const Size.fromHeight(48),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md)),
            ),
            icon: const Icon(Icons.add_comment_outlined),
            label: Text(
                total > 0 ? '${formatTimecode(now)} に指示を書く' : '動画を読み込んでいます…',
                style: AppText.noto(14, color: PartColors.onAmber)),
          ),
        ),
      );

  Widget _tile(ReviewComment c, int now) {
    final active =
        now >= c.startMs && now <= (c.endMs ?? c.startMs + _highlight);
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
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(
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
                style: AppText.dark(15, weight: FontWeight.w400, height: 1.5),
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
  return showDialog<void>(
    context: context,
    builder: (_) => Dialog.fullscreen(
      backgroundColor: AppColors.ink,
      child: _ReviewDialog(
          request: request, initial: initial, uid: uid, submission: submission),
    ),
  );
}

class _ReviewDialog extends StatefulWidget {
  const _ReviewDialog(
      {required this.request,
      required this.initial,
      required this.uid,
      required this.submission});
  final Stream<VideoRequest?> request;
  final VideoRequest initial;
  final String uid;
  final Submission submission;

  @override
  State<_ReviewDialog> createState() => _ReviewDialogState();
}

class _ReviewDialogState extends State<_ReviewDialog> {
  bool _composing = false;

  /// 入力の途中で閉じようとしたときは、確かめる。
  Future<void> _confirmDiscard() async {
    final nav = Navigator.of(context);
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
    if (ok == true && mounted) {
      setState(() => _composing = false);
      nav.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final version = widget.submission.version;
    return PopScope(
      canPop: !_composing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmDiscard();
      },
      child: Scaffold(
        backgroundColor: AppColors.ink,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
                AppSpace.s3, 0, AppSpace.s3, AppSpace.s3),
            child: Column(children: [
              Row(children: [
                Expanded(
                  child: Text(version == 1 ? '初稿（v1）' : '修正動画（v$version）',
                      style: AppText.dark(16)),
                ),
                IconButton(
                  tooltip: '閉じる',
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: Icon(Icons.close, color: AppColors.white),
                ),
              ]),
              Expanded(
                child: StreamBuilder<VideoRequest?>(
                  stream: widget.request,
                  initialData: widget.initial,
                  builder: (context, snap) => ReviewView(
                    request: snap.data ?? widget.initial,
                    uid: widget.uid,
                    submission: widget.submission,
                    onComposing: (v) {
                      if (mounted) setState(() => _composing = v);
                    },
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
