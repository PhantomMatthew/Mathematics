import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/features/notebook/notebook_workspace.dart';

void main() {
  testWidgets(
    'failed redo retains answer and reuses the submit UUID on explicit retry',
    (tester) async {
      final submitted = <Map<String, dynamic>>[];
      Future<Map<String, dynamic>> request(
        String path, {
        String method = 'GET',
        Map<String, dynamic>? body,
      }) async {
        if (method == 'POST') {
          submitted.add(Map<String, dynamic>.from(body!));
          if (submitted.length == 1) {
            throw StateError('offline');
          }
          return {'id': body['id']};
        }
        if (path.endsWith('learning-record')) {
          return {
            'dossier': {},
            'original_content': {'my_answer': 'immutable'},
            'updated_at': '2026-10-29T00:00:00Z',
          };
        }
        return {'items': []};
      }

      await tester.pumpWidget(
        MaterialApp(
          home: NotebookWorkspace(mistakeId: 'm1', request: request),
        ),
      );
      await tester.pumpAndSettle();
      final answer = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == '本次答案',
      );
      await tester.scrollUntilVisible(
        answer,
        400,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(answer, 'retry this draft');
      final submit = find.text('提交本次记录 / 重试提交');
      await tester.scrollUntilVisible(
        submit,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(submitted, hasLength(1));
      expect(submitted.single['answer'], 'retry this draft');
      await tester.scrollUntilVisible(
        answer,
        -250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        tester.widget<TextField>(answer).controller?.text,
        'retry this draft',
      );
      await tester.scrollUntilVisible(
        submit,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(submitted, hasLength(2));
      expect(submitted.last['id'], submitted.first['id']);
      expect(submitted.last['answer'], 'retry this draft');
      expect(submitted.last['is_correct'], isNull);
      expect(submitted.last.containsKey('mastery'), isFalse);
      expect(submitted.last.containsKey('original_content'), isFalse);
    },
  );

  testWidgets(
    'level three hint is not prefetched and requires explicit confirmation',
    (tester) async {
      final paths = <String>[];
      Future<Map<String, dynamic>> request(
        String path, {
        String method = 'GET',
        Map<String, dynamic>? body,
      }) async {
        paths.add(path);
        if (path.endsWith('learning-record')) {
          return {
            'original_content': {'my_answer': 'immutable'},
            'dossier': {},
            'updated_at': '2026-10-29T00:00:00Z',
          };
        }
        if (path.contains('/hints')) {
          return {'hint': 'recorded answer', 'answer_revealed': true};
        }
        return {'items': []};
      }

      await tester.pumpWidget(
        MaterialApp(
          home: NotebookWorkspace(mistakeId: 'm1', request: request),
        ),
      );
      await tester.pumpAndSettle();
      expect(paths.where((p) => p.contains('/hints')), isEmpty);
      final reveal = find.text('提示 3：明确揭示答案');
      await tester.scrollUntilVisible(
        reveal,
        400,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(reveal);
      await tester.pumpAndSettle();
      expect(paths.where((p) => p.contains('level=3')), isEmpty);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(paths.where((p) => p.contains('level=3')), isEmpty);
      await tester.tap(reveal);
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(paths.where((p) => p.contains('level=3')), hasLength(1));
    },
  );

  testWidgets(
    'failed dossier PUT retains text, wraps dossier and never edits original snapshot',
    (tester) async {
      Map<String, dynamic>? submitted;
      Future<Map<String, dynamic>> request(
        String path, {
        String method = 'GET',
        Map<String, dynamic>? body,
      }) async {
        if (method == 'PUT') {
          submitted = body;
          throw StateError('offline');
        }
        if (path.endsWith('learning-record')) {
          return {
            'original_content': {'my_answer': 'original'},
            'dossier': {},
            'updated_at': '2026-10-29T00:00:00Z',
          };
        }
        return {'items': []};
      }

      await tester.pumpWidget(
        MaterialApp(
          home: NotebookWorkspace(mistakeId: 'm1', request: request),
        ),
      );
      await tester.pumpAndSettle();
      final note = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == '个人笔记',
      );
      await tester.scrollUntilVisible(
        note,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.enterText(note, 'keep my unsaved note');
      final save = find.text('在线保存档案');
      await tester.scrollUntilVisible(
        save,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(submitted?['dossier']?['personal_note'], 'keep my unsaved note');
      expect(submitted?['base_updated_at'], '2026-10-29T00:00:00Z');
      expect(submitted?.containsKey('original_content'), isFalse);
      expect(
        (submitted?['dossier'] as Map).containsKey('original_answer'),
        isFalse,
      );
      await tester.scrollUntilVisible(
        note,
        -250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        tester.widget<TextField>(note).controller?.text,
        'keep my unsaved note',
      );
    },
  );
}
