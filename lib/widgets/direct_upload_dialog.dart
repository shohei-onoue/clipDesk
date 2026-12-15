import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart' hide Text;

import '../core/app_colors.dart';
import '../core/app_text.dart';
import '../core/night_theme.dart';
import '../core/responsive.dart';
import '../data/request_repository.dart' show StaffUser;
import '../data/services.dart';
import '../data/storage_service.dart';
import 'ruby_text.dart';

/// 端末から動画を1本選ぶ。選ばなければ null。テストで差し替える。
@visibleForTesting
Future<UploadFile?> Function() pickDirectVideo = () async {
  final f = await FilePicker.pickFile(
      type: FileType.video, webOptions: uploadPickerWebOptions);
  return f == null ? null : UploadFile.fromPicked(f);
};

/// 依頼のない動画を、状態と承認する人を指定してアップロードするダイアログ。追加できたら true。
Future<bool> showDirectUploadDialog(BuildContext context,
    {required String uid}) async {
  final added = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _DirectUploadDialog(uid: uid),
  );
  return added ?? false;
}

class _DirectUploadDialog extends StatefulWidget {
  const _DirectUploadDialog({required this.uid});
  final String uid;

  @override
  State<_DirectUploadDialog> createState() => _DirectUploadDialogState();
}

class _DirectUploadDialogState extends State<_DirectUploadDialog> {
  /// 失敗して押し直しても、追加は1件になるよう、最初に1回だけ採番する。
  late final _requestId = Services.repo.newRequestId();
  late Future<List<StaffUser>> _candidates = _loadCandidates();
  final _title = TextEditingController();
  StaffUser? _reviewer;
  bool _askReview = true;
  UploadFile? _file;
  bool _busy = false;
  String? _error;

  Future<List<StaffUser>> _loadCandidates() => Services.repo
      .reviewerCandidates(widget.uid, directory: Services.migratedBackend);

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    try {
      final file = await pickDirectVideo();
      if (!mounted || file == null) return;
      setState(() {
        _error = null;
        if (!isVideoFileName(file.name)) {
          _error = 'エラー：動画ではありません。mp4・mov・m4v・webm の動画を選んでください';
        } else if (file.size > kMaxFileBytes) {
          _error = 'エラー：ファイルが大きすぎます。'
              '${kMaxFileBytes ~/ 1024 ~/ 1024}MBまでの動画を選んでください';
        } else {
          _file = file;
          if (_title.text.trim().isEmpty) {
            _title.text = file.name.replaceFirst(RegExp(r'\.[^.]+$'), '');
          }
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() => _error = 'エラー：動画を選べませんでした（$e）。もう一度お試しください');
      }
    }
  }

