import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/practice/practice_draft.dart';

void main() {
  test('切题累计耗时，未作答空串，attempt_id 首次非空生成且重试稳定', () {
    var now = 0;
    var nextId = 0;
    final draft = PracticeDraft(
      nowMs: () => now,
      attemptIdGenerator: () => 'attempt-${nextId++}',
    );

    draft.focus('item-1');
    now = 100;
    draft.answer('item-1', 'A');
    now = 250;
    draft.focus('item-2');
    now = 300;
    draft.answer('item-2', '主观作答');
    now = 400;
    var answers = draft.export(['item-1', 'item-2', 'item-3']);

    expect(answers[0].durationMs, 250);
    expect(answers[0].attemptId, 'attempt-0');
    expect(answers[1].durationMs, 150);
    expect(answers[1].attemptId, 'attempt-1');
    expect(answers[2].userAnswer, '');
    expect(answers[2].attemptId, 'attempt-2');
    expect(draft.answeredCount, 2);

    draft.answer('item-1', '');
    draft.answer('item-1', 'A 修订');
    answers = draft.export(['item-1', 'item-2', 'item-3']);
    expect(answers[0].attemptId, 'attempt-0');
    expect(answers[0].durationMs, 250);
    expect(answers[2].attemptId, 'attempt-2');
    expect(nextId, 3);

    expect(draft.tryBeginSubmit(), isTrue);
    expect(draft.tryBeginSubmit(), isFalse);
    draft.releaseSubmit();
    expect(draft.tryBeginSubmit(), isTrue);
    draft.completeSubmit();
    expect(draft.tryBeginSubmit(), isFalse);
    expect(draft.isSubmitted, isTrue);
  });

  test('倒计时到零进入过期状态，空白作答交卷时才生成稳定 attempt_id', () {
    var now = 0;
    var idCalls = 0;
    final draft = PracticeDraft(
      nowMs: () => now,
      attemptIdGenerator: () {
        idCalls += 1;
        return 'attempt';
      },
      timeLimitSeconds: 2,
    );

    expect(draft.remainingSeconds, 2);
    now = 1000;
    expect(draft.remainingSeconds, 1);
    expect(draft.isExpired, isFalse);
    draft.answer('item-1', '   ');
    expect(idCalls, 0);
    expect(draft.export(['item-1']).single.attemptId, 'attempt');
    expect(draft.export(['item-1']).single.attemptId, 'attempt');
    expect(idCalls, 1);
    now = 2000;
    expect(draft.remainingSeconds, 0);
    expect(draft.isExpired, isTrue);
  });
}
