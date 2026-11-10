import 'json_utils.dart';

abstract final class OrgRole {
  static const String orgAdmin = 'ORG_ADMIN';
  static const String teacher = 'TEACHER';
  static const String student = 'STUDENT';

  static String label(String role) {
    switch (role) {
      case orgAdmin:
        return '机构管理员';
      case teacher:
        return '教师';
      case student:
        return '学生';
    }
    return role;
  }
}

DateTime? _tryDate(Object? value) {
  if (value is! String || value.isEmpty) {
    return null;
  }
  return DateTime.tryParse(value)?.toUtc();
}

class Org {
  const Org({
    required this.id,
    this.name = '',
    this.orgType = '',
    this.myRole = '',
    this.archived = false,
  });

  factory Org.fromJson(JsonObject json) {
    return Org(
      id: jsonString(json, 'id'),
      name: jsonString(json, 'name'),
      orgType: jsonString(json, 'org_type'),
      myRole: jsonString(json, 'my_role'),
      archived: jsonBool(json, 'archived'),
    );
  }

  final bool archived;
  final String id;
  final String name;
  final String orgType;
  final String myRole;

  bool get isAdmin => myRole == OrgRole.orgAdmin;
}

class SchoolClass {
  const SchoolClass({
    required this.id,
    this.orgId = '',
    this.orgName = '',
    this.name = '',
    this.grade = 0,
    this.subjectId = 0,
    this.allowMistakeDetail = false,
    this.archived = false,
    this.myRole = '',
    this.studentCount = 0,
    this.teacherCount = 0,
    this.myShareMistakeDetail = false,
    this.myStatsConsentAt,
  });

  factory SchoolClass.fromJson(JsonObject json) {
    return SchoolClass(
      id: jsonString(json, 'id'),
      orgId: jsonString(json, 'org_id'),
      orgName: jsonString(json, 'org_name'),
      name: jsonString(json, 'name'),
      grade: jsonInt(json, 'grade'),
      subjectId: jsonInt(json, 'subject_id'),
      allowMistakeDetail: jsonBool(json, 'allow_mistake_detail'),
      archived: jsonBool(json, 'archived'),
      myRole: jsonString(json, 'my_role'),
      studentCount: jsonInt(json, 'student_count'),
      teacherCount: jsonInt(json, 'teacher_count'),
      myShareMistakeDetail: jsonBool(json, 'my_share_mistake_detail'),
      myStatsConsentAt: _tryDate(json['my_stats_consent_at']),
    );
  }

  final String id;
  final String orgId;
  final String orgName;
  final String name;
  final int grade;
  final int subjectId;
  final bool allowMistakeDetail;
  final bool archived;
  final String myRole;
  final int studentCount;
  final int teacherCount;
  final bool myShareMistakeDetail;
  final DateTime? myStatsConsentAt;

  bool get isTeacher => myRole == OrgRole.teacher;
  bool get isStudent => myRole == OrgRole.student;
}

class ClassMember {
  const ClassMember({
    required this.userId,
    this.nickname = '',
    this.grade = 0,
    this.role = '',
    this.statsConsentAt,
    this.shareMistakeDetail = false,
  });

  factory ClassMember.fromJson(JsonObject json) {
    return ClassMember(
      userId: jsonString(json, 'user_id'),
      nickname: jsonString(json, 'nickname'),
      grade: jsonInt(json, 'grade'),
      role: jsonString(json, 'role'),
      statsConsentAt: _tryDate(json['stats_consent_at']),
      shareMistakeDetail: jsonBool(json, 'share_mistake_detail'),
    );
  }

  final String userId;
  final String nickname;
  final int grade;
  final String role;
  final DateTime? statsConsentAt;
  final bool shareMistakeDetail;
}

class Invite {
  const Invite({
    required this.id,
    this.code = '',
    this.role = '',
    this.status = '',
    this.maxUses = 0,
    this.useCount = 0,
    this.expiresAt,
  });

  factory Invite.fromJson(JsonObject json) {
    return Invite(
      id: jsonString(json, 'id'),
      code: jsonString(json, 'code'),
      role: jsonString(json, 'role'),
      status: jsonString(json, 'status'),
      maxUses: jsonInt(json, 'max_uses'),
      useCount: jsonInt(json, 'use_count'),
      expiresAt: _tryDate(json['expires_at']),
    );
  }

  final String id;
  final String code;
  final String role;
  final String status;
  final int maxUses;
  final int useCount;
  final DateTime? expiresAt;

  bool get isActive => status == 'ACTIVE';
}

class InvitePreview {
  const InvitePreview({
    this.orgName = '',
    this.className = '',
    this.role = '',
    this.teacherNicknames = const <String>[],
    this.status = '',
    this.requiresConsent = false,
    this.sharedWithTeacher = const <String>[],
    this.alreadyMember = false,
  });

