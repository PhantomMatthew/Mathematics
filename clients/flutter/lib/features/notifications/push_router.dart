import 'dart:async';

import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/practice.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:math_mistakes/features/classes/assignment_pages.dart';
import 'package:math_mistakes/features/classes/class_home_page.dart';
import 'package:math_mistakes/features/practice/practice_answer_page.dart';
import 'package:math_mistakes/features/practice/practice_result_page.dart';

sealed class PushTarget {
  const PushTarget();
}

/// Student assignment notifications: assigned / due_soon / nudge.
class PracticeSetTarget extends PushTarget {
  const PracticeSetTarget({
    required this.practiceSetId,
    this.assignmentId = '',
    this.classId = '',
  });

  final String practiceSetId;
  final String assignmentId;
  final String classId;
}

/// Teacher notification: assignment.due_summary.
class AssignmentTarget extends PushTarget {
  const AssignmentTarget({required this.assignmentId, this.classId = ''});

  final String assignmentId;
  final String classId;
}

final RegExp _practiceRoute = RegExp(r'^/practice/sets/([^/?#]+)$');
final RegExp _assignmentRoute = RegExp(
  r'^/classes/([^/?#]+)/assignments/([^/?#]+)$',
);

/// Maps an FCM data payload (all values strings) to a target, or null when
/// the message carries no supported route. Falls back to the data keys when
/// `route` is missing or malformed.
PushTarget? parsePushTarget(Map<String, dynamic> data) {
  String value(String key) => (data[key] as Object?)?.toString().trim() ?? '';
  final route = value('route');
  final classId = value('class_id');
  final assignmentId = value('assignment_id');
  final practiceMatch = _practiceRoute.firstMatch(route);
  if (practiceMatch != null) {
    return PracticeSetTarget(
      practiceSetId: Uri.decodeComponent(practiceMatch[1]!),
      assignmentId: assignmentId,
      classId: classId,
    );
  }
  final assignmentMatch = _assignmentRoute.firstMatch(route);
  if (assignmentMatch != null) {
    return AssignmentTarget(
      classId: Uri.decodeComponent(assignmentMatch[1]!),
      assignmentId: Uri.decodeComponent(assignmentMatch[2]!),
    );
  }
  if (route.isNotEmpty) {
    return null;
  }
  final practiceSetId = value('practice_set_id');
  if (practiceSetId.isNotEmpty) {
    return PracticeSetTarget(
      practiceSetId: practiceSetId,
      assignmentId: assignmentId,
      classId: classId,
    );
  }
  return null;
}

/// Opens notification targets. Targets that arrive before login or before the
/// navigator is mounted are kept and replayed once possible; unreachable
/// targets degrade to the class list instead of an error page.
class PushRouter {
  PushRouter(this.repository) {
    _subscription = repository.sessionChanges.listen((state) {
      if (state == AppSessionState.authenticated) {
        unawaited(_flush());
      }
    });
  }

  final AppRepository repository;
  final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
  late final StreamSubscription<AppSessionState> _subscription;
  PushTarget? _pending;
  bool _opening = false;

  Future<void> handle(Map<String, dynamic> data) async {
    final target = parsePushTarget(data);
    if (target == null) {
      return;
    }
    _pending = target;
    await _flush();
  }

  Future<void> _flush() async {
    final target = _pending;
    if (target == null || _opening || !repository.isAuthenticated) {
      return;
    }
    final navigator = navigatorKey.currentState;
    if (navigator == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _flush());
      return;
    }
    _pending = null;
    _opening = true;
    try {
      await _open(navigator, target);
    } catch (_) {
      _fallback(navigator, target);
    } finally {
      _opening = false;
    }
  }

  Future<void> _open(NavigatorState navigator, PushTarget target) async {
    switch (target) {
      case PracticeSetTarget():
        if (await _withdrawn(target.assignmentId)) {
          _fallback(navigator, target);
          return;
        }
        final detail = await repository.practice.getPracticeSet(
          target.practiceSetId,
        );
        final finished = detail.set.status == PracticeSetStatus.finished;
        unawaited(
          navigator.push<void>(
            MaterialPageRoute(
              builder: (_) => finished
                  ? PracticeResultPage(setId: target.practiceSetId)
                  : PracticeAnswerPage(setId: target.practiceSetId),
            ),
          ),
        );
      case AssignmentTarget():
        final assignment = await repository.org.api.getAssignment(
          target.assignmentId,
        );
        unawaited(
          navigator.push<void>(
            MaterialPageRoute(
              builder: (_) => AssignmentDetailPage(
                assignmentId: target.assignmentId,
                title: assignment.title,
              ),
            ),
          ),
        );
    }
  }

  /// Best effort: an unknown state counts as not withdrawn.
  Future<bool> _withdrawn(String assignmentId) async {
    if (assignmentId.isEmpty) {
      return false;
    }
    try {
      final mine = await repository.org.api.listMyAssignments();
      return mine.any((item) => item.id == assignmentId && item.withdrawn);
    } catch (_) {
      return false;
    }
  }

  void _fallback(NavigatorState navigator, PushTarget target) {
    final classId = switch (target) {
      PracticeSetTarget() => target.classId,
      AssignmentTarget() => target.classId,
    };
    if (classId.isNotEmpty) {
      unawaited(
        navigator.push<void>(
          MaterialPageRoute(builder: (_) => const ClassHomePage()),
        ),
      );
    }
  }

  Future<void> dispose() => _subscription.cancel();
}
