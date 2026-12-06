import 'dart:async';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart' show CupertinoPicker;
import 'package:flutter/material.dart' hide Text;

import '../core/app_colors.dart';
import '../core/desktop.dart';
import '../core/app_text.dart';
import '../core/app_tokens.dart';
import '../core/night_theme.dart';
import '../core/responsive.dart';
import '../data/request_draft_store.dart';
import '../data/services.dart';
import '../data/storage_service.dart';
import '../domain/brief.dart';
import '../domain/draft.dart';
import '../widgets/app_drawer.dart';
import '../widgets/app_header.dart';
import '../widgets/chat_widgets.dart';
import '../widgets/status_style.dart';
import '../widgets/voice_input.dart';
import '../widgets/voice_message_dialog.dart';
import '../widgets/app_icon.dart';
import '../widgets/ruby_text.dart';

enum _Step {
  title,
  videoType,
  platform,
  purpose,
  length,
  orientation,
  subtitle,
  video,
  due,
  notes,
  review,
}

class _Msg {
  const _Msg(this.mine, this.text, {this.step});
  final bool mine;
  final String text;

  /// ユーザーの回答のとき、どの質問への回答か。タップすると選び直せる。
  final _Step? step;
}

/// 03 チャットで依頼を作成する。質問は固定の流れ（AIによる生成は使わない）で、
/// 入力・選択した内容がそのまま指示書（目的・構成・納品条件・場面別指示）になる。
/// 要確認の再送信時は、引数の [RequestDraft] から開始して指示書を修正する。
class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _input = TextEditingController();
  final _msgs = <_Msg>[];
  RequestDraft? _draft;
  RequestDraftStore? _store;
  bool _loadingDraft = false;
  bool _saveQueued = false;
  bool _storageError = false;
  bool _discarding = false;
  final _missingAttachments = <String>[];

  _Step _step = _Step.title;
  bool _picking = false;

  /// 「その他」「直接入力」を選んだあと、自由入力を待っている間は true。
  bool _awaitText = false;

  /// 「指示を入力する」を選んだあと、その他の指示の入力を待っている間は true。
  bool _awaitNotes = false;

  /// 投稿先を1つ選んだあと、「ほかにありますか？」の「はい／いいえ」を待っている間は true。
  bool _askMorePlatform = false;

  /// 「ほかにありますか？」に「はい」と答えたあと、追加の投稿先を選んでいる間は true。
  bool _addingPlatform = false;

  /// マイクでの音声入力（入力欄の左のクリップが、入力待ちの間だけマイクになる）。
  final _voice = VoiceInput();

  /// 納品条件（長さ・向き・字幕）を組み立てる途中の値。
  String _length = '';
  String _orientation = '';
  String _subtitle = '';

  /// 確認画面から戻って1項目だけ直している間は、直し終えたら review に戻る。
  bool _fixing = false;

  final _scroll = ScrollController();

  /// 最新のナビゲーターの発言（連続していれば最初の1つ）のバブル。これを画面の上端に出す。
  final _latestKey = GlobalKey();
  int _shownCount = 0;

  /// 質問が増えたら、最新の質問が画面トップに来るようスクロールする。
  void _scrollToLatestQuestion() {
    if (_msgs.length == _shownCount) return;
    _shownCount = _msgs.length;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _latestKey.currentContext;
      if (!mounted || ctx == null) return;
      Scrollable.ensureVisible(ctx,
          alignment: 0,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut);
    });
  }

  RequestDraft get d => _draft!;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_draft != null) return;
    final arg = ModalRoute.of(context)?.settings.arguments;
    if (arg is RequestDraft) {
      _draft = arg;
      final reason = arg.original?.reviewReason;
      _say(arg.original == null
          ? '入力済みの内容を確認・修正できます。'
          : '編集者から確認がありました。内容を直して再送信してください。${reason == null ? '' : '\n確認事項：$reason'}');
      _enterReview();
    } else {
      _startDraft();
      if (Services.isSignedIn) {
        _store = RequestDraftStore(Services.uid!);
        _loadingDraft = true;
        unawaited(_loadDraft());
      }
    }
  }

  void _startDraft() {
    _draft = RequestDraft(requestId: Services.repo.newRequestId());
    _msgs.clear();
    _missingAttachments.clear();
    _awaitText =
        _awaitNotes = _askMorePlatform = _addingPlatform = _fixing = false;
    _length = _orientation = _subtitle = '';
    _say('こんにちは。いくつか質問に答えるだけで、編集者への指示書ができます。');
    _prompt(_Step.title);
  }

  Future<void> _loadDraft() async {
    try {
      final saved = await _store!.load();
      if (!mounted || saved == null) return;
      final restored = RequestDraft(requestId: saved['requestId'] as String)
        ..brief = Brief.fromMap(saved['title'] as String,
            Map<String, Object?>.from(saved['brief'] as Map))
        ..dueDate = DateTime.tryParse(saved['dueDate'] as String? ?? '');
      final messages = (saved['messages'] as List)
          .map((m) => _Msg(m['mine'] as bool, m['text'] as String,
              step: m['step'] == null
                  ? null
                  : _Step.values.byName(m['step'] as String)))
          .toList();
      final step = _Step.values.byName(saved['step'] as String);
      final missing = List<String>.from(saved['attachments'] as List);
      _draft = restored;
      _msgs
        ..clear()
        ..addAll(messages);
      _missingAttachments.addAll(missing);
      _step = step;
      _awaitText = saved['awaitText'] == true;
      _awaitNotes = saved['awaitNotes'] == true;
      _askMorePlatform = saved['askMorePlatform'] == true;
      _addingPlatform = saved['addingPlatform'] == true;
      _fixing = saved['fixing'] == true;
      _length = saved['length'] as String? ?? '';
      _orientation = saved['orientation'] as String? ?? '';
      _subtitle = saved['subtitle'] as String? ?? '';
      _input.text = saved['input'] as String? ?? '';
    } catch (_) {
      if (mounted) _storageError = true;
    } finally {
      if (mounted) setState(() => _loadingDraft = false);
    }
  }

  Future<void> _discardDraft() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => Theme(
        data: nightTheme,
        child: AlertDialog(
          title: const Text('下書きを削除しますか？'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('戻る'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('削除する'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _discarding = true);
    try {
      await _store!.remove(d.requestId);
      if (!mounted) return;
      _voice.cancel();
      _startDraft();
      _input.clear();
      _storageError = false;
    } catch (_) {
      if (mounted) _storageError = true;
    } finally {
      if (mounted) setState(() => _discarding = false);
    }
  }

  void _changeDraft(VoidCallback update) {
    setState(update);
    _queueSave();
  }

  // 回答を確定すると入力欄も同時に変わるため、更新後の状態をまとめて保存する。
  void _queueSave() {
    final store = _store;
    if (store == null || _loadingDraft || _discarding || _saveQueued) return;
    _saveQueued = true;
    scheduleMicrotask(() async {
      _saveQueued = false;
      if (!mounted || d.submitted) return;
      try {
        await store.save({
          'requestId': d.requestId,
          'title': d.brief.title,
          'brief': d.brief.toMap(),
          'dueDate': d.dueDate?.toIso8601String(),
          'step': _step.name,
          'awaitText': _awaitText,
          'awaitNotes': _awaitNotes,
          'askMorePlatform': _askMorePlatform,
          'addingPlatform': _addingPlatform,
          'fixing': _fixing,
          'length': _length,
          'orientation': _orientation,
          'subtitle': _subtitle,
          'input': _input.text,
          'messages': [
            for (final m in _msgs)
              {'mine': m.mine, 'text': m.text, 'step': m.step?.name},
          ],
          'attachments': [
            ..._missingAttachments,
            for (final file in [...d.videos, ...d.references]) file.name,
          ],
        });
        if (mounted && _storageError) setState(() => _storageError = false);
      } catch (_) {
        if (mounted && !_storageError) setState(() => _storageError = true);
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _input.addListener(_queueSave);
    _voice.addListener(_onVoice);
  }

  void _onVoice() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _voice.removeListener(_onVoice);
    _voice.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _say(String t) => _msgs.add(_Msg(false, t));
  void _me(String t, {_Step? step}) => _msgs.add(_Msg(true, t, step: step));

  void _enterReview() {
    _step = _Step.review;
    _fixing = false;
  }

  void _prompt(_Step s) {
    _step = s;
    _say(switch (s) {
      _Step.title => '依頼名（動画のタイトル）を入力してください。',
      _Step.videoType => 'どんな動画ですか？',
      _Step.platform => 'どこに投稿しますか？',
      _Step.purpose => '動画の目的を教えてください。',
      _Step.length => '動画の長さを選んでください。',
      _Step.orientation => '画面の向きを選んでください。',
      _Step.subtitle => '字幕は必要ですか？',
      _Step.video => '動画・画像を添付してください。複数追加できます。入力欄の左のクリップから追加してください。',
      _Step.due => '希望納期を選んでください。',
      _Step.notes => 'その他の指示はありますか？',
      _Step.review => '内容を確認してください。',
    });
  }

  /// 1項目の回答後、次の質問（または確認）へ進む。
  void _next(_Step after) {
    if (_fixing) {
      _enterReview();
      _say('直しました。他に直す所がなければ「指示内容を確認する」を押してください。');
    } else {
      _prompt(after);
    }
  }

  void _send() {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    _voice.cancel();
    if (_awaitNotes) {
      _changeDraft(() {
        _awaitNotes = false;
        _input.clear();
        d.brief = d.brief.copyWith(otherNotes: text);
        _me(_notesText(text), step: _Step.notes);
        _next(_Step.video);
      });
      return;
    }
    final handled = switch (_step) {
      _Step.videoType ||
      _Step.platform ||
      _Step.title ||
      _Step.purpose ||
      _Step.length ||
      _Step.orientation ||
      _Step.subtitle =>
        true,
      _ => false,
    };
    if (!handled) return;
    _changeDraft(() {
      _me(text, step: _editable.contains(_step) ? _step : null);
      _input.clear();
      _awaitText = false;
      _addingPlatform = false;
      switch (_step) {
        case _Step.title:
          d.brief = d.brief.copyWith(title: text);
          _next(_Step.videoType);
        case _Step.videoType:
          d.brief = d.brief.copyWith(videoType: text);
          _next(_Step.platform);
        case _Step.platform:
          // 投稿先は複数選べる。1つ選ぶたびに「ほかにありますか？」と聞く。
          _syncPlatform();
          _askMorePlatform = true;
          _say('ほかに投稿先はありますか？');
        case _Step.purpose:
          d.brief = d.brief.copyWith(purpose: text);
          _next(_Step.length);
        case _Step.length:
          _length = text;
          _syncDelivery();
          _prompt(_Step.orientation);
        case _Step.orientation:
          _orientation = text;
          _syncDelivery();
          _prompt(_Step.subtitle);
        case _Step.subtitle:
          _subtitle = '字幕$text';
          _syncDelivery();
          _next(_Step.due);
        default:
      }
    });
  }

  /// これまでに答えた投稿先（回答の吹き出し）を、指示書の投稿先に反映する。
  void _syncPlatform() {
    d.brief = d.brief.copyWith(platform: _platforms.join('、'));
  }

  List<String> get _platforms => [
        for (final m in _msgs)
          if (m.mine && m.step == _Step.platform) m.text
      ];

  /// 選び直しができる質問。
  static const _editable = {
    _Step.title,
    _Step.videoType,
    _Step.platform,
    _Step.purpose,
    _Step.length,
    _Step.orientation,
    _Step.subtitle,
    _Step.due,
    _Step.notes,
  };

  /// 長さ・向き・字幕がそろっていれば、納品条件に反映する。
  void _syncDelivery() {
    if (_length.isEmpty || _orientation.isEmpty || _subtitle.isEmpty) return;
    d.brief = d.brief
        .copyWith(deliveryTerms: [_length, _orientation, _subtitle].join('・'));
  }

  /// 質問ごとの選択肢。メニュー（回答のタップ）と、チャット末尾のボタンで共通。
  static const _choices = {
    _Step.videoType: BriefChoices.videoType,
    _Step.platform: BriefChoices.platform,
    _Step.purpose: BriefChoices.purpose,
    _Step.length: BriefChoices.length,
    _Step.orientation: BriefChoices.orientation,
    _Step.subtitle: BriefChoices.subtitle,
  };

  /// 決定済みの回答をタップしたとき：メニューで選択肢を出し、選んだ内容で
  /// その回答を上書きする（チャットは増やさない。ほかの回答は変えない）。
  Future<void> _editAnswer(int index, Offset at) async {
    if (_picking) return;
    final msg = _msgs[index];
    final step = msg.step;
    if (step == null) return;
    // 選び直しのダイアログでも音声入力を使うので、聞き取り中なら止める。
    _voice.cancel();
    if (step == _Step.due) {
      final picked = await _showDatePicker();
      if (picked == null || !mounted) return;
      _changeDraft(() {
        d.dueDate = picked;
        _msgs[index] = _Msg(true, '希望納期：${dateText(picked)}', step: _Step.due);
      });
      return;
    }
    if (step == _Step.notes) {
      final notes = await _pickNotes(at);
      if (notes == null || !mounted) return;
      _changeDraft(() {
        d.brief = d.brief.copyWith(otherNotes: notes);
        _msgs[index] = _Msg(true, _notesText(notes), step: _Step.notes);
      });
      return;
    }
    final options = _choices[step];
    String? value;
    if (options == null) {
      // 依頼名：自由入力。
      value = await _askText('依頼名を入力してください', msg.text);
    } else {
      final screen = MediaQuery.sizeOf(context);
      final picked = await showMenu<String>(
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
                    child: o == msg.text
                        ? Icon(Icons.check, size: 18, color: AppColors.white)
                        : null),
                Text(o, style: AppText.dark(14, weight: FontWeight.w400)),
              ]),
            ),
        ],
      );
      if (picked == null || !mounted) return;
      value = picked;
      if (picked == '直接入力') {
        final now = int.tryParse(msg.text.replaceAll('秒', ''));
        final sec = await _pickSeconds(now ?? 45);
        value = sec == null ? null : '$sec秒';
      } else if (picked == 'その他') {
        value = await _askText(
            '内容を入力してください', options.contains(msg.text) ? '' : msg.text);
      }
    }
    if (value == null || value.trim().isEmpty || !mounted) return;
    final text = value.trim();
    _changeDraft(() {
      _msgs[index] = _Msg(true, text, step: step);
      switch (step) {
        case _Step.title:
          d.brief = d.brief.copyWith(title: text);
        case _Step.videoType:
          d.brief = d.brief.copyWith(videoType: text);
        case _Step.platform:
          _syncPlatform();
        case _Step.purpose:
          d.brief = d.brief.copyWith(purpose: text);
        case _Step.length:
          _length = text;
          _syncDelivery();
        case _Step.orientation:
          _orientation = text;
          _syncDelivery();
        case _Step.subtitle:
          _subtitle = '字幕$text';
          _syncDelivery();
        default:
      }
    });
  }

  static String _notesText(String notes) =>
      notes.isEmpty ? 'その他指示：なし' : 'その他指示：$notes';

  /// その他の指示の入力（キーボード／音声）。キャンセルや空なら null。
  Future<String?> _askNotes() async {
    _voice.cancel();
    final t = await showVoiceMessageDialog(context,
        title: 'その他の指示', hint: 'その他の指示を入力（音声でも入力できます）', sendLabel: '決定');
    return t == null || t.isEmpty ? null : t;
  }

  /// 回答をタップして選び直すとき：「ある」「なし」のメニュー。
  /// 「なし」は空の文字、「あり」は入力した文字。キャンセルなら null。
  Future<String?> _pickNotes(Offset at) async {
    final screen = MediaQuery.sizeOf(context);
    final picked = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
          at.dx, at.dy, screen.width - at.dx, screen.height - at.dy),
      color: AppColors.ink,
      shape: RoundedRectangleBorder(
          side: BorderSide(color: AppColors.white.withValues(alpha: 0.16)),
          borderRadius: BorderRadius.circular(10)),
      items: [
        for (final o in const ['指示を入力する', '指示はなし'])
          PopupMenuItem<String>(
              value: o,
              child: Text(o, style: AppText.dark(14, weight: FontWeight.w400))),
      ],
    );
    if (picked == null || !mounted) return null;
    return picked == '指示はなし' ? '' : _askNotes();
  }

  /// 「その他の指示」で「指示を入力する」：入力欄（マイクでも入力できる）で答えてもらう。
  void _notesYes() => _changeDraft(() {
        _me('指示を入力する');
        _say('指示を入力してください。入力欄の左のマイクで、音声でも入力できます。');
        _awaitNotes = true;
      });

  void _notesNo() => _changeDraft(() {
        d.brief = d.brief.copyWith(otherNotes: '');
        _me(_notesText(''), step: _Step.notes);
        _next(_Step.video);
      });

  /// 動画の長さを、ドラム式ピッカーで秒単位に選ぶ（1〜600秒）。キャンセルなら null。
  Future<int?> _pickSeconds(int initial) {
    var selected = initial.clamp(1, 600);
    final controller = FixedExtentScrollController(initialItem: selected - 1);
    return showModalBottomSheet<int>(
      context: context,
      backgroundColor: AppColors.ink,
      isScrollControlled: true,
      builder: (context) {
        final r = context.r;
        // 文字が大きい・ふりがなありのときは、数字が重ならないよう1項目の高さを広げる。
        final extent = r.roomy ? r.tx(r.ruby ? 44 : 36) : 40.0;
        final screen = MediaQuery.sizeOf(context);
        final cancel = TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('キャンセル'));
        final heading = Text('動画の長さ', style: AppText.dark(16));
        final done = TextButton(
            onPressed: () => Navigator.of(context).pop(selected),
            child: const Text('決定'));
        return SafeArea(
          child: SizedBox(
            height: math.min(r.large ? 500 : 300, screen.height * 0.9),
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                // 文字が大きいとき（中・大）は、題名を上の段に置く。
                child: r.large
                    ? Column(children: [
                        heading,
                        Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [cancel, done]),
                      ])
                    : Row(children: [
                        cancel,
                        Expanded(child: Center(child: heading)),
                        done,
                      ]),
              ),
              Expanded(
                child: CupertinoPicker(
                  scrollController: controller,
                  itemExtent: extent,
                  // 標準の詰め方（1.45）は、大きい文字だと前後の項目が重なる。
                  squeeze: r.roomy ? 1 : 1.45,
                  backgroundColor: AppColors.ink,
                  onSelectedItemChanged: (i) => selected = i + 1,
                  children: [
                    for (var n = 1; n <= 600; n++)
                      Center(
                          child: Text('$n秒',
                              style:
                                  AppText.dark(20, weight: FontWeight.w400))),
                  ],
                ),
              ),
            ]),
          ),
        );
      },
    );
  }

  /// 入力ダイアログ（キーボード／音声）。キャンセルなら null。
  Future<String?> _askText(String title, String initial) =>
      showVoiceMessageDialog(context,
          title: title,
          hint: '内容を入力（音声でも入力できます）',
          sendLabel: '決定',
          initialText: initial);

  Future<void> _pick(
      {required bool video, bool image = false, bool bgm = false}) async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final files = await FilePicker.pickFiles(
          webOptions: uploadPickerWebOptions,
          type: video
              ? FileType.video
              : (image
                  ? FileType.image
                  : (bgm ? FileType.custom : FileType.any)),
          allowedExtensions: bgm ? const ['mp3'] : null);
      if (files.isEmpty || !mounted) return;
      final list = [for (final f in files) await UploadFile.fromPicked(f)];
      if (!mounted) return;
      final tooBig = list.where((f) => f.size > kMaxFileBytes);
      if (tooBig.isNotEmpty) {
        throw StateError(
            '${tooBig.first.name} は大きすぎます（上限 ${kMaxFileBytes ~/ 1024 ~/ 1024}MB）');
      }
      _changeDraft(() {
        final target = video ? d.videos : d.references;
        target.addAll(list);
        for (final file in list) {
          _missingAttachments.remove(file.name);
        }
        _me('${video ? '動画' : (image ? '画像' : (bgm ? 'BGM' : '参考資料'))}を添付：${list.map((f) => f.name).join('、')}');
        if (_step == _Step.video) {
          _say('添付しました。追加するか「添付を完了」を押してください。');
        } else {
          // 添付で会話が途切れても、答える質問が分かるよう、もう一度聞く。
          _say('添付しました。先ほどの質問です。');
          _prompt(_step);
        }
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('添付できませんでした。再度選択してください。\n$e')));
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _attachments() async {
    _voice.cancel();
    FocusScope.of(context).unfocus();
    final kind = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      backgroundColor: AppColors.ink,
      // 文字が大きいときに収まるよう、高さは中身に合わせ、足りなければスクロールする。
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
                textColor: AppColors.white,
                title: const Text('ファイルを添付'),
                subtitle: Text('回答の途中でも追加できます',
                    style: TextStyle(
                        color: AppColors.white.withValues(alpha: 0.7)))),
            for (final item in [
              ('video', Icons.video_library_outlined, '編集する動画'),
              ('image', Icons.photo_library_outlined, '参考画像・写真'),
              ('bgm', Icons.music_note_outlined, 'BGM（mp3）'),
              ('file', Icons.insert_drive_file_outlined, '参考動画・ファイル'),
            ])
              ListTile(
                leading: Icon(item.$2, color: AppColors.white),
                textColor: AppColors.white,
                title: Text(item.$3),
                onTap: () => Navigator.pop(context, item.$1),
              ),
          ]),
        ),
      ),
    );
    if (kind == null || !mounted) return;
    await _pick(
        video: kind == 'video', image: kind == 'image', bgm: kind == 'bgm');
  }

  void _choose(String text) {
    _input.text = text;
    _send();
  }

  /// 日付選択（日本語のカレンダー）。キャンセルなら null。
  Future<DateTime?> _showDatePicker() {
    final now = DateTime.now();
    return showDatePicker(
      context: context,
      initialDate: d.dueDate != null &&
              !d.dueDate!.isBefore(DateTime(now.year, now.month, now.day))
          ? d.dueDate!
          : now.add(const Duration(days: 7)),
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: 365 * 2)),
      builder: (context, child) => Theme(
        data: ThemeData.dark(useMaterial3: true).copyWith(
          colorScheme: ColorScheme.dark(
            primary: AppColors.blue,
            onPrimary: AppColors.white,
            // 背景は透けない単色（ink）。
            surface: AppColors.ink,
            onSurface: AppColors.white,
          ),
          dialogTheme: DialogThemeData(backgroundColor: AppColors.ink),
          // 「キャンセル」「OK」はテキストボタンではなく、枠付き／塗りのボタンにする。
          datePickerTheme: DatePickerThemeData(
            cancelButtonStyle: OutlinedButton.styleFrom(
              foregroundColor: AppColors.white,
              side: BorderSide(color: AppColors.white.withValues(alpha: 0.55)),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.lg)),
            ),
            confirmButtonStyle: FilledButton.styleFrom(
              backgroundColor: AppColors.blue,
              foregroundColor: AppColors.on(AppColors.blue),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.lg)),
            ),
          ),
        ),
        child: child!,
      ),
    );
  }

  Future<void> _pickDate() async {
    final picked = await _showDatePicker();
    if (picked == null || !mounted) return;
    _changeDraft(() {
      d.dueDate = picked;
      _me('希望納期：${dateText(picked)}', step: _Step.due);
      if (d.original != null) {
        // 指示書の修正では、添付は変えないので確認へ進む。
        _enterReview();
        _say('ありがとうございます。内容を確認したら「完了」を押してください。');
      } else {
        _next(_Step.notes);
      }
    });
  }

  /// 「完了」：確認のポップアップのあと、指示内容の確認画面へ進む。
  Future<void> _complete() async {
    _voice.cancel();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.ink,
        shape: RoundedRectangleBorder(
            side: BorderSide(color: AppColors.white.withValues(alpha: 0.16)),
            borderRadius: BorderRadius.circular(15)),
        title: Text('以上内容で依頼しますか？', style: AppText.dark(16)),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('いいえ')),
          FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              style: FilledButton.styleFrom(
                  backgroundColor: AppColors.blue,
                  foregroundColor: AppColors.on(AppColors.blue)),
              child: const Text('はい')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _changeDraft(_enterReview);
    await Navigator.of(context).pushNamed('/brief', arguments: d);
    if (!mounted || d.submitted) return;
    _changeDraft(() {
      _say('内容を直す場合は、直したい回答をタップして選び直してください。');
    });
  }

  /// 「ほかにありますか？」の答え。「はい」なら選択肢を出し直し、「いいえ」なら次の質問へ。
  void _morePlatform(bool more) => _changeDraft(() {
        _me(more ? 'はい' : 'いいえ');
        _askMorePlatform = false;
        if (more) {
          _addingPlatform = true;
          _say('追加する投稿先を選んでください。');
        } else {
          _next(_Step.purpose);
        }
      });

  /// 「その他」「直接入力」を選んだとき：選択肢を消して、自由入力を待つ。
  void _askFree(String label, String question) => _changeDraft(() {
        _me(label);
        _say(question);
        _awaitText = true;
      });

  List<Widget> _options() {
    if (_awaitText || _awaitNotes) return const [];
    if (_step == _Step.platform && _askMorePlatform) {
      return [
        AppChip('はい', onTap: () => _morePlatform(true)),
        AppChip('いいえ', onTap: () => _morePlatform(false)),
      ];
    }
    switch (_step) {
      case _Step.video:
        // 動画・画像は、入力欄の左のクリップから追加する。完了は入力欄の位置の「完了」ボタン。
        return const [];
      case _Step.due:
        return [AppChip('納期を選ぶ', onTap: _pickDate)];
      case _Step.notes:
        return [
          AppChip('指示を入力する', onTap: _notesYes),
          AppChip('指示はなし', onTap: _notesNo),
        ];
      case _Step.review:
        // 直したい回答は、チャットの回答をタップして選び直す。
        return const [];
      case _Step.length:
        return [
          AppChip('30秒', onTap: () => _choose('30秒')),
          AppChip('60秒', onTap: () => _choose('60秒')),
          AppChip('直接入力', onTap: () async {
            final sec = await _pickSeconds(45);
            if (sec != null) _choose('$sec秒');
          }),
        ];
      case _Step.orientation:
        return [
          AppChip('縦型', onTap: () => _choose('縦型')),
          AppChip('横型', onTap: () => _choose('横型')),
        ];
      case _Step.subtitle:
        return [
          AppChip('あり', onTap: () => _choose('あり')),
          AppChip('なし', onTap: () => _choose('なし')),
        ];
      default:
        final choices = _choices[_step] ?? const <String>[];
        // 投稿先の2つ目以降は、選択済みの項目をグレーアウトして選べなくする。
        final chosen = _step == _Step.platform && _addingPlatform
            ? _platforms.toSet()
            : const <String>{};
        return [
          for (final label in choices)
            AppChip(label,
                onTap: chosen.contains(label)
                    ? null
                    : label == 'その他'
                        ? () => _askFree('その他', '内容を入力してください。')
                        : () => _choose(label))
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loadingDraft || _discarding) {
      return Scaffold(
        backgroundColor: AppColors.ink,
        body: Center(child: CircularProgressIndicator(color: AppColors.white)),
      );
    }
    final r = context.r;
    final textStep = const {
      _Step.title,
      _Step.videoType,
      _Step.platform,
      _Step.purpose,
    }.contains(_step);
    final freeInput = textStep || _awaitText || _awaitNotes;
    // 添付を選ぶ質問に進むまでは、クリップの代わりにマイクを出す。
    final voiceMode =
        d.original == null && _step != _Step.video && _step != _Step.review;
    final options = _options();
    // ナビゲーターが連続して話すときは、連続の最初のメッセージを画面トップに出す。
    var lastQuestion = _msgs.lastIndexWhere((m) => !m.mine);
    while (lastQuestion > 0 && !_msgs[lastQuestion - 1].mine) {
      lastQuestion--;
    }
    _scrollToLatestQuestion();
    return Scaffold(
      backgroundColor: AppColors.ink,
      drawer: const AppDrawer(),
      body: SafeArea(
        child: Stack(children: [
          Column(
            children: [
              AppHeader(
                title: d.original == null ? '指示作成' : '指示書の修正',
                actions: [
                  if (_store != null)
                    ValueListenableBuilder(
                      valueListenable: _input,
                      builder: (context, value, _) =>
                          _msgs.length > 2 || value.text.isNotEmpty
                              ? IconButton(
                                  tooltip: '下書きを削除',
                                  onPressed: _picking ? null : _discardDraft,
                                  icon: AppIcon(AppIcons.delete,
                                      color: AppColors.white),
                                )
                              : const SizedBox.shrink(),
                    ),
                ],
              ),
              Expanded(
                child: DesktopBody(
                  maxWidth: 820,
                  child: Column(children: [
                    Expanded(
                      child: BottomAlignedScroll(
                        alignTop: true,
                        latestOnTop: true,
                        controller: _scroll,
                        children: [
                          for (var i = 0; i < _msgs.length; i++)
                            KeyedSubtree(
                              key: i == lastQuestion ? _latestKey : null,
                              child: _ChatBubble(_msgs[i],
                                  onTap: _msgs[i].mine &&
                                          _msgs[i].step != null &&
                                          !_picking
                                      ? (at) => _editAnswer(i, at)
                                      : null),
                            ),
                          if (_storageError)
                            Padding(
                              padding: const EdgeInsets.all(AppSpace.s2),
                              child: Text(
                                '下書きの読み込み、または保存ができませんでした。画面を閉じる前に入力内容を控えてください。',
                                style: AppText.dark(14),
                              ),
                            ),
                          for (var index = 0;
                              index < _missingAttachments.length;
                              index++)
                            ListTile(
                              textColor: AppColors.white,
                              iconColor: AppColors.white,
                              title: Text(_missingAttachments[index]),
                              subtitle: const Text('添付ファイルを再選択してください。'),
                              trailing: IconButton(
                                tooltip: '下書きからこの添付を除く',
                                onPressed: _picking
                                    ? null
                                    : () => _changeDraft(
                                          () => _missingAttachments
                                              .removeAt(index),
                                        ),
                                icon: const Icon(Icons.close),
                              ),
                            ),
                          if (_picking)
                            Padding(
                              padding: const EdgeInsets.all(12),
                              child: Text('添付ファイルを読み込んでいます…',
                                  style: AppText.dark(14,
                                      weight: FontWeight.w400)),
                            ),
                          if (d.original == null)
                            for (final file in [...d.videos, ...d.references])
                              ListTile(
                                dense: true,
                                tileColor: AppColors.gray,
                                textColor: AppColors.white,
                                iconColor: AppColors.white,
                                shape: RoundedRectangleBorder(
                                    side: BorderSide(
                                        color: AppColors.white
                                            .withValues(alpha: 0.16)),
                                    borderRadius:
                                        BorderRadius.circular(AppRadius.lg)),
                                leading: d.videos.contains(file)
                                    ? const Icon(Icons.videocam_outlined)
                                    : AppIcon(AppIcons.attachFile,
                                        size: 24, color: AppColors.white),
                                title: Text(file.name,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis),
                                subtitle: Text(
                                    '${(file.size / 1024 / 1024).toStringAsFixed(1)} MB'),
                                trailing: IconButton(
                                  tooltip: '添付を削除',
                                  icon: const Icon(Icons.close),
                                  onPressed: _picking
                                      ? null
                                      : () => _changeDraft(() {
                                            d.videos.remove(file);
                                            d.references.remove(file);
                                          }),
                                ),
                              ),
                          if (options.isNotEmpty)
                            Padding(
                              padding: EdgeInsets.only(bottom: r.y(10)),
                              // 選択肢は、ユーザー側（右）に縦に並べる。
                              // 幅は、いちばん長い選択肢にそろえる。
                              child: Align(
                                alignment: Alignment.centerRight,
                                child: IntrinsicWidth(
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        for (var i = 0;
                                            i < options.length;
                                            i++) ...[
                                          if (i > 0) SizedBox(height: r.y(8)),
                                          options[i],
                                        ],
                                      ]),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    _InputBar(
                      controller: _input,
                      enabled: freeInput && !(_askMorePlatform && !_awaitText),
                      onSend: _send,
                      voice: voiceMode ? _voice : null,
                      onAttach:
                          _picking || d.original != null ? null : _attachments,
                      // 添付を選んでいる間は、入力欄を「完了」ボタンにする（動画が1つ以上で押せる）。
                      attaching: _step == _Step.video || _step == _Step.review,
                      onDone: _picking ||
                              _missingAttachments.isNotEmpty ||
                              (_step == _Step.video && d.attachmentCount == 0)
                          ? null
                          : _complete,
                    ),
                  ]),
                ),
              ),
            ],
          ),
          // 音声入力中は、画面の中心に大きなマイクを出す（マイクを押すと止まる）。
          VoiceListeningOverlay(voice: _voice),
        ]),
      ),
    );
  }
}

class _ChatBubble extends StatelessWidget {
  const _ChatBubble(this.message, {this.onTap});
  final _Msg message;

  /// 回答のバブルをタップしたときの動作（メニューで選び直し）。タップ位置を渡す。
  final void Function(Offset at)? onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTapUp: onTap == null ? null : (d) => onTap!(d.globalPosition),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Row(
          mainAxisAlignment:
              message.mine ? MainAxisAlignment.end : MainAxisAlignment.start,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!message.mine) ...[
              ClipOval(
                  child: Image.asset('assets/navigater.png',
                      width: 38, height: 38, fit: BoxFit.cover)),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!message.mine)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 5),
                      child: Text('ナビゲーター',
                          style: AppText.dark(12,
                              weight: FontWeight.w500,
                              color: AppColors.white.withValues(alpha: 0.7))),
                    ),
                  Container(
                    constraints: BoxConstraints(
                        maxWidth: MediaQuery.sizeOf(context).width * .73),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 11),
                    decoration: BoxDecoration(
                      color: message.mine ? AppColors.blue : AppColors.gray,
                      border: message.mine
                          ? null
                          : Border.all(
                              color: AppColors.white.withValues(alpha: 0.16)),
                      borderRadius: BorderRadius.only(
                        topLeft: Radius.circular(message.mine ? 18 : 4),
                        topRight: Radius.circular(message.mine ? 4 : 18),
                        bottomLeft: const Radius.circular(18),
                        bottomRight: const Radius.circular(18),
                      ),
                    ),
                    child: Text(message.text,
                        style: message.mine
                            ? AppText.noto(15,
                                weight: FontWeight.w400,
                                color: AppColors.on(AppColors.blue),
                                height: 1.5)
                            : AppText.dark(15,
                                weight: FontWeight.w400, height: 1.5)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InputBar extends StatelessWidget {
  const _InputBar(
      {required this.controller,
      required this.enabled,
      required this.onSend,
      this.onAttach,
      this.voice,
      this.attaching = false,
      this.onDone});

  final TextEditingController controller;
  final bool enabled;
  final VoidCallback onSend;
  final VoidCallback? onAttach;

  /// 渡すと、クリップの代わりにマイク（音声入力）を出す。
  final VoiceInput? voice;

  /// 添付を選んでいる間は true。入力欄と送信の代わりに「完了」ボタンを出す。
  final bool attaching;
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
      decoration: BoxDecoration(
          color: AppColors.gray,
          border: Border(
              top: BorderSide(color: AppColors.white.withValues(alpha: 0.16)))),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        if (voice?.notice != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(voice!.notice!,
                  style: AppText.dark(12,
                      weight: FontWeight.w400, color: AppColors.amber)),
            ),
          ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (voice != null)
              VoiceMicButton(
                  voice: voice!, controller: controller, enabled: enabled)
            else
              IconButton(
                  tooltip: 'ファイルを添付',
                  onPressed: onAttach,
                  icon: AppIcon(AppIcons.attachFile,
                      size: 32, color: AppColors.white.withValues(alpha: 0.7))),
            if (attaching)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(left: 4, right: 8),
                  child: FilledButton(
                    onPressed: onDone,
                    style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        backgroundColor: AppColors.blue,
                        foregroundColor: AppColors.on(AppColors.blue),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(24))),
                    child: Text('完了', style: AppText.dark(16)),
                  ),
                ),
              )
            else ...[
              Expanded(
                child: TextField(
                  controller: controller,
                  enabled: enabled,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.newline,
                  style: AppText.dark(15, weight: FontWeight.w400),
                  cursorColor: AppColors.white,
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: AppColors.ink,
                    hintStyle: AppText.dark(15,
                        weight: FontWeight.w400,
                        color: AppColors.white.withValues(alpha: 0.7)),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 12),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24),
                        borderSide: BorderSide.none),
                    hintText: voice?.listening == true
                        ? '聞き取り中です…'
                        : (enabled ? 'メッセージを入力' : '選択肢から回答'),
                  ),
                ),
              ),
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: controller,
                builder: (_, value, __) => IconButton(
                  tooltip: '回答を送信',
                  onPressed:
                      enabled && value.text.trim().isNotEmpty ? onSend : null,
                  icon: AppIcon(AppIcons.send,
                      size: 32,
                      color: enabled && value.text.trim().isNotEmpty
                          ? AppColors.white
                          : AppColors.white.withValues(alpha: 0.16)),
                ),
              ),
            ],
          ],
        ),
      ]),
    );
  }
}
