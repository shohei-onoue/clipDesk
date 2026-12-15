import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:url_launcher/url_launcher.dart';

import '../core/app_colors.dart';
import '../core/desktop.dart';
import '../core/app_text.dart';
import '../core/app_tokens.dart';
import '../core/night_theme.dart';
import '../core/responsive.dart';
import '../data/request_repository.dart' show StaffUser;
import '../data/services.dart';
import '../data/storage_service.dart';
import '../domain/brief.dart';
import '../domain/request_status.dart';
import '../domain/review_comment.dart';
import '../domain/staff_access.dart';
import '../domain/video_request.dart';
import '../widgets/app_drawer.dart';
import '../widgets/app_bottom_bar.dart';
import '../widgets/app_header.dart';
import '../widgets/role_builder.dart';
import '../widgets/status_style.dart';
import '../widgets/attachment_thumb.dart';
import '../widgets/hold_to_cancel_button.dart';
import '../widgets/review_view.dart';
import '../widgets/save_menu.dart';
import '../widgets/submission_player.dart';
import '../widgets/video_player_dialog.dart';
import '../widgets/app_icon.dart';
import '../widgets/detail_widgets.dart';
import '../widgets/voice_message_dialog.dart';
import 'inquiry_chat_screen.dart';
import '../widgets/ruby_text.dart';

/// 案件詳細。依頼者は「動画承認」、編集者は「依頼確認／動画アップロード」を
/// この画面から行う（役割と状態で操作を出し分ける）。
class RequestDetailScreen extends StatefulWidget {
  const RequestDetailScreen({super.key, required this.requestId});
  final String requestId;

  @override
  State<RequestDetailScreen> createState() => _RequestDetailScreenState();
}

class _RequestDetailScreenState extends State<RequestDetailScreen> {
  late var _request = Services.repo.watchRequest(widget.requestId);
  String? _accessUid;
  Stream<StaffAccess>? _access;

  /// 全画面と通常の表示を切り替えても、中の状態（処理中の操作など）を作り直さない。
  final _contentKey = GlobalKey();

  @override
  void didUpdateWidget(covariant RequestDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.requestId != oldWidget.requestId) {
      _request = Services.repo.watchRequest(widget.requestId);
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<VideoRequest?>(
      key: ValueKey(widget.requestId),
      stream: _request,
      builder: (context, snap) {
        // 依頼者の動画確認は、動画を全画面で見る。
        final theater = snap.data?.status == RequestStatus.review &&
            snap.data?.requesterId == Services.uid;
        final content = KeyedSubtree(
          key: _contentKey,
          child: RoleBuilder(
            dark: true,
            builder: (context, uid, role) =>
                _buildRequest(context, snap, uid, role),
          ),
        );
        if (theater) {
          return Scaffold(
            backgroundColor: Colors.black,
            body: SafeArea(child: content),
          );
        }
        return Scaffold(
          backgroundColor: AppColors.ink,
          bottomNavigationBar: const AppBottomBar(),
          drawer: const AppDrawer(),
          body: SafeArea(
            child: Column(children: [
              AppHeader(
                title: snap.data?.status == RequestStatus.needsInfo
                    ? '依頼内容'
                    : '依頼確認',
              ),
              Expanded(child: DesktopBody(maxWidth: 820, child: content)),
            ]),
          ),
        );
      },
    );
  }

  Widget _buildRequest(BuildContext context, AsyncSnapshot<VideoRequest?> snap,
      String uid, UserRole role) {
    if (snap.hasError) {
      return const _Notice('エラー：この案件を表示できません。権限を確認してください');
    }
    if (snap.connectionState == ConnectionState.waiting) {
      return Center(child: CircularProgressIndicator(color: AppColors.white));
    }
    final request = snap.data;
    if (request == null) return const _Notice('この案件は見つかりません');
    if (_accessUid != uid) {
      _accessUid = uid;
      _access = Services.repo.watchAccess(uid);
    }
    return StreamBuilder<StaffAccess>(
      key: ValueKey(uid),
      stream: _access,
      builder: (context, snap) {
        final canEdit = snap.data?.canEdit ?? false;
        final effective =
            canEdit && request.requesterId != uid ? UserRole.editor : role;
        return _Body(
          request: request,
          uid: uid,
          role: effective,
          manager: snap.data?.manager ?? false,
        );
      },
    );
  }
}

class _Body extends StatefulWidget {
  const _Body(
      {required this.request,
      required this.uid,
      required this.role,
      this.docsOnly = false,
      this.manager = false});
  final VideoRequest request;

  /// true なら、基本情報と指示書だけを出す（ライブラリの依頼詳細ダイアログ用。添付資料は出さない）。
  final bool docsOnly;
  final bool manager;
  final String uid;
  final UserRole role;

  @override
  State<_Body> createState() => _BodyState();
}

class _BodyState extends State<_Body> {
  bool _busy = false;
  bool _choosingEditor = false;

  VideoRequest get q => widget.request;

  /// 時間を指定した指示（全部の版）。画面の組み替えで購読し直さないように持っておく。
  late final _comments = Services.repo.watchComments(q.id);

  // 問合せ中の依頼者が、ダイアログで直した内容（再送信するまでは画面の中だけ）。
  Brief? _briefEdit;

  /// 問合せチャットで入力して、まだ送信していない回答。
  String? _pendingReply;
  DateTime? _dueEdit;
  Brief get _b => _briefEdit ?? q.brief;
  DateTime? get _due => _dueEdit ?? q.dueDate;

  /// 編集者として見るか。自分が出した依頼は、立場（依頼者／編集者）に関わらず
  /// 依頼者（A）として見る。両方の権限をもつスタッフでも、依頼ごとに画面が切り替わる。
  bool get _isEditor =>
      widget.role == UserRole.editor && q.requesterId != widget.uid;

  /// この依頼を請け負っている編集者が自分か。
  bool get _isAssignee => q.editorId == widget.uid;

  /// 編集者が編集開始・問い合わせをしてよいか：担当がいなければ誰でも、いれば担当本人だけ。
  bool get _canTakeOrAsk => q.editorId == null || _isAssignee;

