import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/auth.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/core/models/review.dart';
import 'package:math_mistakes/core/models/sync.dart';

void main() {
  group('auth models', () {
    test('TokenPair and User use snake_case and UTC RFC3339', () {
      final pair = TokenPair.fromJson(<String, dynamic>{
        'access_token': 'access',
        'access_token_ttl_s': 1800,
        'refresh_token': 'refresh',
        'refresh_token_ttl_s': 2592000,
        'saved_at_epoch_s': 1000,
        'user': <String, dynamic>{
          'id': 'user-1',
          'phone': '138****1234',
          'nickname': 'Learner',
          'grade': 9,
          'avatar_url': 'https://example.com/avatar.png',
          'created_at': '2026-10-09T08:00:00+08:00',
          'future_user_field': true,
        },
        'future_token_field': 'ignored',
      });

      expect(pair.accessToken, 'access');
      expect(pair.accessTokenTtlS, 1800);
      expect(pair.savedAtEpochSec, 1000);
      expect(pair.user!.id, 'user-1');
      expect(pair.user!.createdAt, DateTime.parse('2026-10-09T00:00:00Z'));
      expect(pair.user!.createdAt!.isUtc, isTrue);

      final json = pair.toJson();
      expect(json['access_token'], 'access');
      expect(json['saved_at_epoch_s'], 1000);
      expect(json, isNot(contains('accessToken')));
      final userJson = json['user'] as Map<String, dynamic>;
      expect(userJson['avatar_url'], 'https://example.com/avatar.png');
      expect(userJson['created_at'], '2026-10-09T00:00:00Z');
      expect(TokenPair.fromJson(json).user!.nickname, 'Learner');
    });

    test('access validity includes the 60 second safety margin', () {
      const pair = TokenPair(
        accessToken: 'access',
        accessTokenTtlS: 600,
        refreshToken: 'refresh',
        savedAtEpochSec: 1000,
      );

      expect(pair.isAccessValid(1539), isTrue);
      expect(pair.isAccessValid(1540), isFalse);
      expect(pair.copyWith(savedAtEpochSec: 0).isAccessValid(1000), isFalse);
      expect(pair.copyWith(accessTokenTtlS: 0).isAccessValid(1000), isFalse);
    });

    test('missing optional User fields use defaults', () {
      final user = User.fromJson(<String, dynamic>{
        'id': 'user-1',
        'unknown': <String, dynamic>{'nested': true},
      });

      expect(user.phone, '');
      expect(user.nickname, '');
      expect(user.grade, 0);
      expect(user.createdAt, isNull);
    });
  });

  group('mistake models', () {
    test('Mistake decodes nested content and ignores unknown fields', () {
      final mistake = Mistake.fromJson(<String, dynamic>{
        'id': 'mistake-1',
        'subject_id': 1,
        'content': <String, dynamic>{
          'stem_text': '1 + 1 = ?',
          'stem_latex': r'1+1=?',
          'images': <String>['https://example.com/stem.png'],
          'options': <dynamic>[
            <String, dynamic>{
              'key': 'A',
              'text': '2',
              'future_option_field': 1,
            },
            <String, dynamic>{'key': 'B', 'text': '3'},
          ],
          'answer': 'A',
          'my_answer': 'B',
          'analysis': 'Addition',
          'note_images': <String>['https://example.com/note.png'],
          'future_content_field': 'ignored',
        },
        'mastery': 'REVIEWING',
        'ocr_status': 'DONE',
        'source': 'Midterm',
        'difficulty': 3,
        'tag_ids': <String>['tag-1'],
        'kp_ids': <int>[101, 102],
        'created_at': '2026-10-09T08:00:00+08:00',
        'updated_at': '2026-10-09T09:30:00Z',
        'future_mistake_field': 'ignored',
      });

      expect(mistake.content.options, hasLength(2));
      expect(mistake.content.options.first.key, 'A');
      expect(mistake.content.options.first.text, '2');
      expect(mistake.mastery, 'REVIEWING');
      expect(mistake.ocrStatus, 'DONE');
      expect(mistake.kpIds, <int>[101, 102]);
      expect(mistake.createdAt, DateTime.parse('2026-10-09T00:00:00Z'));

      final json = mistake.toJson();
      expect(json['subject_id'], 1);
      expect(json['ocr_status'], 'DONE');
      expect(json['created_at'], '2026-10-09T00:00:00Z');
      expect(json, isNot(contains('subjectId')));

      final edited = mistake.copyWith(
        source: 'Homework',
        content: mistake.content.copyWith(answer: 'B'),
      );
      expect(edited.source, 'Homework');
      expect(edited.content.answer, 'B');
      expect(mistake.content.answer, 'A');
    });

    test('Tag distinguishes system tags and serializes nullable user_id', () {
      final tag = Tag.fromJson(<String, dynamic>{
        'id': 'tag-1',
        'user_id': null,
        'name': 'Careless',
        'type': 'CAUSE',
        'sort_order': 2,
        'created_at': '2026-10-09T08:00:00+08:00',
        'updated_at': '',
        'unknown': true,
      });

      expect(tag.isSystem, isTrue);
      expect(tag.type, 'CAUSE');
      expect(tag.updatedAt, isNull);
      expect(tag.toJson(), containsPair('user_id', null));
      expect(tag.toJson()['created_at'], '2026-10-09T00:00:00Z');
      expect(tag.copyWith(userId: 'user-1').isSystem, isFalse);
    });
  });

  group('review models', () {
    test('ReviewPlan and ReviewLog preserve string enums and UTC times', () {
      final plan = ReviewPlan.fromJson(<String, dynamic>{
        'id': 'plan-1',
        'mistake_id': 'mistake-1',
        'next_review_at': '2026-10-09T08:30:00.123+08:00',
        'interval_days': 6.3,
        'ease_factor': 2.5,
        'review_count': 2,
        'lapse_count': 1,
        'consecutive_remembered': 2,
        'mastery': 'REVIEWING',
        'unknown': 'ignored',
      });
      final log = ReviewLog.fromJson(<String, dynamic>{
        'id': 'log-1',
        'plan_id': 'plan-1',
        'mistake_id': 'mistake-1',
        'grade': 'FUZZY',
        'duration_ms': 1250,
        'reviewed_at': '2026-10-09T08:00:00+08:00',
        'unknown': 'ignored',
      });

      expect(plan.mastery, Mastery.reviewing);
      expect(plan.nextReviewAt!.isUtc, isTrue);
      expect(plan.toJson()['next_review_at'], '2026-10-09T00:30:00.123Z');
      expect(log.grade, Grade.fuzzy);
      expect(log.toJson()['grade'], 'FUZZY');
      expect(log.toJson()['reviewed_at'], '2026-10-09T00:00:00Z');
      expect(log.copyWith(grade: Grade.remembered).grade, 'REMEMBERED');
    });

    test('ReviewState decodes the algorithm state shape', () {
      final state = ReviewState.fromJson(<String, dynamic>{
        'interval_days': 15.8,
        'ease_factor': 2.5,
        'review_count': 3,
        'lapse_count': 0,
        'consecutive_remembered': 3,
        'mastery': 'MASTERED',
        'unknown': 42,
      });

      expect(state.mastery, Mastery.mastered);
      expect(state.toJson()['consecutive_remembered'], 3);
      expect(state.toJson()['mastery'], 'MASTERED');
      expect(state.copyWith(reviewCount: 4).reviewCount, 4);
    });
  });

  group('catalog models', () {
    test('catalog DTOs decode nullable fields and snake_case keys', () {
      final subject = Subject.fromJson(<String, dynamic>{
        'id': 1,
        'name': 'Math',
        'sort_order': 10,
        'unknown': true,
      });
      final point = KnowledgePoint.fromJson(<String, dynamic>{
        'id': 101,
        'code': 'math.junior.9.2.1',
        'subject_id': 1,
        'parent_id': 100,
        'name': 'Quadratic equations',
        'level': 3,
        'grade_range': <int>[9, 9],
        'sort_order': 5,
        'unknown': true,
      });
      final edge = KnowledgeEdge.fromJson(<String, dynamic>{
        'id': 1001,
        'from_kp': 100,
        'to_kp': 101,
        'type': 'PREREQUISITE',
        'weight': 0.75,
        'unknown': true,
      });

      expect(subject.toJson()['sort_order'], 10);
      expect(point.gradeRange, <int>[9, 9]);
      expect(point.toJson()['parent_id'], 100);
      expect(point.copyWith(name: 'Roots').name, 'Roots');
      expect(edge.type, 'PREREQUISITE');
      expect(edge.toJson()['from_kp'], 100);
      expect(edge.toJson()['weight'], 0.75);
    });
  });

  group('sync models', () {
    test('push DTOs preserve operations, statuses, payloads and times', () {
      final mutationJson = <String, dynamic>{
        'mutation_id': 'mutation-1',
        'entity_type': 'mistake',
        'entity_id': 'mistake-1',
        'op': 'create',
        'base_seq': 0,
        'client_updated_at': '2026-10-09T08:30:00+08:00',
        'payload': <String, dynamic>{'source': 'Midterm'},
        'unknown': true,
      };
      final request = PushRequest.fromJson(<String, dynamic>{
        'scope': 'user_data',
        'mutations': <dynamic>[mutationJson],
        'unknown': true,
      });
      final response = PushResponse.fromJson(<String, dynamic>{
        'scope': 'user_data',
        'results': <dynamic>[
          <String, dynamic>{
            'mutation_id': 'mutation-1',
            'status': 'conflict',
            'entity_id': 'mistake-1',
            'entity_type': 'mistake',
            'sync_seq': 10245,
            'server_version': <String, dynamic>{'source': 'Server'},
            'code': '',
            'message': '',
            'unknown': true,
          },
        ],
        'server_time': '2026-10-09T08:30:01.123+08:00',
        'unknown': true,
      });

      final mutation = request.mutations.single;
      expect(mutation.op, SyncOps.create);
      expect(mutation.clientUpdatedAt.isUtc, isTrue);
      expect(mutation.toJson()['client_updated_at'], '2026-10-09T00:30:00Z');
      expect(mutation.toJson()['payload'], <String, dynamic>{
        'source': 'Midterm',
      });
      expect(request.scope, SyncScopes.userData);
      expect(response.results.single.status, MutationStatus.conflict);
      expect(response.results.single.serverVersion!['source'], 'Server');
      expect(response.toJson()['server_time'], '2026-10-09T00:30:01.123Z');
    });

    test('pull DTOs decode changes and numeric catalog entity ids', () {
      final response = PullResponse.fromJson(<String, dynamic>{
        'scope': 'catalog',
        'changes': <dynamic>[
          <String, dynamic>{
            'sync_seq': 10232,
            'entity_type': 'knowledge_point',
            'entity_id': 101,
            'op': 'upsert',
            'updated_at': '2026-10-09T08:31:00+08:00',
            'payload': <String, dynamic>{'name': 'Quadratic equations'},
            'unknown': true,
          },
          <String, dynamic>{
            'sync_seq': 10233,
            'entity_type': 'knowledge_point',
            'entity_id': '102',
            'op': 'delete',
          },
        ],
        'next_cursor': 10233,
        'has_more': false,
        'server_time': '2026-10-09T08:31:02+08:00',
        'unknown': true,
      });

      expect(response.scope, SyncScopes.catalog);
      expect(response.nextCursor, 10233);
      expect(response.changes.first.entityId, '101');
      expect(response.changes.first.op, SyncOps.upsert);
      expect(response.changes.first.updatedAt!.isUtc, isTrue);
      expect(response.changes.last.payload, isNull);
      expect(response.changes.last.updatedAt, isNull);
      expect(response.toJson()['server_time'], '2026-10-09T00:31:02Z');
      expect(response.toJson()['next_cursor'], 10233);
    });
  });
}
