import 'package:math_mistakes/core/models/practice.dart';

class PracticeDraft {
  PracticeDraft({
    required int Function() nowMs,
    required String Function() attemptIdGenerator,
    int? timeLimitSeconds,
  }) : _nowMs = nowMs,
       _attemptIdGenerator = attemptIdGenerator,
       _endsAtMs = timeLimitSeconds == null
           ? null
           : nowMs() + timeLimitSeconds * 1000;

  final int Function() _nowMs;
  final String Function() _attemptIdGenerator;
  final int? _endsAtMs;
  final Map<String, String> _answers = {};
  final Map<String, String> _attemptIds = {};
  final Map<String, int> _durationsMs = {};
  String? _focusedItemId;
  int _focusedAtMs = 0;
  bool _submitting = false;
  bool _submitted = false;

  bool get isSubmitting => _submitting;
  bool get isSubmitted => _submitted;
  bool get hasTimeLimit => _endsAtMs != null;
  bool get isExpired => _endsAtMs != null && _nowMs() >= _endsAtMs;

  int get answeredCount {
    return _answers.values.where((value) => value.trim().isNotEmpty).length;
  }

  int get remainingSeconds {
    final endsAt = _endsAtMs;
    if (endsAt == null) {
      return 0;
    }
    final remaining = (endsAt - _nowMs()) / 1000;
    return remaining <= 0 ? 0 : remaining.ceil();
  }

  void focus(String itemId) {
    _settleFocused();
    _focusedItemId = itemId;
    _focusedAtMs = _nowMs();
  }

  void answer(String itemId, String value) {
    if (value.trim().isNotEmpty && !_attemptIds.containsKey(itemId)) {
      _attemptIds[itemId] = _attemptIdGenerator();
    }
    _answers[itemId] = value;
  }

  String answerOf(String itemId) => _answers[itemId] ?? '';

  List<PracticeAnswer> export(List<String> itemIds) {
    _settleFocused();
    _focusedItemId = null;
    return itemIds
        .map(
          (itemId) => PracticeAnswer(
            itemId: itemId,
            userAnswer: _answers[itemId] ?? '',
            durationMs: _durationsMs[itemId] ?? 0,
            // 留空的题也带稳定 ID：离线同步据此得知整卷已交，重试不产生重复作答。
            attemptId: _attemptIds.putIfAbsent(itemId, _attemptIdGenerator),
          ),
        )
        .toList(growable: false);
  }

  bool tryBeginSubmit() {
    if (_submitting || _submitted) {
      return false;
    }
    _submitting = true;
    return true;
  }

  void completeSubmit() {
    _submitted = true;
    _submitting = false;
  }

  void releaseSubmit() {
    if (!_submitted) {
      _submitting = false;
    }
  }

  void _settleFocused() {
    final itemId = _focusedItemId;
    if (itemId == null) {
      return;
    }
    final elapsed = _nowMs() - _focusedAtMs;
    final safeElapsed = elapsed < 0 ? 0 : elapsed;
    _durationsMs[itemId] = (_durationsMs[itemId] ?? 0) + safeElapsed;
  }
}