  /// 添付のファイル名をタップしたときのメニュー（変更・削除）。
  Future<void> _attachmentMenu(Attachment a, Offset at) async {
    final choice = await _pickMenu(at, const ['変更', '削除'], '');
    if (choice == null || !mounted) return;
    final keep = [
      for (final x in q.attachments)
        if (x.path != a.path) x
    ];
    if (choice == '削除') {
      if (keep.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('添付は1件以上必要です。入れ替えるときは「変更」を選んでください')));
        return;
      }
      await _run(
          () => Services.repo
              .updateAttachments(requestId: q.id, uid: widget.uid, keep: keep),
          done: '添付を削除しました');
      return;
    }
    final files = await _pickFiles(single: true);
    if (files.isEmpty || !mounted) return;
    await _run(
        () => Services.repo.updateAttachments(
            requestId: q.id,
            uid: widget.uid,
            keep: keep,
            add: [(file: files.first, kind: a.kind)]),
        done: '添付を変更しました');
  }

  Future<void> _addAttachments() async {
    final files = await _pickFiles();
    if (files.isEmpty || !mounted) return;
    await _run(
        () => Services.repo.updateAttachments(
            requestId: q.id,
            uid: widget.uid,
            keep: q.attachments,
            add: [for (final f in files) (file: f, kind: _kindOf(f.name))]),
        done: '添付を追加しました');
  }

  static String _kindOf(String name) {
    final l = name.toLowerCase();
    return ['.mp4', '.mov', '.m4v', '.webm'].any(l.endsWith)
        ? 'video'
        : 'reference';
  }

  /// ファイルを選ぶ。大きすぎるものは選べない。
  Future<List<UploadFile>> _pickFiles({bool single = false}) async {
    try {
      final List<PlatformFile> picked;
      if (single) {
        final one =
            await FilePicker.pickFile(webOptions: uploadPickerWebOptions);
        picked = [if (one != null) one];
      } else {
        picked = await FilePicker.pickFiles(webOptions: uploadPickerWebOptions);
      }
      final list = [for (final f in picked) await UploadFile.fromPicked(f)];
      final tooBig = list.where((f) => f.size > kMaxFileBytes);
      if (tooBig.isNotEmpty) {
        throw StateError(
            '${tooBig.first.name} は大きすぎます（上限 ${kMaxFileBytes ~/ 1024 ~/ 1024}MB）');
      }
      return list;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('ファイルを選べませんでした：$e')));
      }
      return const [];
    }
  }

  Future<void> _download(String path) async {
    final url = await Services.repo.downloadUrl(path);
    await launchUrl(Uri.parse(url));
  }

  /// 多重操作を防ぎつつ実行し、失敗は画面に出す。
  /// 成功したら true を返す。
  Future<bool> _run(Future<void> Function() action,
      {String? done, VoidCallback? retry}) async {
    if (_busy) return false;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action();
      if (done != null) messenger.showSnackBar(SnackBar(content: Text(done)));
      return true;
    } catch (e) {
      if (mounted) {
        messenger.showSnackBar(SnackBar(
          content: Text(
              retry == null ? '失敗しました：$e' : '動画を提出できませんでした。通信を確認して再試行してください。'),
          action: retry == null
              ? null
              : SnackBarAction(label: '再試行', onPressed: retry),
        ));
      }
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// メッセージ入力（キーボード／音声）。キャンセルや空なら null。
  Future<String?> _askText(String title, String hint,
      {String sendLabel = '送信'}) async {
    final t = await showVoiceMessageDialog(context,
        title: title, hint: hint, sendLabel: sendLabel);
    return t == null || t.isEmpty ? null : t;
  }

  Future<void> _handoffEditor() async {
    final current = q.editorId;
    if (current == null || _busy || _choosingEditor) return;
    final requestId = q.id;
    setState(() => _choosingEditor = true);
    try {
      final candidates = await Services.repo.handoffCandidates(
        currentEditorId: current,
        requesterId: q.requesterId,
      );
      if (!mounted) return;
      if (candidates.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('引き継ぎ先に選べるスタッフがいません。'),
        ));
        return;
      }
      final next = await showDialog<StaffUser>(
        context: context,
        builder: (context) => Theme(
          data: nightTheme,
          child: SimpleDialog(
            title: const Text('新しい編集担当を選ぶ'),
            children: [
              for (final candidate in candidates)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, candidate),
                  child: Text(candidate.name.isEmpty
                      ? candidate.email
                      : candidate.name),
                ),
            ],
          ),
        ),
      );
      if (next == null || !mounted) return;
      final name = next.name.isEmpty ? next.email : next.name;
      final reason = await _askText(
          '$name さんに引き継ぎますか？', '変更理由を500文字以内で入力してください。',
          sendLabel: '担当を変更');
      if (reason == null || !mounted) return;
      if (reason.trim().isEmpty || reason.trim().length > 500) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('変更理由を1〜500文字で入力してください。'),
        ));
        return;
      }
      await _run(
        () => Services.repo.handoffEditor(
          requestId: requestId,
          expectedEditorId: current,
          nextEditorId: next.uid,
          reason: reason,
        ),
        done: '担当を変更し、依頼者と新しい編集担当に通知しました。',
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('エラー：引き継ぎ先を読み込めませんでした。通信を確認してもう一度お試しください。'),
        ));
      }
    } finally {
      if (mounted) setState(() => _choosingEditor = false);
    }
  }

  /// 「その他指示」の表示。以前の方式で書き足された問合せへの回答の行は出さない
  /// （問合せ・回答は、専用の行に表示する）。
  static String _plainNotes(String notes) => notes
      .split('\n')
      .where((l) => !l.trimLeft().startsWith('【問合せへの回答】'))
      .join('\n')
      .trim();

  /// 指示書の各項目。編集できるときは、空の項目も出して内容の右側に編集アイコンを付ける。
  List<Widget> _briefRows(bool editable) {
    final b = _b;
    Widget row(String label, String value, Brief Function(Brief, String) apply,
        {bool multiline = false,
        bool required = false,
        bool always = false,
        List<String>? choices}) {
      if (value.isEmpty && !editable && !always) return const SizedBox.shrink();
      return DetailRow(label, value.isEmpty ? '未設定' : value,
          onEdit: editable
              ? (at) => _editBrief(label, value,
                  at: at,
                  choices: choices,
                  multiline: multiline,
                  required: required,
                  apply: apply)
              : null);
    }

    return [
      // 編集できない人（編集者）にも、依頼者と同じ項目を出す。空のときは「未設定」。
      row('動画の種類', b.videoType, (x, v) => x.copyWith(videoType: v),
          always: true, choices: BriefChoices.videoType),
      row('投稿先', b.platform, (x, v) => x.copyWith(platform: v),
          always: true, choices: BriefChoices.platform),
      row('目的', b.purpose, (x, v) => x.copyWith(purpose: v),
          multiline: true,
          required: true,
          always: true,
          choices: BriefChoices.purpose),
      DetailRow('納品条件', b.deliveryTerms.isEmpty ? '未設定' : b.deliveryTerms,
          onEdit: editable ? _editDelivery : null),
      row('その他指示', _plainNotes(b.otherNotes),
          (x, v) => x.copyWith(otherNotes: v),
          multiline: true, always: true),
      _InquiryHistoryRow(q, asEditor: _isEditor),
      for (var i = 0; i < b.scenes.length; i++) _sceneRow(i, editable),
    ];
  }

  /// 指示書エリアの読み上げ文（エリア内のテキスト全て）。
  String _briefSpeech() {
    final b = _b;
    String v(String x) => x.isEmpty ? '未設定' : x;
    return [
      '指示書',
      '動画の種類、${v(b.videoType)}',
      '投稿先、${v(b.platform)}',
      '目的、${v(b.purpose)}',
      '納品条件、${v(b.deliveryTerms)}',
      'その他指示、${v(_plainNotes(b.otherNotes))}',
      for (var i = 0; i < b.scenes.length; i++)
        '場面${i + 1}、${b.scenes[i].title}。${b.scenes[i].instruction}',
    ].join('。');
  }

  Widget _sceneRow(int i, bool editable) {
    final sc = _b.scenes[i];
    final style = AppText.dark(14, weight: FontWeight.w400);
    Widget field(String text, bool title) => editable
        ? Align(
            alignment: Alignment.centerLeft,
            child: TapEditText(text.isEmpty ? '未設定' : text,
                label: '場面${i + 1}の${title ? '題名' : '指示'}',
                style: style,
                onTap: (_) => _editSceneField(i, title: title)))
        : Text(text, style: style);
    return DetailRow('場面${i + 1}', '',
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [field(sc.title, true), field(sc.instruction, false)]));
  }

  /// 1項目をダイアログ（キーボード／音声入力）で直す。保存すると画面の内容に反映する（再送信まで送信はしない）。
  /// 受付待ちの自分の依頼は、直したらすぐ保存する（受注前の内容編集。通知はしない）。
  /// 問合せ中は、「回答する」で再送信するまで画面の中だけで直す。
  bool get _autoSave =>
      !_isEditor &&
      q.requesterId == widget.uid &&
      q.status == RequestStatus.pending;

  Future<void> _commit({Brief? brief, DateTime? due}) async {
    setState(() {
      if (brief != null) _briefEdit = brief;
      if (due != null) _dueEdit = due;
    });
    if (!_autoSave) return;
    final d = _due;
    if (d == null) return;
    final ok = await _run(
        () => Services.repo.resubmitBrief(
            requestId: q.id, uid: widget.uid, brief: _b, dueDate: d),
        done: '内容を保存しました');
    if (!mounted) return;
    // 保存できたら以降は保存された内容を表示し、失敗したら直す前に戻す。
    setState(() {
      _briefEdit = null;
      _dueEdit = null;
    });
    if (!ok) return;
  }

  Future<void> _editBrief(String label, String current,
      {required Brief Function(Brief, String) apply,
      Offset? at,
      List<String>? choices,
      bool multiline = false,
      bool required = false}) async {
    String? v;
    if (choices != null && at != null) {
      // 選択肢のある項目は、チャットの回答と同じメニューで選ぶ。「その他」は直接入力。
      final picked = await _pickMenu(at, choices, current);
      if (picked == null || !mounted) return;
      v = picked == 'その他'
          ? await _inputText(label, choices.contains(current) ? '' : current)
          : picked;
    } else {
      v = await _inputText(label, current);
    }
    if (v == null || !mounted) return;
    if (required && v.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$labelは入力してください')));
      return;
    }
    await _commit(brief: apply(_b, v));
  }

  /// キーボード／音声で入力するダイアログ。キャンセルは null。
  Future<String?> _inputText(String label, String current) =>
      showVoiceMessageDialog(context,
          title: '$labelを編集',
          hint: '$labelを入力してください',
          sendLabel: '保存',
          initialText: current);

  /// チャットの回答メニューと同じ見た目の選択メニュー。選んだ項目、閉じたら null。
  Future<String?> _pickMenu(Offset at, List<String> options, String current) {
    final screen = MediaQuery.sizeOf(context);
    return showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
          at.dx, at.dy, screen.width - at.dx, screen.height - at.dy),
      color: AppColors.ink,
      shape: RoundedRectangleBorder(
          side: BorderSide(color: AppColors.white.withValues(alpha: 0.16)),
          borderRadius: BorderRadius.circular(10)),
      items: [
        for (final o in options)
          PopupMenuItem<String>(
            value: o,
            child: Row(children: [
              SizedBox(
                  width: 24,
                  child: o == current
                      ? Icon(Icons.check, size: 18, color: AppColors.white)
                      : null),
              Text(o, style: AppText.dark(14, weight: FontWeight.w400)),
            ]),
          ),
      ],
    );
  }

  /// 納品条件（長さ・向き・字幕）。チャットと同じ選択肢を順にメニューで選ぶ。
  Future<void> _editDelivery(Offset at) async {
    final parts = _b.deliveryTerms.split('・');
    final ok = parts.length == 3;
    final length = await _pickMenu(at, BriefChoices.length, ok ? parts[0] : '');
    if (length == null || !mounted) return;
    var len = length;
    if (length == '直接入力') {
      final t = await _inputText('長さ', ok ? parts[0] : '');
      if (t == null || t.isEmpty || !mounted) return;
      len = t;
    }
    final ori =
        await _pickMenu(at, BriefChoices.orientation, ok ? parts[1] : '');
    if (ori == null || !mounted) return;
    final sub = await _pickMenu(at, BriefChoices.subtitle, ok ? parts[2] : '');
    if (sub == null || !mounted) return;
    await _commit(brief: _b.copyWith(deliveryTerms: [len, ori, sub].join('・')));
  }

  Future<void> _editSceneField(int i, {required bool title}) async {
    final sc = _b.scenes[i];
    final v = await showVoiceMessageDialog(context,
        title: '場面${i + 1}の${title ? '題名' : '指示'}を編集',
        hint: '${title ? '題名' : '指示'}を入力してください',
        sendLabel: '保存',
        initialText: title ? sc.title : sc.instruction);
    if (v == null || !mounted) return;
    final scenes = [..._b.scenes];
    scenes[i] = Scene(
        title: title ? v : sc.title, instruction: title ? sc.instruction : v);
    await _commit(brief: _b.copyWith(scenes: scenes));
  }

  Future<void> _editDue([Offset? _]) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final cur = (_due == null || _due!.isBefore(today)) ? today : _due!;
    final d = await showDatePicker(
      context: context,
      initialDate: cur,
      firstDate: today,
      lastDate: today.add(const Duration(days: 365 * 2)),
    );
    if (d == null || !mounted) return;
    await _commit(due: d);
  }

  /// 編集者が依頼者へ問い合わせる。メッセージを入力して送ると、ダッシュボードへ戻る
  /// （フロー図：音声入力 → ダッシュボード）。
  Future<void> _askRequester() async {
    final nav = Navigator.of(context);
    final message = await _askText('依頼者へのメッセージ', '確認したい内容を入力（音声でも入力できます）');
    if (message == null) return;
    final sent = await _run(
        () => Services.repo
            .askForInfo(requestId: q.id, uid: widget.uid, reason: message),
        done: '依頼者へ通知しました');
    if (sent) nav.maybePop();
  }

  /// 問合せ内容の確認と回答は、チャット画面で行う。回答はその他指示の末尾に追記する
  /// （「回答する」で再送信すると、編集者へ届く）。
  Future<void> _answerInquiry(VideoRequest q) async {
    final res = await Navigator.of(context).push<InquiryResult>(
        MaterialPageRoute(
            builder: (_) => InquiryChatScreen(
                request: q,
                brief: _b,
                dueDate: _due,
                initialReply: _pendingReply)));
    if (res == null || !mounted) return;
    if (res.submit) {
      // 送信済み。依頼は受付待ちに戻るので、ダッシュボードへ。
      Navigator.of(context).pushNamedAndRemoveUntil(
          '/home', (route) => route.settings.name == '/menu');
      return;
    }
    // 回答は問合せ履歴に残す。送信するまでは、この画面で控えておく。
    setState(() => _pendingReply = res.reply);
  }

  /// 依頼の取り消し（削除）。確認のあと、承認前の自分の依頼だけ消せる。
  /// 依頼の取り消し（削除）。「依頼取消」ボタンの長押しが完了したときに実行する。
  /// 承認前の自分の依頼だけ消せる。担当の編集者がいれば通知する。
  Future<void> _cancelRequest() async {
    if (!mounted) return;
    final nav = Navigator.of(context);
    await _run(() async {
      await Services.repo.cancelRequest(requestId: q.id, uid: widget.uid);
      // 依頼は削除されたので、ダッシュボードへ戻る。
      nav.pushNamedAndRemoveUntil(
          '/home', (route) => route.settings.name == '/menu');
    }, done: '依頼を取り消しました');
  }

  Future<void> _pickAndSubmit() async {
    final picked = await FilePicker.pickFile(
        type: FileType.video, webOptions: uploadPickerWebOptions);
    if (picked == null) return;
    final file = await UploadFile.fromPicked(picked);
    if (mounted && await _confirmUnresolved()) await _submitPickedVideo(file);
  }

  /// 「対応済み」になっていない指示が残っていたら、そのまま提出するかを確かめる。
  Future<bool> _confirmUnresolved() async {
    if (q.status != RequestStatus.revision) return true;
    var left = 0;
    try {
      final all = await Services.repo.watchComments(q.id).first;
      left = all
          .where((c) => c.version == q.submissionCount && !c.resolved)
          .length;
    } catch (_) {
      // 指示を読めないときは、提出を止めない。
    }
    if (left == 0) return true;
    if (!mounted) return false;
    return _confirm('未対応の指示が$left件あります', 'このまま動画を提出しますか？', '提出する');
  }

  Future<bool> _confirm(String title, String message, String ok) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: AppColors.ink,
          title: Text(title, style: AppText.dark(18)),
          content:
              Text(message, style: AppText.dark(14, weight: FontWeight.w400)),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text('キャンセル', style: AppText.dark(14))),
            TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child:
                    Text(ok, style: AppText.dark(14, color: AppColors.amber))),
          ],
        ),
      ) ??
      false;

  /// 「修正依頼」。時間を指定した指示があれば、まとめて送る（全体への補足は任意）。
  Future<void> _sendRevision(List<ReviewComment> comments) async {
    String? text;
    String? notice;
    if (comments.isEmpty) {
      // 指示がないときは、修正の内容を入力する（問合せと同じ入力ダイアログ）。
      text = await _askText('修正の依頼', '修正してほしい内容を入力（音声でも入力できます）');
    } else {
      final note = await showVoiceMessageDialog(context,
          title: '修正の依頼（指示${comments.length}件）',
          hint: '全体への補足があれば入力（なくても送れます）');
      if (note == null) return;
      text = revisionSummary(comments, note: note);
      // 通知は短くする。内容は、依頼の画面で読む。
      notice = [
        '時間を指定した指示が${comments.length}件あります。',
        if (note.isNotEmpty) note,
      ].join('\n');
    }
    if (text == null || !mounted) return;
    await _run(
        () => Services.repo.requestRevision(
            requestId: q.id,
            uid: widget.uid,
            instruction: text!,
            notice: notice),
        done: '修正指示を送りました');
  }

  Future<void> _approve(List<ReviewComment> comments) async {
    if (comments.isNotEmpty &&
        !await _confirm('指示が${comments.length}件あります',
            '指示を送らずに承認しますか？修正してほしいときは「修正依頼」を選んでください。', '承認する')) {
      return;
    }
    if (!mounted) return;
    var cleaned = true;
    final ok = await _run(
        () async => cleaned =
            await Services.repo.approve(requestId: q.id, uid: widget.uid),
        done: '承認しました。編集者へ通知しました');
    if (ok && !cleaned && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('エラー：添付素材の一部を削除できませんでした。通信を確認して、しばらくしてからお問い合わせください')));
    }
  }

  /// アップロードした本人が、承認前の直接アップロードを取り消す。
  Future<void> _cancelUpload() async {
    if (!await _confirm('アップロードを取り消しますか？', '動画と指示を削除します。元には戻せません。', '取り消す')) {
      return;
    }
    if (!mounted) return;
    final nav = Navigator.of(context);
    await _run(() async {
      await Services.repo.cancelDirectUpload(requestId: q.id, uid: widget.uid);
      nav.pushNamedAndRemoveUntil(
          '/home', (route) => route.settings.name == '/menu');
    }, done: 'アップロードを取り消しました');
  }

  Future<void> _submitPickedVideo(UploadFile file) async {
    if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
    await _run(
      () => Services.repo
          .submitVideo(requestId: q.id, uid: widget.uid, file: file),
      done: '動画を提出しました。依頼者へ確認を依頼しました',
      retry: () => _submitPickedVideo(file),
    );
  }

  /// 画面上部のメッセージ。誰からのメッセージか分かるものは、文の中に名前（○○様）を入れる。
  /// 不特定多数へのもの（「編集者の受注待ちです」など）は、名前を入れない。
  /// 問合せ中の依頼者向けだけ、最新の問合せをした編集者の名前を、問合せの履歴から取る。
  Widget _noticeBar() {
    if (q.status == RequestStatus.needsInfo && !_isEditor) {
      return StreamBuilder<List<Inquiry>>(
        stream: Services.repo.watchInquiries(q.id),
        builder: (context, snap) {
          final list = snap.data ?? const <Inquiry>[];
          return NoticeBar(
              _notice(asker: list.isEmpty ? null : list.last.editorName));
        },
      );
    }
    return NoticeBar(_notice());
  }

  /// 名前があれば「○○様」、なければ [fallback]（「依頼者」「編集者」）。
  static String _honorific(String? name, String fallback) =>
      name == null || name.isEmpty ? fallback : '$name様';

  /// 画面上部のお知らせ。状態を語句で伝える。[asker] は、問合せ中に表示する、問い合わせた編集者の名前。
  String _notice({String? asker}) {
    final editor = _honorific(q.editorName, '編集者');
    final requester = _honorific(q.requesterName, '依頼者');
    switch (q.status) {
      case RequestStatus.pending:
        if (_isEditor && !_canTakeOrAsk) {
          return '$editorが担当しています。';
        }
        // 不特定多数へのメッセージ。依頼者本人と、それ以外で言い方を分ける。
        return !_isEditor && q.requesterId == widget.uid
            ? '編集担当者の受注待ちです。'
            : '編集者の受注待ちです。';
      case RequestStatus.needsInfo:
        if (_isEditor) {
          return '$requesterへ問合せ中です。回答をお待ちください。';
        }
        return '${_honorific(asker, '編集者')}より依頼内容の問い合わせが届いています。';
      case RequestStatus.editing:
        // 受注した編集者本人と、依頼者で言い方を分ける。
        if (q.directUpload) {
          return _isAssignee ? 'あなたがアップロードした編集中の動画です。' : '$editorの編集中の動画です。';
        }
        if (_isEditor && _isAssignee) return 'あなたが受注した案件です。';
        if (!_isEditor && q.requesterId == widget.uid) {
          return '$editorが編集を承諾しました。';
        }
        return '$editorが編集中です。';
      case RequestStatus.review:
        if (q.approved) return '$requesterが承認済みです。編集者の投稿を待っています。';
        return _isEditor
            ? '動画を提出しました。$requesterの確認を待っています。'
            : '$editorよりアップされた動画を確認してください。';
      case RequestStatus.revision:
        // 修正の内容は、提出された動画の行の「！」アイコンから読む。
        return '$requesterより修正依頼が届きました。';
      case RequestStatus.posted:
        return '投稿済みです。';
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = context.r;
    final repo = Services.repo;
    final s = q.status;

    // 納品条件の先頭が長さ（例：「30秒・縦型・字幕あり」）。
    final length = q.brief.deliveryTerms.isEmpty
        ? '未設定'
        : q.brief.deliveryTerms.split('・').first;
    // 編集を開始した編集者のログイン名。古い依頼で名前がないときは語句で示す。
    final editorLabel = q.editorName ?? (q.editorId == null ? '未定' : '決定済');

    // 依頼者本人は、承認前（投稿済みでない）なら依頼を取り消せる。
    final canCancel = !_isEditor &&
        q.requesterId == widget.uid &&
        !q.directUpload &&
        s != RequestStatus.posted &&
        !q.approved;

    // 直接アップロードした本人は、承認前ならアップロードを取り消せる。
    final canCancelUpload = q.directUpload &&
        _isAssignee &&
        s != RequestStatus.posted &&
        !q.approved;

    // 依頼者本人の、問合せ中：画面下の「指示書を修正して再送信」。
    final ownerInquiry = !_isEditor &&
        q.requesterId == widget.uid &&
        s == RequestStatus.needsInfo;

    // 受付待ちの依頼の、画面下のボタン。
    // 編集者：「受注」「問合せ」。依頼者本人：「依頼取消」（内容は各項目をタップして直す）。
    // 問合せ中（担当なし）の編集者は、「問合せ」だけ追加できる（受注は、依頼者の回答後の受付待ちから）。
    final askMore =
        _isEditor && s == RequestStatus.needsInfo && q.editorId == null;
    final intake = _isEditor && s == RequestStatus.pending && _canTakeOrAsk;
    final ownerPending =
        !_isEditor && q.requesterId == widget.uid && s == RequestStatus.pending;

    // 依頼者の動画確認（承認／修正依頼）。Figma の「修正の依頼」欄とボタン2つ。
    final reviewing = !_isEditor &&
        q.requesterId == widget.uid &&
        s == RequestStatus.review &&
        !q.approved;

    final editable = ownerInquiry || ownerPending;
    final videoLayout =
        !_isEditor && q.requesterId == widget.uid && s == RequestStatus.review;
    final Widget infoCard = DetailCard(
        speech: [
          'タイトル、${_b.title}',
          if (!q.directUpload) '納期、${dateText(_due)}',
          if (!q.directUpload) '長さ、$length',
          '担当、$editorLabel',
        ].join('。'),
        children: [
          InfoRow('タイトル', _b.title,
              onEdit: editable
                  ? (_) => _editBrief('タイトル', _b.title,
                      required: true, apply: (b, v) => b.copyWith(title: v))
                  : null),
          // 直接アップロードした動画には、指示書の項目（納期・長さ）がない。
          if (!q.directUpload) ...[
            InfoRow('納期', dateText(_due), onEdit: editable ? _editDue : null),
            InfoRow('長さ', length),
          ],
          InfoRow('担当', editorLabel),
          if (Services.migratedBackend &&
              widget.manager &&
              !widget.docsOnly &&
              q.editorId != null &&
              s != RequestStatus.posted)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _busy || _choosingEditor ? null : _handoffEditor,
                child: Text('担当を引き継ぐ', style: AppText.dark(14)),
              ),
            ),
        ]);
    final Widget briefCard = DetailCard(speech: _briefSpeech(), children: [
      Text('指示書', style: AppText.dark(r.x(16))),
      ..._briefRows(editable),
    ]);
    if (widget.docsOnly) {
      return Column(children: [
        infoCard,
        if (!q.directUpload) ...[SizedBox(height: r.y(10)), briefCard],
      ]);
    }
    final Widget attachCard = q.approved
        ? DetailCard(children: [
            Row(children: [
              Expanded(child: Text('添付資料', style: AppText.dark(r.x(16)))),
            ]),
            Padding(
                padding: EdgeInsets.only(top: r.y(6)),
                child: Text('承認済みのため、添付資料は削除しました。\n承認された動画のみ保管しています。',
                    style: AppText.dark(r.x(14), weight: FontWeight.w400))),
          ])
        : DetailCard(children: [
            // タイトルと同じ行の右端に、資料の追加ボタン（受付待ちの自分の依頼と、動画確認中の自分の依頼）。
            Row(children: [
              Expanded(child: Text('添付資料', style: AppText.dark(r.x(16)))),
              if (ownerPending || reviewing)
                IconButton(
                  tooltip: '資料を追加',
                  onPressed: _busy
                      ? null
                      : () {
                          // 動画確認画面では、この欄は資料のダイアログの中にある。
                          // 追加が済むと一覧が変わるので、ダイアログを閉じてから追加する。
                          if (videoLayout) Navigator.of(context).pop();
                          _addAttachments();
                        },
                  // ダウンロードアイコン（Icons.download）と同じ24px。
                  icon: AppIcon(AppIcons.addCircle,
                      size: 24, color: AppColors.white),
                ),
            ]),
            // ダウンロードは編集者権限のスタッフだけ。それ以外は動画の再生で閲覧する。
            StreamBuilder<StaffAccess>(
              stream: Services.repo.watchAccess(widget.uid),
              builder: (context, snap) {
                final canDownload = snap.data?.canEdit ?? false;
                return Column(children: [
                  for (final a in q.attachments)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      textColor: AppColors.white,
                      iconColor: AppColors.white,
                      leading: InkWell(
                        onTap: () => showAttachmentDialog(context,
                            attachment: a,
                            onDownload:
                                canDownload ? () => _download(a.path) : null),
                        child: switch (attachmentTypeOf(a)) {
                          AttachmentType.video =>
                            const Icon(Icons.play_circle_outline),
                          AttachmentType.image =>
                            const Icon(Icons.image_outlined),
                          AttachmentType.audio =>
                            const Icon(Icons.music_note_outlined),
                          AttachmentType.other => AppIcon(AppIcons.attachFile,
                              size: 24, color: AppColors.white),
                        },
                      ),
                      // 受付待ちの自分の依頼では、ファイル名をタップして「変更」「削除」を選ぶ。
                      title: ownerPending
                          ? Align(
                              alignment: Alignment.centerLeft,
                              child: TapEditText(a.name,
                                  label: '${a.name}を変更・削除',
                                  style:
                                      AppText.dark(14, weight: FontWeight.w400),
                                  onTap: (at) => _attachmentMenu(a, at)),
                            )
                          // 編集できない人にも、同じ文字の形（下線だけ無し）で出す。
                          : Align(
                              alignment: Alignment.centerLeft,
                              child: Text(a.name,
                                  style: AppText.dark(14,
                                      weight: FontWeight.w400)),
                            ),
                      trailing: canDownload
                          ? Builder(
                              // タップで保存先のメニューを開く（端末・Dropbox・Google ドライブ・OneDrive）。
                              builder: (bctx) => IconButton(
                                tooltip: 'ダウンロード（保存先を選ぶ）',
                                color: AppColors.white,
                                icon: const Icon(Icons.download),
                                onPressed: () => showSaveMenu(bctx,
                                    path: a.path, name: a.name),
                              ),
                            )
                          : null,
                      onTap: ownerPending
                          ? null
                          : () => showAttachmentDialog(context,
                              attachment: a,
                              onDownload:
                                  canDownload ? () => _download(a.path) : null),
                    ),
                ]);
              },
            ),
          ]);
    // 依頼者の動画確認の、画面下のボタン：「修正依頼」「承認する」、その下に「依頼を取り消す」。
    final reviewButtons = StreamBuilder<List<ReviewComment>>(
      stream: _comments,
      builder: (context, snap) {
        final comments = [
          for (final c in snap.data ?? const <ReviewComment>[])
            if (c.version == q.submissionCount) c
        ];
        return ActionRow(flexes: [
          2,
          2,
          if (canCancel) 1
        ], children: [
          DetailButton(comments.isEmpty ? '修正依頼' : '修正依頼（${comments.length}）',
              AppColors.white, _busy, () => _sendRevision(comments)),
          DetailButton('承認する', AppColors.blue, _busy, () => _approve(comments)),
          // 幅は 修正依頼：承認する：依頼取消 ＝ 2：2：1（中・大は縦に積む）。
          if (canCancel)
            HoldToCancelButton(busy: _busy, onConfirmed: _cancelRequest),
        ]);
      },
    );

    final list = ListView(
      padding: EdgeInsets.fromLTRB(r.x(14), r.x(16), r.x(14), r.x(16)),
      children: [
        _noticeBar(),
        if (ownerInquiry)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => _answerInquiry(q),
              style: TextButton.styleFrom(
                  foregroundColor: AppColors.white,
                  padding: EdgeInsets.symmetric(
                      horizontal: r.x(4), vertical: r.x(6))),
              child: Text('問合せ内容を確認する',
                  style: AppText.dark(r.x(14),
                          weight: FontWeight.w400, height: 21 / 14)
                      .copyWith(
                          decoration: TextDecoration.underline,
                          decorationColor: AppColors.white)),
            ),
          ),
        SizedBox(height: r.x(16)),
        // 修正する編集者には、時間を指定した指示を先頭に出す。
        if (!videoLayout && s != RequestStatus.posted)
          _InstructionCard(request: q, uid: widget.uid),
        if (!videoLayout) ...[infoCard, SizedBox(height: r.y(10))],
        if (!videoLayout && !q.directUpload) ...[
          briefCard,
          SizedBox(height: r.y(10)),
          attachCard,
        ],
        SizedBox(height: r.y(10)),
        // 提出された動画は、編集者が初稿を提出した以降（初稿確認・修正・投稿済）の画面にだけ出す。
        // 依頼者の動画確認では、上部のプレーヤーで見るため、ここには出さない。
        if (!videoLayout &&
            (s == RequestStatus.review ||
                s == RequestStatus.revision ||
                s == RequestStatus.posted ||
                // 直接アップロードした動画は、編集中でも出す。
                q.directUpload ||
                // 修正の依頼への問合せ中も、修正を依頼された動画と「！」を見られるようにする。
                (s == RequestStatus.needsInfo && q.inquiryFromRevision)))
          _Submissions(request: q, uid: widget.uid),
        if (!videoLayout && canCancel && !ownerPending && !ownerInquiry) ...[
          SizedBox(height: r.x(16)),
          HoldToCancelButton(busy: _busy, onConfirmed: _cancelRequest),
        ],
        if (canCancelUpload)
          Align(
            alignment: Alignment.center,
            child: TextButton.icon(
              onPressed: _busy ? null : _cancelUpload,
              style: TextButton.styleFrom(
                  foregroundColor: AppColors.white,
                  minimumSize: const Size(44, 44)),
              icon: const Icon(Icons.delete_outline),
              label: const Text('アップロードを取り消す'),
            ),
          ),
      ],
    );
    if (videoLayout) {
      // 依頼者の動画確認：動画の再生エリアを、メッセージとボタンの間いっぱいに広げる（画面を開いたあとに再生）。
      // 基本情報・指示書・添付資料は、右下の資料アイコンから開くダイアログにまとめる。
      void openDocs() => showDialog<void>(
            context: context,
            builder: (ctx) => _DocsDialog(children: [
              infoCard,
              if (!q.directUpload) ...[
                SizedBox(height: r.y(10)),
                briefCard,
                SizedBox(height: r.y(10)),
                attachCard,
              ],
            ]),
          );
      void back() => AppHeader.back(context);
      final title = q.brief.title.isEmpty ? '（題名なし）' : q.brief.title;
      // 動画がまだ出せないときも、戻る・ボタンは使えるようにする。
      return SubmissionPlayer(
          request: q,
          emptyBuilder: (context, message) => Column(children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: IconButton(
                    tooltip: '戻る',
                    color: AppColors.on(Colors.black),
                    onPressed: back,
                    icon: const Icon(Icons.arrow_back),
                  ),
                ),
                Expanded(
                  child: Center(
                      child: Text(message,
                          style: AppText.dark(14,
                              weight: FontWeight.w400,
                              color: AppColors.on(Colors.black)))),
                ),
                if (reviewing)
                  Padding(
                    padding: const EdgeInsets.all(AppSpace.s3),
                    child: reviewButtons,
                  ),
              ]),
          pickedBuilder: (context, submission) => ReviewView(
                key: ValueKey(submission.path),
                request: q,
                uid: widget.uid,
                submission: submission,
                title: title,
                notice: _notice(),
                onClose: back,
                onDocs: openDocs,
                actions: reviewing ? reviewButtons : null,
              ));
    }
    if (ownerInquiry) {
      return Column(children: [
        Expanded(child: list),
        Padding(
          padding: EdgeInsets.fromLTRB(r.x(14), r.x(8), r.x(14), r.x(12)),
          child: DetailButton(
              '回答する', AppColors.blue, _busy, () => _answerInquiry(q)),
        ),
      ]);
    }
    if (ownerPending) {
      return Column(children: [
        Expanded(child: list),
        Padding(
          padding: EdgeInsets.fromLTRB(r.x(14), r.x(8), r.x(14), r.x(12)),
          child: ActionRow(children: [
            HoldToCancelButton(busy: _busy, onConfirmed: _cancelRequest),
          ]),
        ),
      ]);
    }
    // 受注した編集者本人の、承認済み：画面下の「投稿完了にする」。
    final post =
        _isEditor && _isAssignee && s == RequestStatus.review && q.approved;
    if (post) {
      return Column(children: [
        Expanded(child: list),
        Padding(
          padding: EdgeInsets.fromLTRB(r.x(14), r.x(8), r.x(14), r.x(12)),
          child: DetailButton(
              '投稿完了にする',
              AppColors.blue,
              _busy,
              () => _run(
                  () => repo.markPosted(requestId: q.id, uid: widget.uid),
                  done: '投稿済にしました')),
        ),
      ]);
    }
    // 受注した編集者本人の、編集中・修正中：画面下の「動画を提出」。
    final submit = _isEditor &&
        _isAssignee &&
        (s == RequestStatus.editing || s == RequestStatus.revision);
    if (submit) {
      return Column(children: [
        Expanded(child: list),
        Padding(
          padding: EdgeInsets.fromLTRB(r.x(14), r.x(8), r.x(14), r.x(12)),
          child: ActionRow(children: [
            // 修正の依頼の内容は、問合せで確認できる（新規依頼の問合せと同じ流れ）。
            // 直接アップロードには指示書がないので、問合せは出さない。
            if (s == RequestStatus.revision && !q.directUpload)
              DetailButton('問合せ', AppColors.white, _busy, _askRequester),
            DetailButton('動画を提出', AppColors.blue, _busy, _pickAndSubmit),
          ]),
        ),
      ]);
    }
    if (!intake && !askMore) return list;
    return Column(children: [
      Expanded(child: list),
      Padding(
        padding: EdgeInsets.fromLTRB(r.x(14), r.x(8), r.x(14), r.x(12)),
        child: ActionRow(children: [
          if (intake)
            DetailButton(
                '受注',
                AppColors.blue,
                _busy,
                () => _run(
                    () => repo.startEditing(requestId: q.id, uid: widget.uid),
                    done: '受注しました。編集を担当します')),
          DetailButton('問合せ', AppColors.white, _busy, _askRequester),
        ]),
      ),
    ]);
  }
}

