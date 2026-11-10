import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/competition.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/practice.dart';
import 'package:math_mistakes/data/repository/competition_repository.dart';

void main() {
  test('parses redacted bank problem and competition metadata', () {
    final document = ContentDocument.fromJson({
      'id': '11111111-1111-1111-1111-111111111111',
      'kind': 'problem',
      'subject_id': 1,
      'revision': 3,
      'published_revision': 3,
      'status': 'published',
      'problem': {
        'title': '授权样题',
        'stem': {'text': '题干', 'latex': ''},
        'code_blocks': [
          {'language': 'text', 'source': 'print(1)'},
        ],
        'parts': [
          {
            'label': '(1)',
            'prompt': {'text': '输出什么', 'latex': ''},
            'answer_type': 'program_output',
            'answer': '',
            'solution': '',
            'max_score': 5,
          },
        ],
        'kp_ids': [101],
        'stages': ['junior'],
        'difficulty': 3,
        'proposed_tags': [
          {'key': 'proposal-1', 'facet': 'topic', 'name': '程序阅读'},
        ],
        'provenance': {'year': 2025, 'source_title': '授权来源'},
        'rights': {
          'license': 'permission',
          'rights_holder': ' holder ',
          'evidence_note': 'contract',
        },
      },
    });
    expect(document.problem!.parts.single.answer, isEmpty);
    expect(document.problem!.codeBlocks.single.source, 'print(1)');
    expect(document.problem!.proposedTags.single.facet, 'topic');
  });

  test(
    'bank practice payload selects exactly one source and keeps stable id',
    () {
      const request = CreatePracticeSetRequest(
        source: PracticeSource.bank,
        bankRequestId: '22222222-2222-2222-2222-222222222222',
        bankProblems: [
          {'content_id': '11111111-1111-1111-1111-111111111111', 'revision': 2},
        ],
      );
      final json = request.toJson();
      expect(json['source'], 'BANK');
      expect(json['bank_request_id'], request.bankRequestId);
      expect(json['bank_problems'], isA<List<Object>>());
      expect(json.containsKey('bank_paper_id'), isFalse);
    },
  );

  test(
    'mistake provenance survives JSON and result exposes review attempt',
    () {
      final mistake = Mistake.fromJson({
        'id': '33333333-3333-3333-3333-333333333333',
        'content': <String, dynamic>{},
        'provenance': {
          'bank_content_id': '44444444-4444-4444-4444-444444444444',
          'bank_revision': 4,
          'part_label': '(2)',
        },
      });
      expect(Mistake.fromJson(mistake.toJson()).provenance['bank_revision'], 4);
      final item = PracticeResultItem.fromJson({
        'item_id': '55555555-5555-5555-5555-555555555555',
        'attempt_id': '66666666-6666-6666-6666-666666666666',
        'problem': {'content': <String, dynamic>{}},
        'part_label': '(2)',
        'max_score': 8,
        'review': {
          'attempt_id': '66666666-6666-6666-6666-666666666666',
          'score_ratio': 0.5,
          'version': 2,
        },
      });
      expect(item.attemptId, isNotEmpty);
      expect(item.effectiveScoreRatio, 0.5);
      expect(item.outcome, PracticeOutcome.partial);
    },
  );

  test('repository uses explicit reveal and answer sharing routes', () async {
    final calls = <String>[];
    Future<Map<String, dynamic>> request(
      String path, {
      String method = 'GET',
      Map<String, dynamic>? body,
      String? expectedScope,
    }) async {
      calls.add('$method $path ${body ?? {}}');
      return {
        'id': '11111111-1111-1111-1111-111111111111',
        'kind': 'problem',
        'revision': 1,
        'problem': {'title': '题', 'stem': {}, 'parts': []},
      };
    }

    final repository = CompetitionRepository(request, () => 'scope');
    await repository.getContent(
      '11111111-1111-1111-1111-111111111111',
      'problem',
      reveal: true,
    );
    await repository.revokeReviewer(
      '11111111-1111-1111-1111-111111111111',
      '不再负责',
    );
    expect(calls[0], contains('reveal=true'));
    expect(calls[1], contains("reason: 不再负责"));
  });
}
