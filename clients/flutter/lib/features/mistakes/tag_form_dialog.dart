import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/data/repository/tag_rules.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

class TagFormDialog extends StatefulWidget {
  const TagFormDialog({super.key, this.original, this.initialSortOrder = 0});

  final Tag? original;
  final int initialSortOrder;

  @override
  State<TagFormDialog> createState() => _TagFormDialogState();
}

class _TagFormDialogState extends State<TagFormDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _sortOrderController;
  bool _saving = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.original?.name ?? '');
    _sortOrderController = TextEditingController(
      text: '${widget.original?.sortOrder ?? widget.initialSortOrder}',
    );
  }

  @override
  void dispose() {
    _nameController.dispose();
    _sortOrderController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.original == null ? '新建标签' : '编辑标签'),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              key: const ValueKey('tagNameField'),
              controller: _nameController,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '标签名称',
                hintText: '1–20 字',
                counterText: '',
              ),
              maxLength: 40,
              validator: (value) {
                final text = (value ?? '').trim();
                if (widget.original != null && text == widget.original!.name) {
                  return null;
                }
                try {
                  normalizeTagName(text);
                  return null;
                } on TagException catch (error) {
                  return error.displayMessage;
                }
              },
            ),
            const SizedBox(height: 12),
            TextFormField(
              key: const ValueKey('tagSortOrderField'),
              controller: _sortOrderController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: '排序值'),
              validator: (value) {
                final parsed = int.tryParse((value ?? '').trim());
                return parsed == null || parsed < 0 ? '请输入非负整数' : null;
              },
            ),
            if (_errorText != null) ...[
              const SizedBox(height: 12),
              Text(
                _errorText!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('saveTagButton'),
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('保存'),
        ),
      ],
    );
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }
    setState(() {
      _saving = true;
      _errorText = null;
    });
    try {
      final repository = AppScope.repositoryOf(context);
      final original = widget.original;
      final sortOrder = int.parse(_sortOrderController.text.trim());
      final tag = original == null
          ? await repository.createTag(
              _nameController.text,
              sortOrder: sortOrder,
            )
          : await repository.updateTag(
              original,
              name: _nameController.text,
              sortOrder: sortOrder,
            );
      if (mounted) {
        Navigator.pop(context, tag);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _errorText = friendlyErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }
}
