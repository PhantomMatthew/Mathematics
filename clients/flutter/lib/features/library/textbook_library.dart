import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

enum TextbookKind { pdf, image, text }

class TextbookItem {
  const TextbookItem({
    required this.id,
    required this.name,
    required this.storedName,
    required this.kind,
    required this.paragraphs,
    required this.createdAt,
  });

  final String id;
  final String name;
  final String storedName;
  final TextbookKind kind;
  final List<String> paragraphs;
  final DateTime createdAt;

  String get extension => p.extension(storedName).replaceFirst('.', '');

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'stored_name': storedName,
    'kind': kind.name,
    'paragraphs': paragraphs,
    'created_at': createdAt.toUtc().toIso8601String(),
  };

  factory TextbookItem.fromJson(Map<String, dynamic> json) {
    return TextbookItem(
      id: json['id'] as String,
      name: json['name'] as String,
      storedName: json['stored_name'] as String,
      kind: TextbookKind.values.byName(json['kind'] as String),
      paragraphs: (json['paragraphs'] as List? ?? []).cast<String>(),
      createdAt: DateTime.parse(json['created_at'] as String),
    );
  }
}

class TextbookSearchResult {
  const TextbookSearchResult(this.item, this.paragraph, this.index);
  final TextbookItem item;
  final String paragraph;
  final int index;
}

abstract interface class TextbookContentProcessor {
  Future<int> pdfPageCount(String path);
  Future<String> extractPdf(String path);
  Future<String> recognizeImage(Uint8List bytes);
}

class PlatformTextbookContentProcessor implements TextbookContentProcessor {
  const PlatformTextbookContentProcessor();

  static const _channel = MethodChannel('exercitare/textbook_ocr');

  @override
  Future<int> pdfPageCount(String path) async {
    if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
      return await _channel.invokeMethod<int>('pdfPageCount', {'path': path}) ??
          0;
    }
    final output = await _processText('pdfinfo', [path], null);
    return int.parse(
      RegExp(r'^Pages:\s+(\d+)', multiLine: true).firstMatch(output)!.group(1)!,
    );
  }

  @override
  Future<String> extractPdf(String path) async {
    final bytes = await File(path).readAsBytes();
    if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
      return await _channel.invokeMethod<String>('extractPdf', {
            'bytes': bytes,
          }) ??
          '';
    }
    return _processText('pdftotext', ['-', '-'], bytes);
  }

  @override
  Future<String> recognizeImage(Uint8List bytes) async {
    try {
      if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
        return await _channel.invokeMethod<String>('recognize', {
              'bytes': bytes,
            }) ??
            '';
      }
      return await _processText('tesseract', [
        'stdin',
        'stdout',
        '-l',
        'chi_sim+eng',
      ], bytes);
    } catch (_) {
      return '';
    }
  }

  Future<String> _processText(
    String executable,
    List<String> arguments,
    Uint8List? bytes,
  ) async {
    final process = await Process.start(executable, arguments);
    if (bytes != null) process.stdin.add(bytes);
    await process.stdin.close();
    final stdout = process.stdout.transform(utf8.decoder).join();
    final stderr = process.stderr.transform(utf8.decoder).join();
    try {
      final results = await Future.wait([stdout, stderr, process.exitCode])
          .timeout(
            const Duration(seconds: 60),
            onTimeout: () {
              process.kill();
              throw TimeoutException('文字提取超过 60 秒');
            },
          );
      if (results[2] != 0) {
        throw ProcessException(executable, arguments, results[1].toString());
      }
      return results[0].toString();
    } catch (_) {
      process.kill();
      rethrow;
    }
  }
}

class TextbookLibraryStore {
  TextbookLibraryStore(this.root, {TextbookContentProcessor? processor})
    : _processor = processor ?? const PlatformTextbookContentProcessor();

  static const maxDocumentBytes = 200 * 1024 * 1024;
  static const maxImageBytes = 25 * 1024 * 1024;
  static const maxPdfPages = 500;
  static final _stores = <String, Future<TextbookLibraryStore>>{};

  final Directory root;
  final TextbookContentProcessor _processor;
  final List<TextbookItem> items = [];
  bool _active = true;

  void invalidate() => _active = false;

