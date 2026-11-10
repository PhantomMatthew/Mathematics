import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/org.dart';
import 'package:math_mistakes/data/repository/competition_repository.dart';
import 'package:math_mistakes/features/classes/async_section.dart';
import 'package:math_mistakes/features/practice/practice_answer_page.dart';
import 'package:math_mistakes/features/practice/practice_result_page.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

class MyAssignmentsPage extends StatelessWidget {
  const MyAssignmentsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final api = AppScope.repositoryOf(context).org.api;
    return Scaffold(
      appBar: AppBar(title: const Text('我的作业')),
      body: AsyncSection<List<Assignment>>(
        load: api.listMyAssignments,
        builder: (context, items, reload) {
          if (items.isEmpty) {
            return const Center(child: Text('暂无作业'));
          }
          return RefreshIndicator(
            onRefresh: reload,
            child: ListView(
              padding: const EdgeInsets.all(12),
              children: [
                for (final item in items)
                  _AssignmentCard(item: item, onChanged: reload),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _AssignmentCard extends StatelessWidget {
  const _AssignmentCard({required this.item, required this.onChanged});

  final Assignment item;
  final Future<void> Function() onChanged;

  @override
  Widget build(BuildContext context) {
    final mine = item.mine;
    final setId = mine?.practiceSetId ?? '';
    final finished = mine?.finished ?? false;
    final failed = mine?.failed ?? false;
    final lines = <String>[
      if (item.className.isNotEmpty) item.className,
      if (item.kpName.isNotEmpty) '知识点：${item.kpName}',
      if (item.isBankPaper)
        '题库试卷：${item.bankPaperTitle}（修订 ${item.bankPaperRevision}）',
      if (item.dueAt != null) '截止：${formatDateTime(item.dueAt!)}',
      if (finished && (mine?.hasScore ?? false))
        '得分：${mine!.score.toStringAsFixed(0)}'
      else if (failed)
        '未能生成练习，请联系老师重新派发'
      else if (item.withdrawn)
        '老师已撤回该作业'
      else if (mine != null && mine.practiceStatus.isNotEmpty)
        _practiceStatusText(mine.practiceStatus),
    ];
    return Card(
      key: ValueKey('assignmentCard_${item.id}'),
      child: Column(
        children: [
          ListTile(
            title: Text(item.title.isEmpty ? '作业' : item.title),
            subtitle: Text(lines.join('\n')),
            isThreeLine: lines.length > 1,
            trailing: setId.isEmpty || (item.withdrawn && !finished)
                ? null
                : FilledButton(
                    key: ValueKey('startAssignment_${item.id}'),
                    onPressed: () => _start(context, setId, finished),
                    child: Text(finished ? '查看结果' : '开始'),
                  ),
          ),
          if (item.isBankPaper &&
              item.answerReviewEnabled &&
              !item.withdrawn &&
              mine != null)
            SwitchListTile(
              value: mine.answerShared,
              onChanged: (value) => _share(context, value),
              title: const Text('允许本班教师查看我的作答并评分'),
              subtitle: const Text('可撤回；撤回后教师不能继续读取，未授权时不上传额外作答内容'),
            ),
        ],
      ),
    );
  }

  Future<void> _share(BuildContext context, bool shared) async {
    try {
      final app = AppScope.repositoryOf(context);
      final repository = CompetitionRepository(
        app.notebookRequest,
        () => app.notebookScope,
      );
      await repository.setAssignmentAnswerShare(item.id, shared);
      await onChanged();
    } catch (error) {
      if (context.mounted) showMessage(context, friendlyErrorMessage(error));
    }
  }

  Future<void> _start(BuildContext context, String setId, bool finished) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => finished
            ? PracticeResultPage(setId: setId)
            : PracticeAnswerPage(setId: setId),
      ),
    );
    await onChanged();
  }
}

String _practiceStatusText(String status) {
  switch (status) {
    case 'GENERATING':
      return '练习生成中';
    case 'READY':
      return '待开始';
    case 'IN_PROGRESS':
      return '进行中';
    case 'FINISHED':
      return '已完成';
  }
  return status;
}