  factory InvitePreview.fromJson(JsonObject json) {
    return InvitePreview(
      orgName: jsonString(json, 'org_name'),
      className: jsonString(json, 'class_name'),
      role: jsonString(json, 'role'),
      teacherNicknames: jsonList(
        json,
        'teacher_nicknames',
      ).map((value) => '$value').toList(growable: false),
      status: jsonString(json, 'status'),
      requiresConsent: jsonBool(json, 'requires_consent'),
      sharedWithTeacher: jsonList(
        json,
        'shared_with_teacher',
      ).map((value) => '$value').toList(growable: false),
      alreadyMember: jsonBool(json, 'already_member'),
    );
  }

  final String orgName;
  final String className;
  final String role;
  final List<String> teacherNicknames;
  final String status;
  final bool requiresConsent;
  final List<String> sharedWithTeacher;
  final bool alreadyMember;

  bool get isActive => status.isEmpty || status == 'ACTIVE';
}

class JoinResult {
  const JoinResult({this.orgId = '', this.classId = '', this.role = ''});

  factory JoinResult.fromJson(JsonObject json) {
    return JoinResult(
      orgId: jsonString(json, 'org_id'),
      classId: jsonString(json, 'class_id'),
      role: jsonString(json, 'role'),
    );
  }

  final String orgId;
  final String classId;
  final String role;
}

class ClassKpWeakness {
  const ClassKpWeakness({
    required this.kpId,
    this.kpName = '',
    this.studentsAffected = 0,
    this.mistakeCount = 0,
    this.unmasteredCount = 0,
    this.totalLapses = 0,
    this.weaknessScore = 0,
  });

  factory ClassKpWeakness.fromJson(JsonObject json) {
    return ClassKpWeakness(
      kpId: tryJsonInt(json['kp_id']) ?? 0,
      kpName: jsonString(json, 'kp_name'),
      studentsAffected: jsonInt(json, 'students_affected'),
      mistakeCount: jsonInt(json, 'mistake_count'),
      unmasteredCount: jsonInt(json, 'unmastered_count'),
      totalLapses: jsonInt(json, 'total_lapses'),
      weaknessScore: jsonDouble(json, 'weakness_score'),
    );
  }

  final int kpId;
  final String kpName;
  final int studentsAffected;
  final int mistakeCount;
  final int unmasteredCount;
  final int totalLapses;
  final double weaknessScore;
}

class ClassStats {
  const ClassStats({
    this.windowDays = 0,
    this.studentCount = 0,
    this.totalMistakes = 0,
    this.unmasteredMistakes = 0,
    this.newMistakes = 0,
    this.masteredInWindow = 0,
    this.reviewsDone = 0,
    this.studentsReviewed = 0,
    this.reviewParticipationRate = 0,
    this.overdueReviews = 0,
    this.weakKps = const <ClassKpWeakness>[],
    this.aggregateOnly = true,
    this.suppressed = false,
    this.minCohort = 0,
    this.snapshotAt,
    this.minTenureDays = 0,
    this.countsRounded = false,
    this.roundingStep = 0,
  });

  factory ClassStats.fromJson(JsonObject json) {
    return ClassStats(
      windowDays: jsonInt(json, 'window_days'),
      studentCount: jsonInt(json, 'student_count'),
      totalMistakes: jsonInt(json, 'total_mistakes'),
      unmasteredMistakes: jsonInt(json, 'unmastered_mistakes'),
      newMistakes: jsonInt(json, 'new_mistakes'),
      masteredInWindow: jsonInt(json, 'mastered_in_window'),
      reviewsDone: jsonInt(json, 'reviews_done'),
      studentsReviewed: jsonInt(json, 'students_reviewed'),
      reviewParticipationRate: jsonDouble(json, 'review_participation_rate'),
      overdueReviews: jsonInt(json, 'overdue_reviews'),
      weakKps: jsonList(json, 'weak_kps')
          .map((value) => ClassKpWeakness.fromJson(asJsonObject(value)))
          .toList(growable: false),
      aggregateOnly: jsonBool(json, 'aggregate_only', true),
      suppressed: jsonBool(json, 'suppressed'),
      minCohort: jsonInt(json, 'min_cohort'),
      snapshotAt: _tryDate(json['snapshot_at']),
      minTenureDays: jsonInt(json, 'min_tenure_days'),
      countsRounded: jsonBool(json, 'counts_rounded'),
      roundingStep: jsonInt(json, 'rounding_step'),
    );
  }

  final int windowDays;
  final int studentCount;
  final int totalMistakes;
  final int unmasteredMistakes;
  final int newMistakes;
  final int masteredInWindow;
  final int reviewsDone;
  final int studentsReviewed;
  final double reviewParticipationRate;
  final int overdueReviews;
  final List<ClassKpWeakness> weakKps;
  final bool aggregateOnly;
  final bool suppressed;
  final int minCohort;
  final DateTime? snapshotAt;
  final int minTenureDays;
  final bool countsRounded;
  final int roundingStep;
}

