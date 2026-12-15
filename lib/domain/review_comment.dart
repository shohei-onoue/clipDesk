import 'package:cloud_firestore/cloud_firestore.dart';

/// 指示の本文の上限（firestore.rules と揃える）。
const maxCommentLength = 1000;

/// 動画の再生位置を指定した、編集・修正の指示1件。
/// 承認を依頼された人が、提出された動画の版ごとに書く。
/// 「修正依頼」を送るまでは書いた人が直せて、送ったあとは内容を固定する。
class ReviewComment {
  const ReviewComment({
    required this.id,
    required this.version,
    required this.startMs,
    required this.endMs,
    required this.text,
    required this.authorId,
    this.resolved = false,
    this.createdAt,
  });

  final String id;

  /// どの版の動画への指示か。
  final int version;

  /// 指示の始まりの位置（ミリ秒）。
  final int startMs;

  /// 範囲で指定したときの終わりの位置（ミリ秒）。1点の指定なら null。
  final int? endMs;
  final String text;
  final String authorId;

  /// 編集者が対応を終えた印。
  final bool resolved;
  final DateTime? createdAt;

  bool get isRange => endMs != null;

  /// 「00:12」または「00:12〜00:17」。
  String get timeLabel => timeRangeLabel(startMs, endMs);

  factory ReviewComment.fromDoc(String id, Map<String, Object?> m) =>
      ReviewComment(
        id: id,
        version: (m['version'] as num?)?.toInt() ?? 0,
        startMs: (m['startMs'] as num?)?.toInt() ?? 0,
        endMs: (m['endMs'] as num?)?.toInt(),
        text: (m['text'] as String?) ?? '',
        authorId: (m['authorId'] as String?) ?? '',
        resolved: m['resolved'] == true,
        createdAt: (m['createdAt'] as Timestamp?)?.toDate(),
      );
}

/// 再生位置の表示。桁をそろえた「分:秒」（1時間以上は「時:分:秒」）。秒未満は切り捨てる。
String formatTimecode(int ms) {
  final d = Duration(milliseconds: ms < 0 ? 0 : ms);
  String two(int n) => n.toString().padLeft(2, '0');
  final tail =
      '${two(d.inMinutes.remainder(60))}:${two(d.inSeconds.remainder(60))}';
  return d.inHours > 0 ? '${d.inHours}:$tail' : tail;
}

String timeRangeLabel(int startMs, int? endMs) => endMs == null
    ? formatTimecode(startMs)
    : '${formatTimecode(startMs)}〜${formatTimecode(endMs)}';

/// 動画の頭から順。同じ位置なら書いた順。
List<ReviewComment> sortComments(Iterable<ReviewComment> comments) =>
    [...comments]..sort((a, b) {
        final c = a.startMs.compareTo(b.startMs);
        if (c != 0) return c;
        final x = a.createdAt, y = b.createdAt;
        if (x != null && y != null) return x.compareTo(y);
        return a.id.compareTo(b.id);
      });

/// 「修正依頼」で送る文章。指示を時間順に1行ずつ並べ、全体への補足があれば最後に足す。
String revisionSummary(List<ReviewComment> comments, {String note = ''}) => [
      for (final c in sortComments(comments)) '[${c.timeLabel}] ${c.text}',
      if (note.trim().isNotEmpty) '全体：${note.trim()}',
    ].join('\n');
