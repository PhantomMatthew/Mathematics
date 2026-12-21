import 'dart:io';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:exercitare/features/notebook/learning_store.dart';

void main() {
  late Directory root;
  setUp(() async {
    root = Directory('.learning-store-test');
    await root.create();
  });
  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });
  Future<LearningStore> open([String account = 'api|alice']) =>
      LearningStore.open(account, directory: root);
  test(
    'automatic retry is bounded and manual retry preserves original ID',
    () async {
      final store = await open();
      final id = await store.enqueue('work', '/learning/works', 'POST', {
        'id': 'one',
      });
      var sent = 0;
      for (var i = 0; i < 5; i++) {
        await store.prepareAutomaticRetry();
        try {
          await store.replay((p, {required method, body}) async {
            sent++;
            throw Exception('offline');
          }, () async => true);
        } catch (_) {}
      }
      expect(sent, 3);
      expect(store.pending.single['state'], 'failed');
      await store.retry(id);
      await store.replay((p, {required method, body}) async {
        expect(body!['id'], 'one');
        return {};
      }, () async => true);
      expect(store.pending, isEmpty);
    },
  );
  test(
    'reopen preserves drafts and immutable stable mutation; accounts isolated',
    () async {
      final first = await open();
      await first.saveDraft('paper', {'text': 'one'});
      final payload = {'id': 'stable', 'answer': 'one'};
      final mutation = await first.enqueue(
        'paper',
        '/learning/papers',
        'POST',
        payload,
      );
      payload['answer'] = 'changed';
      final reopened = await open();
      expect(reopened.drafts['paper']['fields']['text'], 'one');
      expect(reopened.pending.single['id'], mutation);
      expect(reopened.pending.single['body']['answer'], 'one');
      expect((await open('api|bob')).pending, isEmpty);
      expect((await open('other-api|alice')).drafts, isEmpty);
      await reopened.replay(
        (p, {required method, body}) async => fail('wrong account replayed'),
        () async => false,
      );
      expect(reopened.pending.single['state'], 'queued');
    },
  );
  test(
    'tutor route survives reopen and isolates account and environment',
    () async {
      final first = await open('api-a|alice');
      expect(first.tutorRouteID, isEmpty);
      await first.saveTutorRouteID('glm');
      expect((await open('api-a|alice')).tutorRouteID, 'glm');
      expect((await open('api-a|bob')).tutorRouteID, isEmpty);
      expect((await open('api-b|alice')).tutorRouteID, isEmpty);
      await first.saveTutorRouteID('');
      expect((await open('api-a|alice')).tutorRouteID, isEmpty);
    },
  );
  test(
    'failure and conflict block dependencies; newer edit survives ack',
    () async {
      final store = await open();
      await store.saveDraft('work', {'answer': 'old'});
      final first = await store.enqueue('work', '/learning/works', 'POST', {
        'id': 'one',
      });
      await store.enqueue('feedback', '/learning/works/one/feedback', 'POST', {
        'feedback_id': 'two',
      });
      await expectLater(
        store.replay(
          (p, {required method, body}) async => throw Exception('offline'),
          () async => true,
        ),
        throwsException,
      );
      expect(store.pending.first['state'], 'failed');
      final reopened = await open();
      await reopened.saveDraft('work', {'answer': 'new'});
      await reopened.retry(first);
      final paths = <String>[];
      await reopened.replay((p, {required method, body}) async {
        paths.add(p);
        return {};
      }, () async => true);
      expect(paths, ['/learning/works', '/learning/works/one/feedback']);
      expect(reopened.drafts['work']['fields']['answer'], 'new');
      await reopened.enqueue('work', '/learning/papers/one', 'PUT', {
        'base_updated_at': 'old',
      });
      await expectLater(
        reopened.replay(
          (p, {required method, body}) async => throw Exception('HTTP 409'),
          () async => true,
        ),
        throwsException,
      );
      final conflict = reopened.pending.single;
      await reopened.retry(conflict['id'] as String);
      expect(reopened.pending.single['state'], 'conflict');
      expect(reopened.drafts['work']['fields']['answer'], 'new');
    },
  );
  test('crash while sending recovers same payload and mutation', () async {
    final store = await open();
    final id = await store.enqueue('work', '/learning/works', 'POST', {
      'id': 'stable',
    });
    final state = jsonDecode(await store.file.readAsString()) as Map;
    state['pending'][0]['state'] = 'sending';
    await store.file.writeAsString(jsonEncode(state), flush: true);
    final reopened = await open();
    expect(reopened.pending.single['state'], 'queued');
    expect(reopened.pending.single['id'], id);
    await reopened.replay((p, {required method, body}) async {
      expect(body!['id'], 'stable');
      return {};
    }, () async => true);
    expect((await open()).pending, isEmpty);
  });
}