class AssignmentStudent {
  const AssignmentStudent({
    this.userId = '',
    this.nickname = '',
    this.status = '',
    this.failCode = '',
    this.practiceSetId = '',
    this.practiceStatus = '',
    this.hasScore = false,
    this.score = 0,
    this.answerShared = false,
  });

  factory AssignmentStudent.fromJson(JsonObject json) {
    return AssignmentStudent(
      userId: jsonString(json, 'user_id'),
      nickname: jsonString(json, 'nickname'),
      status: jsonString(json, 'status'),
      failCode: jsonString(json, 'fail_code'),
      practiceSetId: jsonString(json, 'practice_set_id'),
      practiceStatus: jsonString(json, 'practice_status'),
      hasScore: jsonBool(json, 'has_score'),
      score: jsonDouble(json, 'score'),
      answerShared: jsonBool(json, 'answer_shared'),
    );
  }

  final String userId;
  final String nickname;
  final String status;
  final String failCode;
  final String practiceSetId;
  final String practiceStatus;
  final bool hasScore;
  final double score;
  final bool answerShared;

  bool get failed => status == 'FAILED';
  bool get finished => practiceStatus == 'FINISHED';
}

class AssignmentProgress {
  const AssignmentProgress({
    this.total = 0,
    this.assigned = 0,
    this.failed = 0,
    this.inProgress = 0,
    this.finished = 0,
    this.avgScore = 0,
    this.scored = 0,
  });

  factory AssignmentProgress.fromJson(JsonObject json) {
    return AssignmentProgress(
      total: jsonInt(json, 'total'),
      assigned: jsonInt(json, 'assigned'),
      failed: jsonInt(json, 'failed'),
      inProgress: jsonInt(json, 'in_progress'),
      finished: jsonInt(json, 'finished'),
      avgScore: jsonDouble(json, 'avg_score'),
      scored: jsonInt(json, 'scored'),
    );
  }

  final int total;
  final int assigned;
  final int failed;
  final int inProgress;
  final int finished;
  final double avgScore;
  final int scored;
}

class Assignment {
  const Assignment({
    required this.id,
    this.classId = '',
    this.className = '',
    this.title = '',
    this.kpId = 0,
    this.kpName = '',
    this.perMistake = 0,
    this.timeLimitS = 0,
    this.dueAt,
    this.createdAt,
    this.withdrawn = false,
    this.reminderOffsetsHours = const <int>[],
    this.progress = const AssignmentProgress(),
    this.students = const <AssignmentStudent>[],
    this.kind = 'kp_variant',
    this.bankPaperId = '',
    this.bankPaperRevision = 0,
    this.bankPaperTitle = '',
    this.answerReviewEnabled = false,
    this.maxTotal = 0,
  });

  factory Assignment.fromJson(JsonObject json) {
    return Assignment(
      id: jsonString(json, 'id'),
      classId: jsonString(json, 'class_id'),
      className: jsonString(json, 'class_name'),
      title: jsonString(json, 'title'),
      kpId: tryJsonInt(json['kp_id']) ?? 0,
      kpName: jsonString(json, 'kp_name'),
      perMistake: jsonInt(json, 'per_mistake'),
      timeLimitS: jsonInt(json, 'time_limit_s'),
      dueAt: _tryDate(json['due_at']),
      createdAt: _tryDate(json['created_at']),
      withdrawn: jsonBool(json, 'withdrawn'),
      reminderOffsetsHours: jsonIntList(json, 'reminder_offsets_hours'),
      progress: AssignmentProgress.fromJson(asJsonObject(json['progress'])),
      students: jsonList(json, 'students')
          .map((value) => AssignmentStudent.fromJson(asJsonObject(value)))
          .toList(growable: false),
      kind: jsonString(json, 'kind', 'kp_variant'),
      bankPaperId: jsonString(json, 'bank_paper_id'),
      bankPaperRevision: jsonInt(json, 'bank_paper_revision'),
      bankPaperTitle: jsonString(json, 'bank_paper_title'),
      answerReviewEnabled: jsonBool(json, 'answer_review_enabled'),
      maxTotal: jsonDouble(json, 'max_total'),
    );
  }

  final String id;
  final String classId;
  final String className;
  final String title;
  final int kpId;
  final String kpName;
  final int perMistake;
  final int timeLimitS;
  final DateTime? dueAt;
  final DateTime? createdAt;
  final bool withdrawn;

  /// Hours before [dueAt] at which reminders fire (teacher view only).
  final List<int> reminderOffsetsHours;
  final AssignmentProgress progress;
  final List<AssignmentStudent> students;
  final String kind;
  final String bankPaperId;
  final int bankPaperRevision;
  final String bankPaperTitle;
  final bool answerReviewEnabled;
  final double maxTotal;

  bool get isBankPaper => kind == 'bank_paper';

  /// Student view: the single row that belongs to the caller.
  AssignmentStudent? get mine => students.isEmpty ? null : students.first;
}