/// 時間を指定した指示の件数と、動画を見ながら確認する入口。指示がなければ何も出さない。
/// 依頼者が送る前（承認待ち）の指示は、書いている本人の画面にだけ出る。
class _InstructionCard extends StatefulWidget {
  const _InstructionCard({required this.request, required this.uid});
  final VideoRequest request;
  final String uid;

  @override
  State<_InstructionCard> createState() => _InstructionCardState();
}

class _InstructionCardState extends State<_InstructionCard> {
  VideoRequest get request => widget.request;
  String get uid => widget.uid;

  /// この部品だけで購読する（画面の下のボタンと共有すると、付け替えたときに値が届かない）。
  late final _comments = Services.repo.watchComments(request.id);

  @override
  Widget build(BuildContext context) {
    final r = context.r;
    // 送る前の指示は、相手には見せない。
    if (request.status == RequestStatus.review && !request.approved) {
      return const SizedBox.shrink();
    }
    return StreamBuilder<List<ReviewComment>>(
      stream: _comments,
      builder: (context, snap) {
        final list = [
          for (final c in snap.data ?? const <ReviewComment>[])
            if (c.version == request.submissionCount) c
        ];
        if (list.isEmpty) return const SizedBox.shrink();
        final done = list.where((c) => c.resolved).length;
        return Padding(
          padding: EdgeInsets.only(bottom: r.y(10)),
          child: DetailCard(children: [
            Text('時間を指定した指示', style: AppText.dark(r.x(16))),
            const SizedBox(height: AppSpace.s2),
            Text('指示 ${list.length}件（対応済み $done件）',
                style: AppText.dark(r.x(14), weight: FontWeight.w400)),
            const SizedBox(height: AppSpace.s3),
            DetailButton('動画を見ながら確認する', AppColors.blue, false, () async {
              final subs =
                  await Services.repo.watchSubmissions(request.id).first;
              if (!context.mounted) return;
              for (final s in subs) {
                if (s.version == request.submissionCount) {
                  await showReviewDialog(context,
                      request: Services.repo.watchRequest(request.id),
                      initial: request,
                      uid: uid,
                      submission: s);
                  return;
                }
              }
            }),
          ]),
        );
      },
    );
  }
}

