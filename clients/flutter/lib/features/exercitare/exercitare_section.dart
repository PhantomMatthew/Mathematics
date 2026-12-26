import 'package:flutter/material.dart';

enum ExercitareSection {
  home('学习首页', '把每一次错误，变成下一次进步', Icons.home_outlined, Icons.home),
  review('今日复习', '先回忆，再看答案', Icons.today_outlined, Icons.today),
  mistakes('错题本', '整理、筛选并重新理解每一道错题', Icons.menu_book_outlined, Icons.menu_book),
  capture(
    '录入错题',
    '拍照、导入整页试卷，确认识别结果',
    Icons.photo_camera_outlined,
    Icons.photo_camera,
  ),
  tutor(
    'AI 导师',
    '先选择依据，再预览并确认每一次外发',
    Icons.auto_awesome_outlined,
    Icons.auto_awesome,
  ),
  practice('智能练习', '针对薄弱知识点和错题生成练习', Icons.quiz_outlined, Icons.quiz),
  graph(
    '知识图谱',
    '看清知识点之间的前后置关系',
    Icons.account_tree_outlined,
    Icons.account_tree,
  ),
  library(
    '资料库',
    '教材、笔记、整卷与个人学习档案',
    Icons.local_library_outlined,
    Icons.local_library,
  ),
  plan(
    '学习计划',
    '今日任务、整卷、分步检查与补救学习',
    Icons.calendar_month_outlined,
    Icons.calendar_month,
  ),
  stats('学习报告', '数据来自你的错题、练习和复习记录', Icons.insights_outlined, Icons.insights),
  compete(
    '竞赛训练',
    '竞赛轨道、授权题库与投稿审核',
    Icons.emoji_events_outlined,
    Icons.emoji_events,
  ),
  groups('班级与家庭', '班级作业、教师反馈与家庭授权', Icons.groups_outlined, Icons.groups),
  settings('设置', '账号、教材、通知与数据', Icons.settings_outlined, Icons.settings),
  models('模型与隐私', '了解 AI 功能的数据边界', Icons.tune_outlined, Icons.tune),
  export(
    '导出',
    '导出错题本与再测试卷',
    Icons.picture_as_pdf_outlined,
    Icons.picture_as_pdf,
  );

  const ExercitareSection(
    this.title,
    this.subtitle,
    this.icon,
    this.selectedIcon,
  );

  final String title;
  final String subtitle;
  final IconData icon;
  final IconData selectedIcon;

  static const primary = [
    ExercitareSection.home,
    ExercitareSection.review,
    ExercitareSection.mistakes,
    ExercitareSection.capture,
    ExercitareSection.tutor,
  ];

  static const navigation = [
    ExercitareSection.home,
    ExercitareSection.review,
    ExercitareSection.mistakes,
    ExercitareSection.capture,
    ExercitareSection.tutor,
    ExercitareSection.practice,
    ExercitareSection.graph,
    ExercitareSection.library,
    ExercitareSection.plan,
    ExercitareSection.stats,
    ExercitareSection.compete,
    ExercitareSection.groups,
  ];
}