  Future<void> _submit() async {
    final file = _file;
    final reviewer = _reviewer;
    final missing = file == null
        ? '動画が選ばれていません。動画を選んでください'
        : _title.text.trim().isEmpty
            ? '動画タイトルが未入力です。入力してください'
            : reviewer == null
                ? '承認する人が未選択です。選んでください'
                : null;
    if (file == null || reviewer == null || missing != null) {
      setState(() => _error = 'エラー：$missing');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await Services.repo.createDirectUpload(
        requestId: _requestId,
        uid: widget.uid,
        title: _title.text,
        reviewerId: reviewer.uid,
        reviewerName: _nameOf(reviewer),
        askReview: _askReview,
        file: file,
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'エラー：アップロードできませんでした（$e）。通信を確認して、もう一度お試しください';
        });
      }
    }
  }

  static String _nameOf(StaffUser u) =>
      u.name.isEmpty ? (u.email.isEmpty ? '（名前なし）' : u.email) : u.name;

  Widget _reviewerField(TextStyle note) => FutureBuilder<List<StaffUser>>(
        future: _candidates,
        builder: (context, snap) {
          if (snap.hasError) {
            return Column(children: [
              Text('エラー：スタッフを読み込めませんでした。通信を確認してください', style: note),
              TextButton(
                onPressed: () =>
                    setState(() => _candidates = _loadCandidates()),
                child: const Text('再試行'),
              ),
            ]);
          }
          final list = snap.data;
          if (list == null) return const LinearProgressIndicator();
          if (list.isEmpty) {
            return Text('承認を頼めるスタッフがいません。スタッフを招待してください。', style: note);
          }
          return DropdownButtonFormField<String>(
            initialValue: _reviewer?.uid,
            isExpanded: true,
            dropdownColor: AppColors.ink,
            decoration: const InputDecoration(
                labelText: '承認する人', border: OutlineInputBorder()),
            items: [
              for (final u in list)
                DropdownMenuItem(
                    value: u.uid,
                    child: Text(_nameOf(u), overflow: TextOverflow.ellipsis)),
            ],
            onChanged: _busy
                ? null
                : (id) => _reviewer = list.firstWhere((u) => u.uid == id),
          );
        },
      );

  @override
  Widget build(BuildContext context) {
    final r = context.r;
    // 入力欄の間隔。文字が大きいときは、枠の上の見出しが重ならないよう広げる。
    final gap = r.large ? r.tx(12) : r.y(12);
    final note = AppText.dark(14,
        weight: FontWeight.w400,
        color: AppColors.white.withValues(alpha: 0.7),
        height: 1.5);
    Widget status(bool value, String label, String hint) => RadioListTile<bool>(
          value: value,
          dense: true,
          contentPadding: EdgeInsets.zero,
          activeColor: AppColors.blue,
          title: Text(label, style: AppText.dark(14)),
          subtitle: Text(hint, style: note),
        );
    return PopScope(
      // アップロード中は、閉じられないようにする。
      canPop: !_busy,
      child: Theme(
        data: nightTheme,
        child: AlertDialog(
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          backgroundColor: AppColors.ink,
          shape: RoundedRectangleBorder(
              side: BorderSide(color: AppColors.white.withValues(alpha: 0.16)),
              borderRadius: BorderRadius.circular(r.x(15))),
          title: Text('動画を直接アップロード', style: AppText.dark(16)),
          scrollable: true,
          content: SizedBox(
            width: r.x(340),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                OutlinedButton.icon(
                  onPressed: _busy ? null : _pick,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.white,
                    side: BorderSide(
                        color: AppColors.white.withValues(alpha: 0.55)),
                    minimumSize: const Size(96, 44),
                  ),
                  icon: const Icon(Icons.video_file_outlined),
                  label: Text(_file == null ? '動画を選ぶ' : '動画を選び直す'),
                ),
                SizedBox(height: r.y(4)),
                Text(_file?.name ?? '動画は選ばれていません',
                    ruby: _file == null, style: note),
                SizedBox(height: gap + r.y(4)),
                TextField(
                  controller: _title,
                  enabled: !_busy,
                  decoration: const InputDecoration(
                      labelText: '動画タイトル', border: OutlineInputBorder()),
                ),
                SizedBox(height: gap),
                _reviewerField(note),
                SizedBox(height: gap),
                Text('状態', style: AppText.dark(14)),
                RadioGroup<bool>(
                  groupValue: _askReview,
                  onChanged: (v) {
                    if (!_busy) setState(() => _askReview = v ?? true);
                  },
                  child: Column(children: [
                    status(true, '承認を依頼する', '承認する人へ通知します。'),
                    status(false, '編集中', 'ダッシュボードに出すだけで、通知はしません。'),
                  ]),
                ),
                if (_busy) ...[
                  SizedBox(height: r.y(16)),
                  const LinearProgressIndicator(),
                  SizedBox(height: r.y(8)),
                  Text('アップロードしています。画面を閉じずにお待ちください。', style: note),
                ],
                if (_error != null) ...[
                  SizedBox(height: r.y(12)),
                  Text(_error!,
                      style: AppText.dark(13,
                          weight: FontWeight.w400, color: AppColors.amber)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: _busy ? null : () => Navigator.of(context).pop(false),
              style: TextButton.styleFrom(
                  foregroundColor: AppColors.white,
                  minimumSize: const Size(64, 44)),
              child: const Text('キャンセル'),
            ),
            FilledButton(
              onPressed: _busy ? null : _submit,
              style: FilledButton.styleFrom(
                  backgroundColor: AppColors.blue,
                  foregroundColor: AppColors.on(AppColors.blue),
                  minimumSize: const Size(96, 44)),
              child: const Text('アップロード'),
            ),
          ],
        ),
      ),
    );
  }
}