  void _checkActive() {
    if (!_active) throw StateError('教材库已清理，导入已取消');
  }

  static const supportedExtensions = {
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
  };
  static const _imageExtensions = {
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
  };

  static String _scopeName(String scope) =>
      base64Url.encode(utf8.encode(scope));

  static Future<Directory> _rootForScope(String scope) async {
    if (scope.isEmpty) throw StateError('请先登录后使用教材库');
    return Directory(
      p.join(
        (await getApplicationSupportDirectory()).path,
        'textbooks',
        _scopeName(scope),
      ),
    );
  }

  static Future<TextbookLibraryStore> open({
    Directory? root,
    String? scope,
    TextbookContentProcessor? processor,
  }) async {
    if (root != null) {
      final store = TextbookLibraryStore(root, processor: processor);
      await store.load();
      return store;
    }
    final directory = await _rootForScope(scope ?? '');
    return _stores.putIfAbsent(directory.path, () async {
      final store = TextbookLibraryStore(directory, processor: processor);
      await store.load();
      return store;
    });
  }

  static Future<void> deleteScope(String scope) async {
    if (scope.isEmpty) return;
    final root = await _rootForScope(scope);
    final pending = _stores.remove(root.path);
    if (pending != null) (await pending).invalidate();
    if (await root.exists()) await root.delete(recursive: true);
  }

  File get _manifest => File(p.join(root.path, 'library.json'));
  File get _backup => File(p.join(root.path, 'library.backup.json'));
  File get _lock => File(p.join(root.path, '.library.lock'));

  File fileFor(TextbookItem item) => File(p.join(root.path, item.storedName));

