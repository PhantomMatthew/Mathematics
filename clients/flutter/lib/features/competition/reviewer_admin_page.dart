import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/json_utils.dart';
import 'package:math_mistakes/data/repository/competition_repository.dart';
import 'package:math_mistakes/features/classes/async_section.dart';
import 'package:math_mistakes/shared/error_message.dart';
import 'package:uuid/uuid.dart';

class ReviewerAdminPage extends StatefulWidget {
  const ReviewerAdminPage({super.key, required this.repository});
  final CompetitionRepository repository;

  @override
  State<ReviewerAdminPage> createState() => _ReviewerAdminPageState();
}

class _ReviewerAdminPageState extends State<ReviewerAdminPage> {
  final _userId = TextEditingController();
  final _subjectId = TextEditingController();
  final _trackId = TextEditingController();
  final _evidence = TextEditingController();
  String _kind = 'problem';
  String _stage = '';
  List<JsonObject> _items = const [];
  bool _loading = true;
  bool _saving = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _userId.dispose();
    _subjectId.dispose();
    _trackId.dispose();
    _evidence.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final items = await widget.repository.listReviewers();
      if (mounted) {
        setState(() {
          _items = items;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('内容审核资格')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Card(
            child: Padding(
              padding: EdgeInsets.all(12),
              child: Text('资格记录只说明系统授权范围，不替代教师资质、版权核验或实际审核。空白范围字段表示不限制该维度。'),
            ),
          ),
          if (_loading) const LinearProgressIndicator(),
          if (_error != null)
            Text(
              friendlyErrorMessage(_error!),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          for (final item in _items)
            Card(
              child: ListTile(
                title: Text('${item['kind'] ?? '全部类型'} · ${item['user_id']}'),
                subtitle: Text(
                  '学科 ${item['subject_id'] ?? '全部'} · 轨道 ${item['track_id'] ?? '全部'} · 学段 ${item['stage'] ?? '全部'}\n${item['evidence_note'] ?? ''}',
                ),
                trailing: item['revoked_at'] == null
                    ? TextButton(
                        onPressed: _saving
                            ? null
                            : () => _revoke('${item['id']}'),
                        child: const Text('撤销'),
                      )
                    : const Text('已撤销'),
              ),
            ),
          const Divider(height: 32),
          Text('授予审核范围', style: Theme.of(context).textTheme.titleMedium),
          TextField(
            controller: _userId,
            decoration: const InputDecoration(labelText: '审核人账号 UUID'),
          ),
          DropdownButtonFormField<String>(
            initialValue: _kind,
            decoration: const InputDecoration(labelText: '内容类型'),
            items: const [
              DropdownMenuItem(value: '', child: Text('全部')),
              DropdownMenuItem(value: 'lesson', child: Text('讲义')),
              DropdownMenuItem(value: 'problem', child: Text('题目')),
              DropdownMenuItem(value: 'paper', child: Text('试卷')),
            ],
            onChanged: (value) => setState(() => _kind = value ?? ''),
          ),
          TextField(
            controller: _subjectId,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: '学科 ID（空白不限）'),
          ),
          TextField(
            controller: _trackId,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: '轨道 ID（空白不限）'),
          ),
          DropdownButtonFormField<String>(
            initialValue: _stage,
            decoration: const InputDecoration(labelText: '学段'),
            items: const [
              DropdownMenuItem(value: '', child: Text('全部')),
              DropdownMenuItem(value: 'primary', child: Text('小学')),
              DropdownMenuItem(value: 'junior', child: Text('初中')),
              DropdownMenuItem(value: 'senior', child: Text('高中')),
            ],
            onChanged: (value) => setState(() => _stage = value ?? ''),
          ),
          TextField(
            controller: _evidence,
            maxLines: 3,
            decoration: const InputDecoration(labelText: '资格证据说明'),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _saving ? null : _grant,
            child: Text(_saving ? '保存中…' : '授予'),
          ),
        ],
      ),
    );
  }

  Future<void> _grant() async {
    setState(() => _saving = true);
    try {
      await widget.repository.grantReviewer(
        id: const Uuid().v4(),
        userId: _userId.text.trim(),
        kind: _kind,
        subjectId: int.tryParse(_subjectId.text.trim()) ?? 0,
        trackId: int.tryParse(_trackId.text.trim()) ?? 0,
        stage: _stage,
        evidenceNote: _evidence.text.trim(),
      );
      _evidence.clear();
      await _load();
    } catch (error) {
      if (mounted) showMessage(context, friendlyErrorMessage(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _revoke(String id) async {
    final controller = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('撤销审核资格'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(labelText: '原因'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('撤销'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (reason == null || reason.isEmpty) return;
    setState(() => _saving = true);
    try {
      await widget.repository.revokeReviewer(id, reason);
      await _load();
    } catch (error) {
      if (mounted) showMessage(context, friendlyErrorMessage(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }
}
