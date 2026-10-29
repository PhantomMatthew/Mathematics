import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:uuid/uuid.dart';
import 'package:math_mistakes/core/models/mistake.dart';
import 'package:math_mistakes/features/capture/image_capture_page.dart';
import 'package:math_mistakes/features/capture/image_capture_service.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

class SheetImportPage extends StatefulWidget {
  const SheetImportPage({super.key});
  @override
  State<SheetImportPage> createState() => _SheetImportPageState();
}

class _SheetImportPageState extends State<SheetImportPage> {
  CapturedImage? _original;
  final List<Map<String, dynamic>> _regions = [];
  final Map<int, Mistake> _imported = {};
  final Map<int, String> _regionIds = {};
  final Set<int> _selected = {};
  final _subject = TextEditingController();
  int _rotation = 0;
  double _deskew = 0;
  bool _busy = false;
  bool _cropsCurrent = false;
  int _revision = 0;
  String? _error;
  List<dynamic> _warnings = [];

  @override
  void dispose() {
    _subject.dispose();
    super.dispose();
  }

  Future<void> run(Future<void> Function() action) async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = '在线操作失败，原图与选择保留，联网后重试：${friendlyErrorMessage(error)}';
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  Future<void> segment(bool autoSplit) => run(() async {
    final image = _original;
    if (image == null) {
      return;
    }
    final response = await AppScope.repositoryOf(context).notebookRequest(
      '/captures/segment',
      method: 'POST',
      body: {
        'image_base64': base64Encode(image.bytes),
        'rotation': _rotation,
        'deskew_degrees': _deskew,
        'auto_split': autoSplit,
        'regions': autoSplit
            ? []
            : _regions
                  .map(
                    (r) => {
                      for (final k in ['x', 'y', 'width', 'height'])
                        k: double.parse('${r[k]}'),
                    },
                  )
                  .toList(),
      },
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _regions
        ..clear()
        ..addAll(
          (response['regions'] as List? ?? []).whereType<Map>().map(
            (r) => Map<String, dynamic>.from(r),
          ),
        );
      _selected
        ..clear()
        ..addAll(List.generate(_regions.length, (i) => i));
      _warnings = response['warnings'] as List? ?? [];
      _cropsCurrent = true;
      _imported.clear();
      _regionIds.clear();
      _revision++;
    });
  });

  Future<void> importSelected() async {
    if (!_cropsCurrent || _selected.isEmpty) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('确认裁切选择'),
        content: Text(
          '将导入 ${_selected.length} 个选区，每题保留裁切图与整页原图。\n'
          '这只是几何裁切建议，不是语义分题或识别准确率。请确认每个选区完整。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认导入'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await run(() async {
      final subject = int.parse(_subject.text.trim());
      final repository = AppScope.repositoryOf(context);
      for (final index in _selected.toList()..sort()) {
        if (_imported.containsKey(index)) {
          continue;
        }
        final bytes = base64Decode('${_regions[index]['image_base64']}');
        final crop = ImagePreprocessor().process(
          bytes,
          sourceName: 'sheet-region-${index + 1}',
        );
        final id = _regionIds.putIfAbsent(index, const Uuid().v4);
        final mistake = await repository.createImageMistake(
          crop,
          subjectId: subject,
          originalImage: _original,
          id: id,
        );
        if (!mounted) {
          return;
        }
        setState(() {
          _imported[index] = mistake;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('整页试卷导入')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('在线几何裁切 · 不加入离线上传队列。请保留页面直到完成。空白建议不理解题意，所有区域必须人工核对。'),
        if (_busy) const LinearProgressIndicator(),
        if (_error != null)
          Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        for (final source in AppScope.imageCaptureServiceOf(
          context,
        ).supportedSources)
          OutlinedButton(
            onPressed: _busy || _imported.isNotEmpty
                ? null
                : () => run(() async {
                    var image = await AppScope.imageCaptureServiceOf(
                      context,
                    ).capture(source);
                    if (image == null || !mounted) {
                      return;
                    }
                    if (image.fileExtension != 'jpg' &&
                        image.fileExtension != 'png') {
                      final decoded = img.decodeImage(image.bytes);
                      if (decoded == null) {
                        throw StateError('请选择 JPG / PNG 整页图片');
                      }
                      image = ImagePreprocessor().process(
                        img.encodeJpg(decoded, quality: 90),
                        sourceName: 'sheet-original',
                      );
                    }
                    setState(() {
                      _original = image;
                      _regions.clear();
                      _selected.clear();
                      _rotation = 0;
                      _deskew = 0;
                      _cropsCurrent = false;
                      _warnings = [];
                    });
                  }),
            child: Text('选择整页图片：${source.name}'),
          ),
        if (_original != null) ...[
          RotatedBox(
            quarterTurns: _rotation ~/ 90,
            child: Image.memory(
              _original!.bytes,
              height: 280,
              fit: BoxFit.contain,
              semanticLabel: '整页原图预览',
            ),
          ),
          OutlinedButton(
            onPressed: _busy || _imported.isNotEmpty
                ? null
                : () => setState(() {
                    _rotation = (_rotation + 90) % 360;
                    _cropsCurrent = false;
                  }),
            child: Text('顺时针旋转 90°（当前 $_rotation°）'),
          ),
          Text('纠斜 ${_deskew.toStringAsFixed(1)}°（−15 到 15）'),
          Slider(
            value: _deskew,
            min: -15,
            max: 15,
            divisions: 60,
            onChanged: _busy || _imported.isNotEmpty
                ? null
                : (v) => setState(() {
                    _deskew = v;
                    _cropsCurrent = false;
                  }),
          ),
          OutlinedButton(
            onPressed: _busy || _imported.isNotEmpty
                ? null
                : () => segment(true),
            child: const Text('按空白建议选区 / 重试'),
          ),
          OutlinedButton(
            onPressed: _busy || _imported.isNotEmpty
                ? null
                : () => setState(() {
                    _regions.add({
                      'x': 0.0,
                      'y': 0.0,
                      'width': 1.0,
                      'height': 1.0,
                    });
                    _selected.add(_regions.length - 1);
                    _cropsCurrent = false;
                  }),
            child: const Text('添加人工选区'),
          ),
          const Text('坐标为旋转 / 纠斜后整页中的比例 0–1；x/y 为左上角。修改后请重新生成预览。'),
          for (var index = 0; index < _regions.length; index++)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  children: [
                    CheckboxListTile(
                      value: _selected.contains(index),
                      title: Text('选区 ${index + 1}'),
                      onChanged: _busy || _imported.containsKey(index)
                          ? null
                          : (v) => setState(() {
                              if (v == true) {
                                _selected.add(index);
                              } else {
                                _selected.remove(index);
                              }
                            }),
                    ),
                    if (_regions[index]['image_base64'] is String)
                      Image.memory(
                        Uint8List.fromList(
                          base64Decode(
                            _regions[index]['image_base64'] as String,
                          ),
                        ),
                        height: 170,
                        semanticLabel: '选区 ${index + 1} 裁切预览',
                      ),
                    if ((_regions[index]['confidence'] as num? ?? 0) < 0.8)
                      const Text('低置信度几何建议：可能裁断题目，请人工调整。不是识别准确率。'),
                    for (final key in ['x', 'y', 'width', 'height'])
                      TextFormField(
                        key: ValueKey('$_revision-$index-$key'),
                        initialValue: '${_regions[index][key]}',
                        decoration: InputDecoration(labelText: '$key（0–1）'),
                        enabled: !_busy && _imported.isEmpty,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        onChanged: (v) => setState(() {
                          _regions[index][key] = v;
                          _cropsCurrent = false;
                        }),
                      ),
                    if (_imported[index] case final mistake?)
                      OutlinedButton(
                        onPressed: () => Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) =>
                                ImageCapturePage(initialMistake: mistake),
                          ),
                        ),
                        child: const Text('已导入：打开原有 OCR 编辑与确认'),
                      ),
                  ],
                ),
              ),
            ),
          for (final warning in _warnings) Text('提醒：$warning'),
          OutlinedButton(
            onPressed: _busy || _regions.isEmpty || _imported.isNotEmpty
                ? null
                : () => segment(false),
            child: const Text('按人工区域重新生成裁切预览'),
          ),
          TextField(
            controller: _subject,
            decoration: const InputDecoration(labelText: '学科 ID（与原有目录一致）'),
          ),
          FilledButton(
            onPressed: _busy || !_cropsCurrent ? null : importSelected,
            child: Text('确认并导入选区 / 重试（已完成 ${_imported.length}）'),
          ),
          const Text('识别结果必须在原有 OCR 编辑页核对后确认。切勿把几何建议置信度当作答案正确率。'),
        ],
      ],
    ),
  );
}
