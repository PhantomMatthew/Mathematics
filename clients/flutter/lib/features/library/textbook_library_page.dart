import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:printing/printing.dart';
import 'package:exercitare/features/export/pdf_preview_services.dart';
import 'package:exercitare/features/notebook/notebook_workspace.dart';
import 'package:exercitare/features/exercitare/exercitare_theme.dart';
import 'package:exercitare/shared/app_controller.dart';

import 'textbook_library.dart';

class ExercitareLibraryPage extends StatelessWidget {
  const ExercitareLibraryPage({super.key, this.store, this.onAskTutor});

  final TextbookLibraryStore? store;
  final ValueChanged<String>? onAskTutor;

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Column(
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            child: Material(
              color: Colors.white,
              borderRadius: BorderRadius.all(Radius.circular(18)),
              child: TabBar(
                tabs: [
                  Tab(icon: Icon(Icons.local_library_outlined), text: '教材'),
                  Tab(icon: Icon(Icons.note_alt_outlined), text: '笔记与档案'),
                ],
              ),
            ),
          ),
          Expanded(
            child: TabBarView(
              children: [
                TextbookLibraryPage(store: store, onAskTutor: onAskTutor),
                const NotebookWorkspace(embedded: true),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class TextbookLibraryPage extends StatefulWidget {
  const TextbookLibraryPage({super.key, this.store, this.onAskTutor});

  final TextbookLibraryStore? store;
  final ValueChanged<String>? onAskTutor;

  @override
  State<TextbookLibraryPage> createState() => _TextbookLibraryPageState();
}

class _TextbookLibraryPageState extends State<TextbookLibraryPage> {
  TextbookLibraryStore? _store;
  TextbookItem? _selected;
  String _query = '';
  bool _busy = false;
  Object? _error;
  String? _scope;
  int _generation = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.store != null) {
      _store = widget.store;
      return;
    }
    final scope = AppScope.repositoryOf(context).notebookScope;
    if (scope == _scope) return;
    _scope = scope;
    _generation++;
    _store = null;
    _selected = null;
    _error = null;
    _open(scope, _generation);
  }

  Future<void> _open(String? scope, int generation) async {
    try {
      final store = await TextbookLibraryStore.open(scope: scope);
      if (!mounted || generation != _generation) return;
      setState(() => _store = store);
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() => _error = error);
      }
    }
  }

