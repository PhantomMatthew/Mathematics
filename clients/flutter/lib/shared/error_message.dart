import 'dart:async';

import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/data/api/api_models.dart';
import 'package:math_mistakes/data/repository/app_repository.dart'
    show AvatarException;
import 'package:math_mistakes/data/repository/practice_repository.dart';
import 'package:math_mistakes/data/repository/tag_rules.dart';

const Map<String, String> _backendErrorMessages = {
  'CONSENT_REQUIRED': '加入班级需要勾选同意，向老师共享学习统计',
  'INVITE_NOT_FOUND': '邀请码不存在，请检查后重试',
  'INVITE_EXPIRED': '邀请码已过期，请联系老师重新生成',
  'INVITE_REVOKED': '邀请码已被撤销，请联系老师重新生成',
  'INVITE_EXHAUSTED': '邀请码使用次数已用完，请联系老师重新生成',
  'ALREADY_MEMBER': '你已经在该班级/机构中了',
  'CLASS_ARCHIVED': '该班级已归档，无法加入、布置或催交作业',
  'CLASS_FULL': '班级人数已满',
  'CLASS_LIMIT': '班级数量已达上限',
  'ORG_LIMIT': '机构数量已达上限',
  'ORG_ARCHIVED': '该机构已归档，仅可查看，无法创建班级或邀请码',
  'LAST_ADMIN': '至少需要保留一名管理员',
  'NO_STUDENTS': '班级里还没有学生，无法布置作业',
  'MISTAKE_DETAIL_DISABLED': '该班级未开启错题明细查看',
  'MISTAKE_DETAIL_NOT_CONSENTED': '该学生未同意向老师开放错题内容',
  'PERMISSION_DENIED': '没有权限执行此操作',
  'FORBIDDEN': '没有权限执行此操作',
  'NOT_FOUND': '内容不存在或你没有访问权限',
  'NO_SOURCE_MISTAKES': '该学生在此知识点下没有错题，无法出题',
  'QUOTA_EXCEEDED': '出题额度已用完，请稍后重试',
  'PRACTICE_ERROR': '练习集生成失败，可稍后重新派发',
  'UNAVAILABLE': '服务暂不可用，请稍后重试',
  'INVALID_AVATAR_KEY': '头像凭证无效，请重新选择图片',
  'AVATAR_NOT_UPLOADED': '头像尚未上传成功，请重试',
  'AVATAR_TOO_LARGE': '头像超过 1MB，请换一张更小的图片',
  'AVATAR_BAD_TYPE': '头像仅支持 JPG、PNG、WebP 图片',
  'UPSTREAM_ERROR': '存储服务暂不可用，请稍后重试',
  'ASSIGNMENT_WITHDRAWN': '该作业已撤回，无法再进行此操作',
  'ASSIGNMENT_EXPIRED': '作业已过期超过 7 天，不能再催交',
  'INVALID_NOTIFICATION_CATEGORY': '通知类别无效，请更新应用后重试',
  'INVALID_CATEGORY_VALUE': '通知类别开关值无效',
  'INVALID_QUIET_TIME': '免打扰时间格式无效，请选择 00:00–23:59 之间的时间',
  'INVALID_QUIET_HOURS': '免打扰需同时设置开始、结束时间和时区，且开始与结束不能相同',
  'INVALID_TIMEZONE': '时区无效，请填写 IANA 时区，例如 Asia/Shanghai',
  ...tagErrorMessages,
};

/// "X小时后可再次催交" from the server's retry-after seconds.
String nudgeTooSoonMessage(int? retryAfterS) {
  if (retryAfterS == null || retryAfterS <= 0) {
    return '催交过于频繁，请稍后再试';
  }
  if (retryAfterS < 3600) {
    return '${(retryAfterS / 60).ceil()}分钟后可再次催交';
  }
  return '${(retryAfterS / 3600).ceil()}小时后可再次催交';
}

/// Chinese text for a backend error code, or null when unknown.
String? backendErrorMessage(String code) => _backendErrorMessages[code];

String friendlyErrorMessage(Object error) {
  if (error is CatalogSelectionException) {
    return error.message;
  }
  if (error is AvatarException) {
    return error.message;
  }
  if (error is TagException) {
    return error.displayMessage;
  }
  if (error is ApiHttpException) {
    if (error.code == 'REJOIN_COOLDOWN') {
      return rejoinCooldownMessage(error.retryAfterS);
    }
    if (error.code == 'NUDGE_TOO_SOON') {
      return nudgeTooSoonMessage(error.retryAfterS);
    }
    final mapped = _backendErrorMessages[error.code];
    if (mapped != null) {
      return mapped;
    }
    if (error.message.isNotEmpty) {
      return error.message;
    }
  }
  if (error is PracticeException) {
    return error.message;
  }
  if (error is PracticeSubmissionException) {
    return error.message;
  }
  if (error is TimeoutException && error.message != null) {
    return error.message!;
  }
  return '操作失败，请检查网络后重试';
}

/// "退出后需等待约 X 天才能重新加入" from the server's retry-after seconds.
String rejoinCooldownMessage(int? retryAfterS) {
  if (retryAfterS == null || retryAfterS <= 0) {
    return '退出班级后需等待一段时间才能重新加入';
  }
  if (retryAfterS < 3600) {
    return '退出后需等待约 ${(retryAfterS / 60).ceil()} 分钟才能重新加入';
  }
  if (retryAfterS < 86400) {
    return '退出后需等待约 ${(retryAfterS / 3600).ceil()} 小时才能重新加入';
  }
  return '退出后需等待约 ${(retryAfterS / 86400).ceil()} 天才能重新加入';
}
