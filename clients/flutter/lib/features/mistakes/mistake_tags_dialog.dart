import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/data/repository/tag_rules.dart';

/// Multi-select tag picker for one mistake; pops the chosen tag ids.
class MistakeTagsDialog extends StatefulWidget {
  const MistakeTagsDialog({
    super.key,
    required this.tags,
    required this.selectedIds,
  });

  final List<Tag> tags;
  final List<String> selectedIds;

  @override
  State<MistakeTagsDialog> createState() => _MistakeTagsDialogState();
}

class _MistakeTagsDialogState extends State<MistakeTagsDialog> {
  late final Set<String> _selected = {
    for (final id in widget.selectedIds)
      if (widget.tags.any((tag) => tag.id == id)) id,
  };

  @override
  Widget build(BuildContext context) {
    final atLimit = _selected.length >= maxTagsPerMistake;
    return AlertDialog(
      title: const Text('编辑标签'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.tags.isEmpty)
              const Text('还没有标签，请先在“标签管理”中新建')
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final tag in widget.tags)
                    FilterChip(
                      key: ValueKey('detailTag_${tag.id}'),
                      label: Text(tag.name),
                      selected: _selected.contains(tag.id),
                      onSelected: !_selected.contains(tag.id) && atLimit
                          ? null
                          : (value) => setState(
                              () => value
                                  ? _selected.add(tag.id)
                                  : _selected.remove(tag.id),
                            ),
                    ),
                ],
              ),
            const SizedBox(height: 8),
            Text(
              '已选 ${_selected.length}/$maxTagsPerMistake'
              '${atLimit ? '，每道错题最多 $maxTagsPerMistake 个标签' : ''}',
              key: const ValueKey('detailTagLimitHint'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('detailTagsSave'),
          onPressed: () => Navigator.pop(context, _selected.toList()),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