  Future<void> load() async {
    items.clear();
    await root.create(recursive: true);
    if (!await _manifest.exists() && await _backup.exists()) {
      await _backup.copy(_manifest.path);
    }
    if (!await _manifest.exists()) return;
    final decoded = jsonDecode(await _manifest.readAsString());
    items.addAll(
      (decoded as List).cast<Map>().map(
        (json) => TextbookItem.fromJson(Map<String, dynamic>.from(json)),
      ),
    );
    items.sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  Future<TextbookItem> importFile(XFile source) async {
    final extension = p
        .extension(source.name)
        .replaceFirst('.', '')
        .toLowerCase();
    if (!supportedExtensions.contains(extension)) {
      throw const FormatException('只支持 PDF、Markdown、纯文本和常用图片格式');
    }
    final length = await source.length();
    final limit = _imageExtensions.contains(extension)
        ? maxImageBytes
        : maxDocumentBytes;
    if (length > limit) {
      throw FormatException(
        '单个${extension == 'pdf' ? '文件' : '图片'}不能超过 ${limit ~/ 1024 ~/ 1024} MiB',
      );
    }
    final bytes = await source.readAsBytes();
    if (bytes.isEmpty) throw const FormatException('文件为空');
    return _withMutationLock(() async {
      final id = const Uuid().v4();
      final storedName = '$id.$extension';
      final destination = File(p.join(root.path, storedName));
      await destination.writeAsBytes(bytes, flush: true);
      try {
        final kind = switch (extension) {
          'pdf' => TextbookKind.pdf,
          'md' || 'markdown' || 'txt' || 'text' => TextbookKind.text,
          _ => TextbookKind.image,
        };
        if (kind == TextbookKind.pdf &&
            await _processor.pdfPageCount(destination.path) > maxPdfPages) {
          throw const FormatException('单个 PDF 不能超过 500 页');
        }
        final text = switch (kind) {
          TextbookKind.pdf => await _processor.extractPdf(destination.path),
          TextbookKind.image => await _processor.recognizeImage(bytes),
          TextbookKind.text => decodeTextbookText(bytes),
        };
        final item = TextbookItem(
          id: id,
          name: source.name,
          storedName: storedName,
          kind: kind,
          paragraphs: textbookParagraphs(text),
          createdAt: DateTime.now().toUtc(),
        );
        _checkActive();
        items.insert(0, item);
        await _save();
        return item;
      } catch (_) {
        items.removeWhere((item) => item.id == id);
        if (await destination.exists()) await destination.delete();
        rethrow;
      }
    });
  }

  Future<void> delete(TextbookItem item) async {
    await _withMutationLock(() async {
      items.removeWhere((candidate) => candidate.id == item.id);
      await _save();
      try {
        final file = fileFor(item);
        if (await file.exists()) await file.delete();
      } catch (_) {
        items.insert(0, item);
        await _save();
        rethrow;
      }
    });
  }

  Future<T> _withMutationLock<T>(Future<T> Function() action) async {
    _checkActive();
    await root.create(recursive: true);
    RandomAccessFile? handle;
    final started = DateTime.now();
    while (handle == null) {
      try {
        await _lock.create(exclusive: true);
        handle = await _lock.open(mode: FileMode.write);
      } on FileSystemException {
        if (await _lock.exists() &&
            DateTime.now().difference(await _lock.lastModified()) >
                const Duration(minutes: 2)) {
          await _lock.delete();
        }
        if (DateTime.now().difference(started) > const Duration(seconds: 30)) {
          throw TimeoutException('教材库正被其他进程使用，请稍后重试');
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
    try {
      await load();
      return await action();
    } finally {
      await handle.close();
      if (await _lock.exists()) await _lock.delete();
    }
  }

  Future<void> _save() async {
    final data = const JsonEncoder.withIndent(
      '  ',
    ).convert(items.map((item) => item.toJson()).toList());
    final next = File('${_manifest.path}.next');
    await next.writeAsString(data, flush: true);
    if (await _manifest.exists()) await _manifest.copy(_backup.path);
    try {
      if (await _manifest.exists()) await _manifest.delete();
      await next.rename(_manifest.path);
      if (await _backup.exists()) await _backup.delete();
    } catch (_) {
      if (await _backup.exists()) await _backup.copy(_manifest.path);
      rethrow;
    }
  }
}

String decodeTextbookText(Uint8List bytes) {
  if (bytes.length >= 2 && bytes[0] == 0xff && bytes[1] == 0xfe) {
    return String.fromCharCodes([
      for (var i = 2; i + 1 < bytes.length; i += 2)
        bytes[i] | (bytes[i + 1] << 8),
    ]);
  }
  if (bytes.length >= 2 && bytes[0] == 0xfe && bytes[1] == 0xff) {
    return String.fromCharCodes([
      for (var i = 2; i + 1 < bytes.length; i += 2)
        (bytes[i] << 8) | bytes[i + 1],
    ]);
  }
  return utf8.decode(bytes);
}

List<String> textbookParagraphs(String source) {
  final normalized = source.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final output = <String>[];
  var current = '';
  void append(String value) {
    final text = value.trim();
    if (text.isNotEmpty) output.addAll(splitTextbookParagraph(text));
  }

  for (final rawLine in normalized.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty) {
      append(current);
      current = '';
      continue;
    }
    final heading = RegExp(r'^#{1,6}\s+').firstMatch(line);
    if (heading != null) {
      append(current);
      current = '';
      append(line.substring(heading.end));
    } else {
      current += '${current.isEmpty ? '' : '\n'}$line';
    }
  }
  append(current);
  return output;
}

List<String> splitTextbookParagraph(String text, {int limit = 1600}) {
  if (text.length <= limit) return [text];
  final result = <String>[];
  var remaining = text;
  const breaks = ['\n', '。', '！', '？', ';', '；'];
  while (remaining.length > limit) {
    final candidate = remaining.substring(0, limit);
    var cut = -1;
    for (final mark in breaks) {
      cut = candidate.lastIndexOf(mark);
      if (cut >= 0) break;
    }
    cut = cut < 0 ? limit : cut + 1;
    final part = remaining.substring(0, cut).trim();
    if (part.isNotEmpty) result.add(part);
    remaining = remaining.substring(cut);
  }
  if (remaining.trim().isNotEmpty) result.add(remaining.trim());
  return result;
}

List<TextbookSearchResult> searchTextbooks(
  Iterable<TextbookItem> items,
  String query,
) {
  final needle = query.trim().toLowerCase();
  if (needle.isEmpty) return const [];
  final results = <TextbookSearchResult>[];
  for (final item in items) {
    for (var index = 0; index < item.paragraphs.length; index++) {
      final paragraph = item.paragraphs[index];
      if (paragraph.toLowerCase().contains(needle)) {
        results.add(TextbookSearchResult(item, paragraph, index));
      }
    }
  }
  return results;
}