/// 「問合せ履歴」の行。「履歴を見る」をタップすると、問合せと回答をチャットの形で見られる。
class _InquiryHistoryRow extends StatelessWidget {
  const _InquiryHistoryRow(this.request, {required this.asEditor});
  final VideoRequest request;
  final bool asEditor;

  @override
  Widget build(BuildContext context) => DetailRow('問合せ履歴', '',
      child: Align(
        alignment: Alignment.centerLeft,
        child: TapEditText('履歴を見る',
            label: '問合せ履歴を見る',
            style: AppText.dark(14, weight: FontWeight.w400),
            onTap: (_) => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => InquiryHistoryScreen(
                    request: request, asEditor: asEditor)))),
      ));
}

class _Submissions extends StatelessWidget {
  const _Submissions({required this.request, required this.uid});
  final VideoRequest request;
  final String uid;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<StaffAccess>(
      stream: Services.repo.watchAccess(uid),
      builder: (context, accessSnap) => _list(context, accessSnap.data),
    );
  }

  Widget _list(BuildContext context, StaffAccess? access) {
    final r = context.r;
    return StreamBuilder<List<Submission>>(
      stream: Services.repo.watchSubmissions(request.id),
      builder: (context, snap) {
        // 承認後は、承認された動画だけが残っている。
        final subs = [
          for (final s in snap.data ?? const <Submission>[])
            if (!request.approved || s.version == request.approvedVersion) s
        ];
        return StreamBuilder<Map<int, String>>(
            stream: Services.repo.watchRevisions(request.id),
            builder: (context, revSnap) {
              final revisions = revSnap.data ?? const <int, String>{};
              return StreamBuilder<List<ReviewComment>>(
                  stream: Services.repo.watchComments(request.id),
                  builder: (context, noteSnap) {
                    final counts = <int, int>{};
                    for (final c in noteSnap.data ?? const <ReviewComment>[]) {
                      counts[c.version] = (counts[c.version] ?? 0) + 1;
                    }
                    return _card(context, r, access, subs, revisions, counts);
                  });
            });
      },
    );
  }

  Widget _card(BuildContext context, Responsive r, StaffAccess? access,
      List<Submission> subs, Map<int, String> revisions, Map<int, int> counts) {
    {
      {
        return DetailCard(children: [
          Text('提出された動画', style: AppText.dark(r.x(16))),
          if (subs.isEmpty)
            Padding(
                padding: EdgeInsets.only(top: r.y(6)),
                child: Text('まだ提出されていません',
                    style: AppText.dark(r.x(14), weight: FontWeight.w400))),
          for (final s in subs.reversed)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              textColor: AppColors.white,
              iconColor: AppColors.white,
              leading: const Icon(Icons.play_circle_outline),
              title: Text('${s.version == 1 ? '初稿' : '修正動画'}（v${s.version}）',
                  style: AppText.dark(14, weight: FontWeight.w400)),
              subtitle: Text(
                  counts[s.version] == null
                      ? s.name
                      : '指示${counts[s.version]}件・${s.name}',
                  style: AppText.dark(12,
                      weight: FontWeight.w400,
                      color: AppColors.white.withValues(alpha: 0.7))),
              // 修正の依頼があった動画には、ダウンロードの左に「！」。完成品のダウンロードは依頼者権限のスタッフだけ。
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                // 承認された動画には、blue の「承認済み」バッジ。題名と動画名の2行分の高さ。
                if (s.version == request.approvedVersion)
                  Container(
                    height: 40,
                    margin: const EdgeInsets.only(right: 4),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors.blue,
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                    ),
                    child: Text('承認済み',
                        style: AppText.noto(12, color: AppColors.white)),
                  ),
                if ((revisions[s.version] ?? '').isNotEmpty)
                  IconButton(
                    tooltip: '修正の依頼を読む',
                    color: AppColors.amber,
                    icon: const Icon(Icons.warning_amber_rounded),
                    onPressed: () =>
                        _showRevision(context, revisions[s.version]!),
                  ),
                if (access?.canRequest ?? false)
                  Builder(
                    builder: (bctx) => GestureDetector(
                      onLongPress: () =>
                          showSaveMenu(bctx, path: s.path, name: s.name),
                      child: IconButton(
                        tooltip: 'ダウンロード（長押しで保存先を選ぶ）',
                        color: AppColors.white,
                        icon: const Icon(Icons.download),
                        onPressed: () =>
                            saveToDevice(bctx, path: s.path, name: s.name),
                      ),
                    ),
                  ),
              ]),
              onTap: () => showReviewDialog(context,
                  request: Services.repo.watchRequest(request.id),
                  initial: request,
                  uid: uid,
                  submission: s),
            ),
        ]);
      }
    }
  }

  /// 修正の依頼の内容を、ダイアログで読む。
  void _showRevision(BuildContext context, String text) {
    final who = request.requesterName;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.ink,
        title: Text(who == null ? '修正の依頼' : '$who様からの修正の依頼',
            style: AppText.dark(18)),
        // メッセージの表示エリア：背景は白、文字は ink。
        content: Container(
          width: double.maxFinite,
          constraints: const BoxConstraints(maxHeight: 280),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppColors.white,
            borderRadius: BorderRadius.circular(AppRadius.md),
          ),
          child: SingleChildScrollView(
            child: Text(text,
                style: AppText.dark(15,
                    weight: FontWeight.w400,
                    height: 1.5,
                    color: AppColors.ink)),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child:
                  Text('閉じる', style: AppText.dark(14, color: AppColors.white))),
        ],
      ),
    );
  }
}

