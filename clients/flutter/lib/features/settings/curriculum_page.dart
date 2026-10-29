import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/curriculum.dart';
import 'package:math_mistakes/data/repository/knowledge_repository.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

class CurriculumPage extends StatefulWidget {
  const CurriculumPage({super.key});

  @override
  State<CurriculumPage> createState() => _CurriculumPageState();
}

class _CurriculumPageState extends State<CurriculumPage> {
  KnowledgeRepository? _repository;
  bool _loading = true;
  int? _savingSubjectId;
  Object? _error;
  CurriculumOverview _overview = const CurriculumOverview();
  List<Subject> _subjects = const [];
  CurriculumStage _stage = CurriculumStage.all;
  int _gradeFilter = 0;
  int? _userGrade;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final repository = AppScope.repositoryOf(context).knowledge;
    if (_repository != repository) {
      _repository = repository;
      _stage = CurriculumStage.forGrade(
        AppScope.repositoryOf(context).currentUser?.grade,
      );
      final grade = AppScope.repositoryOf(context).currentUser?.grade;
      _userGrade = grade != null && grade >= 1 && grade <= 12 ? grade : null;
      _gradeFilter = 0;
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('教材版本')),
      body: Column(
        children: [
          DropdownButton<CurriculumStage>(
            key: const ValueKey('curriculumStage'),
            value: _stage,
            items: [
              for (final stage in CurriculumStage.values)
                DropdownMenuItem(value: stage, child: Text(stage.label)),
            ],
            onChanged: (value) {
              if (value != null) setState(() => _stage = value);
            },
          ),
          DropdownButton<int>(
            key: const ValueKey('curriculumGrade'),
            value: _gradeFilter,
            items: [
              const DropdownMenuItem(value: 0, child: Text('全年级')),
              for (var grade = 1; grade <= 12; grade++)
                DropdownMenuItem(
                  value: grade,
                  child: Text(
                    '$grade 年级${grade == _userGrade ? '（我的年级）' : ''}',
                  ),
                ),
            ],
            onChanged: (value) {
              if (value != null) setState(() => _gradeFilter = value);
            },
          ),
          if (_loading) const LinearProgressIndicator(),
          if (_overview.fromCache)
            const MaterialBanner(
              content: Text('当前离线，显示本地教材目录；修改选择需联网'),
              actions: [SizedBox.shrink()],
            ),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_error != null && _overview.curricula.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(friendlyErrorMessage(_error!)),
            const SizedBox(height: 12),
            FilledButton(
              key: const ValueKey('retryCurriculaButton'),
              onPressed: _load,
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }
    final subjectIds = <int>{
      for (final subject in _subjects) subject.id,
      for (final item in _overview.curricula) item.subjectId,
      for (final selection in _overview.selections) selection.subjectId,
    }.toList()..sort();
    if (subjectIds.isEmpty) {
      return Center(child: Text(_loading ? '' : '暂无可选教材版本'));
    }
    final names = {for (final subject in _subjects) subject.id: subject.name};
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Padding(
          padding: EdgeInsets.only(bottom: 8),
          child: Text(
            '学段与年级仅筛选目录，不改变已选版本或已有错题关联；选择“全年级”可跨年级浏览。草案概念节点可试用，未审核的关系边不用于权威诊断，框架不代表已发布教材。体育、艺术、劳动、技术等实践类学科的文字练习仅用于知识理解与反思，不自动评定体能、艺术表现或操作技能。',
          ),
        ),
        for (final subjectId in subjectIds)
          _buildSubject(subjectId, names[subjectId] ?? '学科 $subjectId'),
      ],
    );
  }

  Widget _buildSubject(int subjectId, String name) {
    final selected = _overview.selectedFor(subjectId);
    final options = _stage.options(
      _overview.curricula,
      subjectId: subjectId,
      selectedId: selected,
      grade: _gradeFilter,
    );
    final saving = _savingSubjectId == subjectId;
    return Card(
      key: ValueKey('curriculumSubject_$subjectId'),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(name, style: Theme.of(context).textTheme.titleMedium),
            ),
            if (selected > 0 && !options.any((item) => item.id == selected))
              const ListTile(title: Text('已选版本不在当前目录，选择仍保留；可切换版本或选择不限。')),
            if (options.isEmpty)
              const ListTile(title: Text('当前筛选暂无版本，可切换学段或选择全年级')),
            RadioGroup<int>(
              groupValue: selected,
              onChanged: (value) {
                if (value != null && !saving && !_overview.fromCache) {
                  _select(subjectId, value);
                }
              },
              child: Column(
                children: [
                  const RadioListTile<int>(
                    key: ValueKey('curriculumOption_0'),
                    value: 0,
                    title: Text('不限（显示全部）'),
                  ),
                  for (final option in options)
                    RadioListTile<int>(
                      key: ValueKey('curriculumOption_${option.id}'),
                      value: option.id,
                      enabled: !option.deprecated || option.id == selected,
                      title: Text(option.name),
                      subtitle: Text(
                        [
                          option.detailsLabel,
                          if (!_stage.matches(option)) '已选 · 不在当前学段',
                          if (!option.includesGrade(_gradeFilter))
                            '已选 · 不在当前年级',
                          if (option.deprecated) '已弃用',
                        ].where((part) => part.isNotEmpty).join(' · '),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _load() async {
    final repository = _repository;
    if (repository == null) {
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final catalog = await AppScope.repositoryOf(context).fetchCatalog();
      final overview = await repository.loadCurricula();
      if (mounted) {
        setState(() {
          _overview = overview;
          _subjects = catalog.subjects;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error);
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _select(int subjectId, int curriculumId) async {
    final repository = _repository;
    if (repository == null) {
      return;
    }
    setState(() => _savingSubjectId = subjectId);
    try {
      final selections = await repository.selectCurriculum(
        subjectId,
        curriculumId,
      );
      if (mounted) {
        setState(() {
          _overview = CurriculumOverview(
            curricula: _overview.curricula,
            selections: selections,
          );
        });
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(friendlyErrorMessage(error))));
      }
    } finally {
      if (mounted) {
        setState(() => _savingSubjectId = null);
      }
    }
  }
}
