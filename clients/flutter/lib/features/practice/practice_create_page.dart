import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/practice.dart';
import 'package:math_mistakes/data/repository/app_repository.dart';
import 'package:math_mistakes/data/repository/practice_repository.dart';
import 'package:math_mistakes/features/practice/practice_answer_page.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

class PracticeCreatePage extends StatefulWidget {
  const PracticeCreatePage({
    super.key,
    this.initialSource = PracticeSource.manual,
    this.initialKpId,
  });

  final String initialSource;
  final int? initialKpId;

  @override
  State<PracticeCreatePage> createState() => _PracticeCreatePageState();
}

class _PracticeCreatePageState extends State<PracticeCreatePage> {
  final _timeLimitController = TextEditingController();
  late String _source = widget.initialSource;
  int _perMistake = 2;
  late int? _kpId = widget.initialKpId;
  final Set<String> _mistakeIds = {};
  List<MistakeListItem> _mistakes = const [];
  List<KnowledgePoint> _knowledgePoints = const [];
  bool _loading = true;
  bool _creating = false;
  bool _showArchived = false;
  Object? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loading && _mistakes.isEmpty && _knowledgePoints.isEmpty) {
      _load();
    }
  }

  @override
  void dispose() {
    _timeLimitController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('创建练习')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('套卷创建和变式生成需要联网；已缓存内容可离线只读。'),
          const Text('体育、艺术、劳动、技术等实践类学科的文字练习仅用于知识理解与反思，不自动评定体能、艺术表现或操作技能。'),
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            key: const ValueKey('practiceSourceField'),
            initialValue: _source,
            decoration: const InputDecoration(labelText: '组卷方式'),
            items: const [
              DropdownMenuItem(value: 'MANUAL', child: Text('手选错题')),
              DropdownMenuItem(value: 'KP', child: Text('按知识点')),
              DropdownMenuItem(value: 'SMART', child: Text('智能组卷')),
            ],
            onChanged: _creating
                ? null
                : (value) => setState(() {
                    _source = value ?? PracticeSource.manual;
                    _kpId = null;
                  }),
          ),
          const SizedBox(height: 16),
          if (_source == PracticeSource.manual) _buildMistakeSelector(),
          if (_source == PracticeSource.kp) _buildKnowledgePointSelector(),
          if (_source == PracticeSource.smart)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text('根据本地错题的掌握度和遗忘情况智能选择来源错题。'),
              ),
            ),
          const SizedBox(height: 12),
          DropdownButtonFormField<int>(
            key: const ValueKey('practicePerMistakeField'),
            initialValue: _perMistake,
            decoration: const InputDecoration(labelText: '每道错题生成变式数'),
            items: [
              for (var value = 1; value <= 5; value += 1)
                DropdownMenuItem(value: value, child: Text('$value')),
            ],
            onChanged: _creating
                ? null
                : (value) => setState(() => _perMistake = value ?? 2),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('practiceTimeLimitField'),
            controller: _timeLimitController,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: '倒计时秒数（可选，留空不限时）'),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              friendlyErrorMessage(_error!),
              key: const ValueKey('createPracticeError'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: 20),
          FilledButton.icon(
            key: const ValueKey('submitCreatePracticeButton'),
            onPressed: _creating || _loading ? null : _create,
            icon: _creating
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.cloud_outlined),
            label: Text(_creating ? '正在创建…' : '在线创建并等待生成'),
          ),
        ],
      ),
    );
  }

  Widget _buildMistakeSelector() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_mistakes.isEmpty) {
      return const Text('暂无错题，请先录入错题');
    }
    final visible = _mistakes
        .where(
          (item) =>
              _showArchived ||
              !item.mistake.isArchived ||
              _mistakeIds.contains(item.mistake.id),
        )
        .toList(growable: false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          key: const ValueKey('showArchivedSwitch'),
          contentPadding: EdgeInsets.zero,
          title: const Text('显示已归档'),
          value: _showArchived,
          onChanged: _creating
              ? null
              : (value) => setState(() => _showArchived = value),
        ),
        Text('选择错题（已选 ${_mistakeIds.length}）'),
        for (final item in visible)
          CheckboxListTile(
            key: ValueKey('practiceMistake_${item.mistake.id}'),
            value: _mistakeIds.contains(item.mistake.id),
            onChanged: _creating
                ? null
                : (selected) => setState(() {
                    selected ?? false
                        ? _mistakeIds.add(item.mistake.id)
                        : _mistakeIds.remove(item.mistake.id);
                  }),
            title: Text(
              item.mistake.content.stemText,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            controlAffinity: ListTileControlAffinity.leading,
          ),
      ],
    );
  }

  Widget _buildKnowledgePointSelector() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    return DropdownButtonFormField<int>(
      key: const ValueKey('practiceKpField'),
      initialValue: _kpId,
      decoration: const InputDecoration(labelText: '知识点'),
      items: [
        for (final point in _knowledgePoints)
          DropdownMenuItem(
            value: point.id,
            child: Text('${point.name}（学科 ${point.subjectId}）'),
          ),
      ],
      onChanged: _creating ? null : (value) => setState(() => _kpId = value),
    );
  }

  Future<void> _load() async {
    final repository = AppScope.repositoryOf(context);
    try {
      final mistakes = await repository.fetchMistakes();
      final catalog = await repository.fetchCatalog();
      if (mounted) {
        setState(() {
          _mistakes = mistakes
              .where(
                (item) => catalog.subjects.any(
                  (subject) => subject.id == item.mistake.subjectId,
                ),
              )
              .toList(growable: false);
          _knowledgePoints = catalog
              .selectableKnowledgePointsWith([?widget.initialKpId, ?_kpId])
              .where(
                (point) => catalog.subjects.any(
                  (subject) => subject.id == point.subjectId,
                ),
              )
              .toList(growable: false);
          if (!_knowledgePoints.any((point) => point.id == _kpId)) {
            _kpId = null;
          }
          _loading = false;
          if (catalog.subjects.isEmpty) {
            _error = const PracticeException('暂无学科目录，请先同步知识目录');
          }
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error;
          _loading = false;
        });
      }
    }
  }

  Future<void> _create() async {
    final timeLimitText = _timeLimitController.text.trim();
    final timeLimit = timeLimitText.isEmpty
        ? null
        : int.tryParse(timeLimitText);
    String? validationError;
    if (_source == PracticeSource.manual && _mistakeIds.isEmpty) {
      validationError = '请选择至少一道错题';
    } else if (_source == PracticeSource.kp && _kpId == null) {
      validationError = '请选择知识点';
    } else if (timeLimitText.isNotEmpty &&
        (timeLimit == null || timeLimit <= 0)) {
      validationError = '倒计时必须是正整数秒数';
    }
    if (validationError != null) {
      setState(() => _error = PracticeException(validationError!));
      return;
    }
    setState(() {
      _creating = true;
      _error = null;
    });
    try {
      final response = await AppScope.repositoryOf(context).practice
          .createPracticeSet(
            CreatePracticeSetRequest(
              source: _source,
              mistakeIds: _mistakeIds.toList(growable: false),
              kpId: _kpId,
              perMistake: _perMistake,
              timeLimitS: timeLimit,
            ),
          );
      if (mounted) {
        await Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => PracticeAnswerPage(setId: response.setId),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error);
      }
    } finally {
      if (mounted) {
        setState(() => _creating = false);
      }
    }
  }
}