/// 中央に置く短い案内（ダーク背景用）。
class _Notice extends StatelessWidget {
  const _Notice(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(text,
              textAlign: TextAlign.center,
              style: AppText.dark(14, weight: FontWeight.w400)),
        ),
      );
}

/// ライブラリの動画から開く、依頼詳細のダイアログ。基本情報と指示書だけを出す
/// （承認後に添付資料は削除されているので、添付資料は出さない）。
Future<void> showRequestDocsDialog(BuildContext context,
    {required VideoRequest request,
    required String uid,
    required UserRole role}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _DocsDialog(children: [
      _Body(request: request, uid: uid, role: role, docsOnly: true)
    ]),
  );
}

/// 依頼の資料（基本情報・指示書・添付資料）をまとめて見るダイアログ。
class _DocsDialog extends StatelessWidget {
  const _DocsDialog({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    return Dialog(
      backgroundColor: AppColors.ink,
      insetPadding: const EdgeInsets.all(16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: BoxConstraints(
            maxWidth: screen.width < 560 ? screen.width : 480,
            maxHeight: screen.height * 0.85),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 8, 0),
            child: Row(children: [
              Expanded(child: Text('依頼の資料', style: AppText.dark(18))),
              IconButton(
                tooltip: '閉じる',
                onPressed: () => Navigator.of(context).pop(),
                icon: Icon(Icons.close, color: AppColors.white),
              ),
            ]),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Column(children: children),
            ),
          ),
        ]),
      ),
    );
  }
}