  Future<void> _import() async {
    final store = _store;
    if (store == null || _busy) return;
    final files = await openFiles(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: '教材',
          extensions: [
            'pdf',
            'md',
            'markdown',
            'txt',
            'text',
            'jpg',
            'jpeg',
            'png',
            'heic',
            'heif',
            'webp',
            'gif',
            'bmp',
            'tif',
            'tiff',
          ],
          uniformTypeIdentifiers: ['public.pdf', 'public.text', 'public.image'],
          mimeTypes: [
            'application/pdf',
            'text/plain',
            'text/markdown',
            'image/*',
          ],
        ),
      ],
    );
    if (files.isEmpty || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    var imported = 0;
    final generation = _generation;
    final scope = _scope;
    try {
      for (final file in files) {
        final item = await store.importFile(file);
        if (!mounted || generation != _generation || scope != _scope) return;
        imported++;
        _selected = item;
      }
    } catch (error) {
      _error = error;
    }
    if (!mounted || generation != _generation || scope != _scope) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(imported > 0 ? '已导入 $imported 份教材' : '没有导入教材')),
    );
  }

  void _askTutor(TextbookItem item, String paragraph) {
    widget.onAskTutor?.call('请讲解教材《${item.name}》中的这段内容：\n\n$paragraph');
  }

  Future<void> _delete(TextbookItem item) async {
    final store = _store;
    if (store == null) return;
    await store.delete(item);
    if (!mounted) return;
    setState(() {
      if (_selected?.id == item.id) _selected = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final store = _store;
    if (store == null) {
      return Center(
        child: _error == null
            ? const CircularProgressIndicator()
            : Text('教材库打开失败：$_error'),
      );
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('textbookSearch'),
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: '检索教材与 OCR 文字',
                    isDense: true,
                  ),
                  onChanged: (value) => setState(() => _query = value),
                ),
              ),
              const SizedBox(width: 12),
              FilledButton.icon(
                key: const ValueKey('importTextbook'),
                onPressed: _busy ? null : _import,
                icon: const Icon(Icons.upload_file_outlined),
                label: Text(_busy ? '正在导入' : '导入教材'),
              ),
            ],
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              '$_error',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 760;
              final list = _buildList(store);
              if (!wide) {
                return _selected == null || _query.trim().isNotEmpty
                    ? list
                    : _buildReader(store, _selected!, showBack: true);
              }
              return Row(
                children: [
                  SizedBox(width: 280, child: list),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: _selected == null
                        ? const Center(child: Text('选择一份教材开始阅读'))
                        : _buildReader(store, _selected!),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildList(TextbookLibraryStore store) {
    final results = searchTextbooks(store.items, _query);
    if (_query.trim().isNotEmpty) {
      if (results.isEmpty) return const Center(child: Text('没有匹配的教材内容'));
      return ListView.builder(
        itemCount: results.length,
        itemBuilder: (context, index) {
          final result = results[index];
          return Card(
            child: ListTile(
              key: ValueKey('textbookResult_${result.item.id}_${result.index}'),
              leading: Icon(_icon(result.item.kind)),
              title: Text(result.item.name),
              subtitle: Text(
                result.paragraph,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: widget.onAskTutor == null
                  ? null
                  : IconButton(
                      tooltip: '用这段内容问 AI 导师',
                      icon: const Icon(Icons.auto_awesome_outlined),
                      onPressed: () => _askTutor(result.item, result.paragraph),
                    ),
              onTap: () => setState(() {
                _selected = result.item;
                _query = '';
              }),
            ),
          );
        },
      );
    }
    if (store.items.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('导入 PDF、Markdown、TXT 或图片教材。\n图片会使用本机 OCR 建立可检索文字。'),
        ),
      );
    }
    return ListView.builder(
      itemCount: store.items.length,
      itemBuilder: (context, index) {
        final item = store.items[index];
        return Card(
          color: _selected?.id == item.id ? ExercitareColors.blueSoft : null,
          child: ListTile(
            key: ValueKey('textbook_${item.id}'),
            leading: Icon(_icon(item.kind)),
            title: Text(
              item.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text('${item.paragraphs.length} 个可检索段落'),
            trailing: IconButton(
              tooltip: '删除教材',
              icon: const Icon(Icons.delete_outline),
              onPressed: () => _delete(item),
            ),
            onTap: () => setState(() => _selected = item),
          ),
        );
      },
    );
  }

  Widget _buildReader(
    TextbookLibraryStore store,
    TextbookItem item, {
    bool showBack = false,
  }) {
    final file = store.fileFor(item);
    final content = switch (item.kind) {
      TextbookKind.pdf => TextbookPdfReader(
        path: file.path,
        key: ValueKey(item.id),
      ),
      TextbookKind.image => _imageReader(file, item),
      TextbookKind.text => _textReader(item),
    };
    return Column(
      children: [
        ListTile(
          leading: showBack
              ? IconButton(
                  icon: const Icon(Icons.arrow_back),
                  onPressed: () => setState(() => _selected = null),
                )
              : Icon(_icon(item.kind)),
          title: Text(item.name),
          subtitle: Text(switch (item.kind) {
            TextbookKind.pdf => 'PDF 教材 · 可选择文字与缩放阅读',
            TextbookKind.image => '图片教材 · OCR 文字可检索',
            TextbookKind.text => '文本教材 · 可选择与复制',
          }),
        ),
        const Divider(height: 1),
        Expanded(child: content),
      ],
    );
  }

  Widget _imageReader(File file, TextbookItem item) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        InteractiveViewer(
          minScale: 0.8,
          maxScale: 4,
          child: Image.file(
            file,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => const Padding(
              padding: EdgeInsets.all(32),
              child: Text('当前系统无法解码这张图片'),
            ),
          ),
        ),
        if (item.paragraphs.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text('OCR 文字', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          ...item.paragraphs.map(
            (paragraph) => Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: SelectableText(paragraph),
            ),
          ),
        ],
      ],
    );
  }

  Widget _textReader(TextbookItem item) {
    return SelectionArea(
      child: ListView.builder(
        padding: const EdgeInsets.all(24),
        itemCount: item.paragraphs.length,
        itemBuilder: (context, index) => Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Text(
            item.paragraphs[index],
            style: const TextStyle(fontSize: 16, height: 1.7),
          ),
        ),
      ),
    );
  }

  IconData _icon(TextbookKind kind) => switch (kind) {
    TextbookKind.pdf => Icons.picture_as_pdf_outlined,
    TextbookKind.image => Icons.image_outlined,
    TextbookKind.text => Icons.description_outlined,
  };
}

class TextbookPdfReader extends StatefulWidget {
  const TextbookPdfReader({required this.path, super.key});

  final String path;

  @override
  State<TextbookPdfReader> createState() => _TextbookPdfReaderState();
}

class _TextbookPdfReaderState extends State<TextbookPdfReader> {
  late final Future<Uint8List> _bytes = File(widget.path).readAsBytes();
  late final Future<int> _pageCount = const PlatformTextbookContentProcessor()
      .pdfPageCount(widget.path);
  int _page = 0;

  Future<PdfPreviewPageImage> _loadPage() async {
    final bytes = await _bytes;
    final raster = await Printing.raster(bytes, pages: [_page], dpi: 144).first;
    return PdfPreviewPageImage(
      width: raster.width,
      height: raster.height,
      image: PdfRasterImage(raster),
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<int>(
      future: _pageCount,
      builder: (context, countSnapshot) {
        if (countSnapshot.hasError) {
          return Center(child: Text('PDF 打开失败：${countSnapshot.error}'));
        }
        final count = countSnapshot.data;
        if (count == null) {
          return const Center(child: CircularProgressIndicator());
        }
        return Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                TextButton(
                  onPressed: _page > 0 ? () => setState(() => _page--) : null,
                  child: const Text('上一页'),
                ),
                Text('第 ${_page + 1} / $count 页'),
                TextButton(
                  onPressed: _page + 1 < count
                      ? () => setState(() => _page++)
                      : null,
                  child: const Text('下一页'),
                ),
              ],
            ),
            Expanded(
              child: FutureBuilder<PdfPreviewPageImage>(
                key: ValueKey(_page),
                future: _loadPage(),
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return Center(child: Text('页面读取失败：${snapshot.error}'));
                  }
                  final page = snapshot.data;
                  if (page == null) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  return Padding(
                    padding: const EdgeInsets.all(16),
                    child: InteractiveViewer(
                      minScale: 0.8,
                      maxScale: 4,
                      child: Image(image: page.image),
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}
