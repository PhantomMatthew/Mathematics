import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/competition.dart';
import 'package:math_mistakes/core/models/org.dart';
import 'package:math_mistakes/data/repository/competition_repository.dart';
import 'package:math_mistakes/features/classes/async_section.dart';
import 'package:math_mistakes/features/competition/content_detail_page.dart';
import 'package:math_mistakes/features/competition/content_editor_page.dart';
import 'package:math_mistakes/features/competition/reviewer_admin_page.dart';
import 'package:math_mistakes/features/practice/practice_answer_page.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';
import 'package:uuid/uuid.dart';

class CompetitionPage extends StatefulWidget {
  const CompetitionPage({super.key, this.embedded = false});

  final bool embedded;

  @override
  State<CompetitionPage> createState() => _CompetitionPageState();
}

class _CompetitionPageState extends State<CompetitionPage> {
  CompetitionRepository? _repository;
  CompetitionTrackPage? _tracks;
  List<CompetitionTag> _tags = const [];
  ContentPage? _content;
  CompetitionTree? _tree;
  String _kind = 'problem';
  String _scope = 'published';
  int _subjectId = 0;
  int _trackId = 0;
  final String _stage = '';
  bool _loading = true;
  bool _acting = false;
  Object? _error;
  final Set<String> _selected = {};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_repository != null) return;
    final app = AppScope.repositoryOf(context);
    _repository = CompetitionRepository(
      app.notebookRequest,
      () => app.notebookScope,
    );
    _load();
  }

  Future<void> _load() async {
    final repository = _repository;
    if (repository == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final tracks = await repository.listTracks();
      final tags = tracks.access.allowed
          ? await repository.listTags(subjectId: _subjectId)
          : const CompetitionTagPage();
      final content = tracks.access.allowed
          ? await repository.listContent(
              kind: _kind,
              scope: _scope,
              subjectId: _subjectId,
              trackId: _trackId,
              stage: _stage,
            )
          : const ContentPage();
      if (!mounted) return;
      setState(() {
        _tracks = tracks;
        _tags = tags.tags;
        _content = content;
        _selected.clear();
        _tree = null;
      });
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tracks = _tracks;
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: widget.embedded ? 48 : null,
          title: widget.embedded ? null : const Text('K12 竞赛与题库'),
          actions: [
            if (_content?.canManageReviewers ?? false)
              IconButton(
                tooltip: '审核资格',
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => ReviewerAdminPage(repository: _repository!),
                  ),
                ),
                icon: const Icon(Icons.verified_user_outlined),
              ),
            IconButton(
              onPressed: _loading ? null : _load,
              icon: const Icon(Icons.refresh),
            ),
          ],
          bottom: const TabBar(
            tabs: [
              Tab(text: '授权题库'),
              Tab(text: '竞赛轨道'),
              Tab(text: '投稿与审核'),
            ],
          ),
        ),
        body: Column(
          children: [
            if (_loading) const LinearProgressIndicator(),
            if (tracks != null && !tracks.access.allowed)
              MaterialBanner(
                content: Text(
                  tracks.access.reason == 'COMPETITION_STAGE_DISABLED'
                      ? '当前学段未开放竞赛功能'
                      : '部署方尚未开放竞赛功能',
                ),
                actions: const [SizedBox.shrink()],
              ),
            if (_error != null)
              MaterialBanner(
                content: Text(friendlyErrorMessage(_error!)),
                actions: [
                  TextButton(onPressed: _load, child: const Text('重试')),
                ],
              ),
            Expanded(
              child: TabBarView(
                children: [_buildBank(), _buildTracks(), _buildGovernance()],
              ),
            ),
          ],
        ),
        floatingActionButton: _scope == 'published' && _selected.isNotEmpty
            ? FloatingActionButton.extended(
                onPressed: _acting ? null : _startSelected,
                icon: const Icon(Icons.quiz_outlined),
                label: Text('选中 ${_selected.length} 题练习'),
              )
            : null,
      ),
    );
  }

  Widget _buildBank() {
    final items = _content?.items ?? const <ContentDocument>[];
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'problem', label: Text('题目')),
                  ButtonSegment(value: 'paper', label: Text('试卷')),
                ],
                selected: {_kind},
                onSelectionChanged: (value) => setState(() {
                  _kind = value.first;
                  _selected.clear();
                  _load();
                }),
              ),
              DropdownButton<int>(
                value: _subjectId,
                hint: const Text('全部学科'),
                items: [
                  const DropdownMenuItem(value: 0, child: Text('全部学科')),
                  for (final track
                      in _tracks?.tracks ?? const <CompetitionTrack>[])
                    DropdownMenuItem(
                      value: track.subjectId,
                      child: Text(track.name),
                    ),
                ],
                onChanged: (value) => setState(() {
                  _subjectId = value ?? 0;
                  _trackId = 0;
                  _load();
                }),
              ),
              DropdownButton<int>(
                value: _trackId,
                hint: const Text('全部轨道'),
                items: [
                  const DropdownMenuItem(value: 0, child: Text('全部轨道')),
                  for (final track
                      in _tracks?.tracks.where(
                            (item) =>
                                _subjectId == 0 || item.subjectId == _subjectId,
                          ) ??
                          const <CompetitionTrack>[])
                    DropdownMenuItem(value: track.id, child: Text(track.name)),
                ],
                onChanged: (value) => setState(() {
                  _trackId = value ?? 0;
                  _load();
                }),
              ),
            ],
          ),
        ),
        Expanded(child: _contentList(items, published: true)),
      ],
    );
  }

  Widget _buildGovernance() {
    final items = _content?.items ?? const <ContentDocument>[];
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: Wrap(
            spacing: 8,
            children: [
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'mine', label: Text('我的投稿')),
                  ButtonSegment(value: 'review', label: Text('待我审核')),
                ],
                selected: {_scope == 'review' ? 'review' : 'mine'},
                onSelectionChanged: (value) => setState(() {
                  _scope = value.first;
                  _load();
                }),
              ),
              FilledButton.icon(
                onPressed: _acting ? null : () => _edit('problem'),
                icon: const Icon(Icons.post_add),
                label: const Text('题目投稿'),
              ),
              OutlinedButton.icon(
                onPressed: _acting ? null : () => _edit('paper'),
                icon: const Icon(Icons.description_outlined),
                label: const Text('组卷投稿'),
              ),
            ],
          ),
        ),
        Expanded(child: _contentList(items, published: false)),
      ],
    );
  }

  Widget _contentList(List<ContentDocument> items, {required bool published}) {
    if (items.isEmpty) {
      return Center(
        child: Text(published ? '当前筛选下暂无已发布内容' : '暂无内容；审核队列仅显示授权范围内的项目'),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 96),
      children: [
        for (final document in items)
          Card(
            key: ValueKey('competitionContent_${document.id}'),
            child: ListTile(
              leading: published && document.kind == 'problem'
                  ? Checkbox(
                      value: _selected.contains(document.id),
                      onChanged: (value) => setState(() {
                        value ?? false
                            ? _selected.add(document.id)
                            : _selected.remove(document.id);
                      }),
                    )
                  : Icon(
                      document.kind == 'paper'
                          ? Icons.description_outlined
                          : Icons.quiz_outlined,
                    ),
              title: Text(document.title),
              subtitle: Text(
                '修订 ${document.revision} · ${document.status}'
                '${document.problem == null ? '' : ' · ${document.problem!.parts.length} 个小问'}'
                '${document.paper == null ? '' : ' · ${document.paper!.year} ${document.paper!.round}'}',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _openDocument(document),
              onLongPress: published && document.kind == 'paper'
                  ? () => _startPaper(document)
                  : null,
            ),
          ),
        if (_content?.nextCursor.isNotEmpty ?? false)
          const Padding(
            padding: EdgeInsets.all(12),
            child: Text('内容较多，请缩小筛选范围后查看后续结果'),
          ),
      ],
    );
  }

  Widget _buildTracks() {
    final tracks = _tracks?.tracks ?? const <CompetitionTrack>[];
    if (tracks.isEmpty) return const Center(child: Text('暂无可用竞赛轨道'));
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        const Card(
          child: Padding(
            padding: EdgeInsets.all(12),
            child: Text('轨道框架可能仍为草稿，加入不代表题目已获授权或内容已经教师审核。'),
          ),
        ),
        for (final track in tracks)
          Card(
            child: ExpansionTile(
              title: Text(track.name),
              subtitle: Text(
                '${track.reviewStatus} · ${track.levels.map((level) => level.name).join(' / ')}',
              ),
              trailing: Switch(
                value: track.joined,
                onChanged: _acting ? null : (value) => _join(track, value),
              ),
              onExpansionChanged: (expanded) {
                if (expanded && _tree?.track.id != track.id) {
                  _loadTree(track.id);
                }
              },
              children: [
                if (_tree?.track.id == track.id)
                  for (final node in _tree!.nodes)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.only(
                        left: 16.0 + node.level * 12,
                        right: 16,
                      ),
                      title: Text(node.name),
                      subtitle: node.summary.isEmpty
                          ? null
                          : Text(node.summary),
                      trailing: node.competitionLevel.isEmpty
                          ? null
                          : Text(node.competitionLevel),
                    )
                else
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: LinearProgressIndicator(),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Future<void> _loadTree(int trackId) async {
    try {
      final tree = await _repository!.getTree(trackId);
      if (mounted) setState(() => _tree = tree);
    } catch (error) {
      if (mounted) showMessage(context, friendlyErrorMessage(error));
    }
  }

  Future<void> _join(CompetitionTrack track, bool joined) async {
    setState(() => _acting = true);
    try {
      await _repository!.setEnrollment(track.id, joined);
      await _load();
    } catch (error) {
      if (mounted) showMessage(context, friendlyErrorMessage(error));
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _openDocument(ContentDocument document) async {
    final updated = await Navigator.of(context).push<ContentDocument>(
      MaterialPageRoute(
        builder: (_) => ContentDetailPage(
          repository: _repository!,
          document: document,
          reviewing: _scope == 'review',
          tags: _tags,
          onStartPaper: document.kind == 'paper' && _scope == 'published'
              ? () => _startPaper(document)
              : null,
          onAssignPaper: document.kind == 'paper'
              ? () => _assignPaper(document)
              : null,
          onEdit: () => _edit(document.kind, document),
        ),
      ),
    );
    if (updated != null) await _load();
  }

  Future<void> _edit(String kind, [ContentDocument? document]) async {
    final saved = await Navigator.of(context).push<ContentDocument>(
      MaterialPageRoute(
        builder: (_) => ContentEditorPage(
          repository: _repository!,
          kind: kind,
          original: document,
          tracks: _tracks?.tracks ?? const [],
          tags: _tags,
        ),
      ),
    );
    if (saved != null) await _load();
  }

  List<ContentDocument> get _selectedDocuments =>
      (_content?.items ?? const <ContentDocument>[])
          .where((item) => _selected.contains(item.id))
          .toList();

  Future<void> _startSelected() async {
    final selected = _selectedDocuments;
    if (selected.isEmpty || selected.length > 30) {
      showMessage(context, '每次请选择 1–30 道题');
      return;
    }
    setState(() => _acting = true);
    try {
      final response = await _repository!.createBankPractice(
        requestId: const Uuid().v4(),
        problems: [
          for (final item in selected)
            {
              'content_id': item.id,
              'revision': item.publishedRevision ?? item.revision,
            },
        ],
      );
      if (mounted) {
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => PracticeAnswerPage(setId: response.setId),
          ),
        );
        await _load();
      }
    } catch (error) {
      if (mounted) showMessage(context, friendlyErrorMessage(error));
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _startPaper(ContentDocument document) async {
    setState(() => _acting = true);
    try {
      final response = await _repository!.createBankPractice(
        requestId: const Uuid().v4(),
        paperId: document.id,
        paperRevision: document.publishedRevision ?? document.revision,
      );
      if (mounted) {
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => PracticeAnswerPage(setId: response.setId),
          ),
        );
      }
    } catch (error) {
      if (mounted) showMessage(context, friendlyErrorMessage(error));
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _assignPaper(ContentDocument document) async {
    try {
      final classes = await AppScope.repositoryOf(
        context,
      ).org.api.listMyClasses();
      if (!mounted) return;
      final assignment = await showDialog<Assignment>(
        context: context,
        builder: (_) => _BankAssignmentDialog(
          document: document,
          classes: classes,
          repository: _repository!,
        ),
      );
      if (assignment != null && mounted) showMessage(context, '题库试卷作业已派发');
    } catch (error) {
      if (mounted) showMessage(context, friendlyErrorMessage(error));
    }
  }
}

class _BankAssignmentDialog extends StatefulWidget {
  const _BankAssignmentDialog({
    required this.document,
    required this.classes,
    required this.repository,
  });

  final ContentDocument document;
  final List<SchoolClass> classes;
  final CompetitionRepository repository;

  @override
  State<_BankAssignmentDialog> createState() => _BankAssignmentDialogState();
}

class _BankAssignmentDialogState extends State<_BankAssignmentDialog> {
  late final TextEditingController _title = TextEditingController(
    text: widget.document.title,
  );
  String? _classId;
  bool _review = false;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final classes = widget.classes
        .where((item) => item.isTeacher && !item.archived)
        .toList();
    return AlertDialog(
      title: const Text('布置题库试卷作业'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _title,
            decoration: const InputDecoration(labelText: '作业标题'),
          ),
          DropdownButtonFormField<String>(
            initialValue: _classId,
            decoration: const InputDecoration(labelText: '班级'),
            items: [
              for (final item in classes)
                DropdownMenuItem(value: item.id, child: Text(item.name)),
            ],
            onChanged: (value) => setState(() => _classId = value),
          ),
          SwitchListTile(
            value: _review,
            onChanged: (value) => setState(() => _review = value),
            title: const Text('允许教师人工评分'),
            subtitle: const Text('学生仍须明确分享作答后教师才能查看'),
          ),
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _saving ? null : _submit,
          child: Text(_saving ? '派发中…' : '派发'),
        ),
      ],
    );
  }

  Future<void> _submit() async {
    final classId = _classId;
    if (classId == null || _title.text.trim().isEmpty) {
      setState(() => _error = '请填写标题并选择班级');
      return;
    }
    setState(() => _saving = true);
    try {
      final assignment = await widget.repository.createBankAssignment(
        classId: classId,
        title: _title.text.trim(),
        paperId: widget.document.id,
        paperRevision:
            widget.document.publishedRevision ?? widget.document.revision,
        timeLimitSeconds: widget.document.paper!.durationMinutes * 60,
        answerReviewEnabled: _review,
      );
      if (mounted) Navigator.pop(context, assignment);
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = friendlyErrorMessage(error);
          _saving = false;
        });
      }
    }
  }
}
