import 'package:dio/dio.dart';
import 'package:math_mistakes/core/models/notification_preferences.dart';
import 'package:math_mistakes/core/models/org.dart';

/// Online-only class/org endpoints; never part of the sync SSOT.
abstract interface class OrgApi {
  Future<Org> createOrg(
    String name, {
    String orgType,
    CancelToken? cancelToken,
  });

  Future<List<Org>> listOrgs({CancelToken? cancelToken});

  Future<List<ClassMember>> listOrgMembers(
    String orgId, {
    CancelToken? cancelToken,
  });

  Future<Invite> createOrgInvite(
    String orgId, {
    int? maxUses,
    int? expiresInHours,
    CancelToken? cancelToken,
  });

  Future<List<Invite>> listOrgInvites(String orgId, {CancelToken? cancelToken});

  Future<SchoolClass> createClass(
    String orgId, {
    required String name,
    int? grade,
    int? subjectId,
    CancelToken? cancelToken,
  });

  Future<List<SchoolClass>> listMyClasses({CancelToken? cancelToken});

  Future<SchoolClass> updateClass(
    String classId, {
    String? name,
    int? grade,
    bool? allowMistakeDetail,
    CancelToken? cancelToken,
  });

  Future<SchoolClass> archiveClass(String classId, {CancelToken? cancelToken});

  Future<List<ClassMember>> listClassMembers(
    String classId, {
    String? role,
    CancelToken? cancelToken,
  });

  Future<void> removeClassMember(
    String classId,
    String userId, {
    CancelToken? cancelToken,
  });

  Future<void> leaveClass(String classId, {CancelToken? cancelToken});

  Future<ClassMember> setClassConsent(
    String classId, {
    required bool shareMistakeDetail,
    CancelToken? cancelToken,
  });

  Future<Invite> createClassInvite(
    String classId, {
    String role,
    int? maxUses,
    int? expiresInHours,
    CancelToken? cancelToken,
  });

  Future<List<Invite>> listClassInvites(
    String classId, {
    CancelToken? cancelToken,
  });

  Future<Invite> revokeInvite(String inviteId, {CancelToken? cancelToken});

  Future<InvitePreview> previewInvite(String code, {CancelToken? cancelToken});

  Future<JoinResult> joinByInvite(
    String code, {
    required bool consent,
    CancelToken? cancelToken,
  });

  Future<ClassStats> getClassStats(
    String classId, {
    int? days,
    int? subjectId,
    int? top,
    CancelToken? cancelToken,
  });

  Future<Assignment> createAssignment(
    String classId, {
    required String title,
    required int kpId,
    int? perMistake,
    int? timeLimitS,
    DateTime? dueAt,
    List<String>? studentIds,
    List<int>? reminderOffsetsHours,
    CancelToken? cancelToken,
  });

  Future<Assignment> updateAssignment(
    String assignmentId, {
    bool setDueAt = false,
    DateTime? dueAt,
    List<int>? reminderOffsetsHours,
    CancelToken? cancelToken,
  });

  Future<int> nudgeAssignment(String assignmentId, {CancelToken? cancelToken});

  Future<NotificationPreferences> getNotificationPreferences({
    CancelToken? cancelToken,
  });

  Future<NotificationPreferences> putNotificationPreferences(
    NotificationPreferences preferences, {
    CancelToken? cancelToken,
  });

  Future<List<Assignment>> listClassAssignments(
    String classId, {
    CancelToken? cancelToken,
  });

  Future<Assignment> getAssignment(
    String assignmentId, {
    CancelToken? cancelToken,
  });

  Future<Assignment> redispatchAssignment(
    String assignmentId, {
    CancelToken? cancelToken,
  });

  Future<Assignment> withdrawAssignment(
    String assignmentId, {
    CancelToken? cancelToken,
  });

  Future<List<Assignment>> listMyAssignments({CancelToken? cancelToken});
}

class ClassHome {
  const ClassHome({
    this.classes = const <SchoolClass>[],
    this.orgs = const <Org>[],
  });

  final List<SchoolClass> classes;
  final List<Org> orgs;

  /// Orgs where the user can create classes (admin or teacher).
  List<Org> get manageableOrgs => orgs
      .where(
        (org) =>
            !org.archived &&
            (org.myRole == OrgRole.orgAdmin || org.myRole == OrgRole.teacher),
      )
      .toList(growable: false);

  bool get isTeacherOrAdmin =>
      orgs.any((org) => org.myRole == OrgRole.orgAdmin) ||
      manageableOrgs.isNotEmpty ||
      classes.any((value) => value.isTeacher);

  bool isOrgArchived(String orgId) =>
      orgs.any((org) => org.id == orgId && org.archived);
}

class OrgRepository {
  const OrgRepository(this.api);

  final OrgApi api;

  /// Classes are required; orgs are best effort (role-aware UI only).
  Future<ClassHome> loadHome() async {
    final classesFuture = api.listMyClasses();
    List<Org> orgs;
    try {
      orgs = await api.listOrgs();
    } catch (_) {
      orgs = const <Org>[];
    }
    return ClassHome(classes: await classesFuture, orgs: orgs);
  }
}
