import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:exercitare/features/library/textbook_library.dart';
import 'package:exercitare/features/library/textbook_library_page.dart';

class FakeTextbookContentProcessor implements TextbookContentProcessor {
  var pdfText = '';
  var imageText = '';
  var pageCount = 1;
  Completer<void>? pdfGate;
  final extractedPaths = <String>[];

  @override
  Future<int> pdfPageCount(String path) async => pageCount;

  @override
  Future<String> extractPdf(String path) async {
    extractedPaths.add(path);
    await pdfGate?.future;
    return pdfText;
  }

  @override
  Future<String> recognizeImage(Uint8List bytes) async => imageText;
}

void main() {
  late Directory temporary;
  late FakeTextbookContentProcessor processor;

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('textbook-library-test');
    processor = FakeTextbookContentProcessor();
  });

  tearDown(() async {
    if (await temporary.exists()) await temporary.delete(recursive: true);
  });

  test('Markdown 导入、检索、持久化与删除', () async {
    final source = File('${temporary.path}/竞赛教程.md');
    await source.writeAsString(
      '# 容斥原理\n\n两个集合并集使用容斥原理计算。\n\n公式为 \$|A\\cup B|\$。',
    );
    final store = await TextbookLibraryStore.open(
      root: Directory('${temporary.path}/library'),
      processor: processor,
    );

    final item = await store.importFile(XFile(source.path));

    expect(item.kind, TextbookKind.text);
    expect(item.paragraphs, hasLength(3));
    expect(item.paragraphs.first, '容斥原理');
    expect(searchTextbooks(store.items, '容斥原理'), hasLength(2));
    expect(await store.fileFor(item).exists(), isTrue);

    final restored = await TextbookLibraryStore.open(
      root: Directory('${temporary.path}/library'),
      processor: processor,
    );
    expect(restored.items, hasLength(1));
    expect(restored.items.single.paragraphs, item.paragraphs);

    await restored.delete(item);
    final empty = await TextbookLibraryStore.open(
      root: Directory('${temporary.path}/library'),
      processor: processor,
    );
    expect(empty.items, isEmpty);
    expect(await store.fileFor(item).exists(), isFalse);
  });

  test('PDF 使用跨平台提取器并保存原文件', () async {
    final source = File('${temporary.path}/函数教材.pdf');
    await source.writeAsBytes(Uint8List.fromList([1, 2, 3, 4]));
    processor.pdfText = '二次函数\n\n对称轴是 x = -b / 2a。';
    final store = await TextbookLibraryStore.open(
      root: Directory('${temporary.path}/library'),
      processor: processor,
    );

    final item = await store.importFile(XFile(source.path));

    expect(item.kind, TextbookKind.pdf);
    expect(processor.extractedPaths, [store.fileFor(item).path]);
    expect(searchTextbooks(store.items, '对称轴').single.item.id, item.id);
    expect(await store.fileFor(item).readAsBytes(), [1, 2, 3, 4]);
  });

  test('图片保存原图并持久化 OCR 文本', () async {
    final source = File('${temporary.path}/三角函数.png');
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
    );
    await source.writeAsBytes(bytes);
    processor.imageText = '图片教材\n\n三角函数研究角度与边长之间的关系。';
    final store = await TextbookLibraryStore.open(
      root: Directory('${temporary.path}/library'),
      processor: processor,
    );

    final item = await store.importFile(XFile(source.path));

    expect(item.kind, TextbookKind.image);
    expect(item.paragraphs, ['图片教材', '三角函数研究角度与边长之间的关系。']);
    expect(searchTextbooks(store.items, '三角函数'), isNotEmpty);

    await source.delete();
    final restored = await TextbookLibraryStore.open(
      root: Directory('${temporary.path}/library'),
      processor: processor,
    );
    expect(await restored.fileFor(item).readAsBytes(), bytes);
    expect(restored.items.single.paragraphs, item.paragraphs);
  });

  test('段落解析保留公式并按标题与空行切分', () {
    final paragraphs = textbookParagraphs(
      '# 第一章 函数\n\n二次函数 \$y=x^2\$ 的图像是抛物线。\n对称轴是 \$x=0\$。',
    );
    expect(paragraphs, ['第一章 函数', '二次函数 \$y=x^2\$ 的图像是抛物线。\n对称轴是 \$x=0\$。']);
  });

  test('超过文件大小上限在读取内容前拒绝', () async {
    final source = File('${temporary.path}/ oversized.pdf');
    final handle = await source.open(mode: FileMode.write);
    await handle.truncate(TextbookLibraryStore.maxDocumentBytes + 1);
    await handle.close();
    final store = await TextbookLibraryStore.open(
      root: Directory('${temporary.path}/library'),
      processor: processor,
    );

    await expectLater(
      store.importFile(XFile(source.path)),
      throwsA(isA<FormatException>()),
    );
    expect(store.items, isEmpty);
  });

  test('PDF 页数超限会清理已复制文件', () async {
    final source = File('${temporary.path}/large.pdf');
    await source.writeAsBytes(Uint8List.fromList([1, 2, 3]));
    processor.pageCount = TextbookLibraryStore.maxPdfPages + 1;
    final store = await TextbookLibraryStore.open(
      root: Directory('${temporary.path}/library'),
      processor: processor,
    );

    await expectLater(
      store.importFile(XFile(source.path)),
      throwsA(isA<FormatException>()),
    );
    expect(store.items, isEmpty);
    expect(
      Directory('${temporary.path}/library').listSync().whereType<File>().where(
        (file) => file.path.endsWith('.pdf'),
      ),
      isEmpty,
    );
  });

  test('多个 Store 并发导入仍保留完整清单', () async {
    final root = Directory('${temporary.path}/library');
    final first = await TextbookLibraryStore.open(
      root: root,
      processor: processor,
    );
    final second = await TextbookLibraryStore.open(
      root: root,
      processor: processor,
    );
    final imports = <Future<TextbookItem>>[
      for (var i = 0; i < 10; i++) ...[
        () async {
          final source = File('${temporary.path}/first-$i.txt');
          await source.writeAsString('第一份教材 $i');
          return first.importFile(XFile(source.path));
        }(),
        () async {
          final source = File('${temporary.path}/second-$i.txt');
          await source.writeAsString('第二份教材 $i');
          return second.importFile(XFile(source.path));
        }(),
      ],
    ];
    await Future.wait(imports);

    final restored = await TextbookLibraryStore.open(
      root: root,
      processor: processor,
    );
    expect(restored.items, hasLength(20));
    expect(searchTextbooks(restored.items, '教材'), hasLength(20));
  });

  test('教材库失效后迟到导入不能落盘', () async {
    final root = Directory('${temporary.path}/library');
    final source = File('${temporary.path}/late.pdf');
    await source.writeAsBytes(Uint8List.fromList([1, 2, 3]));
    processor.pdfGate = Completer<void>();
    final store = await TextbookLibraryStore.open(
      root: root,
      processor: processor,
    );
    final importing = store.importFile(XFile(source.path));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    store.invalidate();
    processor.pdfGate!.complete();

    await expectLater(importing, throwsA(isA<StateError>()));
    expect(store.items, isEmpty);
    expect(File('${root.path}/library.json').existsSync(), isFalse);
  });

  test('清单丢失时从备份恢复', () async {
    final root = Directory('${temporary.path}/library');
    final source = File('${temporary.path}/备份教材.txt');
    await source.writeAsString('备份恢复正文');
    final store = await TextbookLibraryStore.open(
      root: root,
      processor: processor,
    );
    final item = await store.importFile(XFile(source.path));
    final manifest = File('${root.path}/library.json');
    await manifest.copy('${root.path}/library.backup.json');
    await manifest.delete();

    final restored = await TextbookLibraryStore.open(
      root: root,
      processor: processor,
    );
    expect(restored.items.single.id, item.id);
    expect(restored.items.single.paragraphs, ['备份恢复正文']);
  });

  testWidgets('教材页展示导入内容并支持打开文本教材', (tester) async {
    late TextbookLibraryStore store;
    late TextbookItem item;
    await tester.runAsync(() async {
      final source = File('${temporary.path}/阅读教材.txt');
      await source.writeAsString('阅读教材正文');
      store = await TextbookLibraryStore.open(
        root: Directory('${temporary.path}/library'),
        processor: processor,
      );
      item = await store.importFile(XFile(source.path));
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: TextbookLibraryPage(store: store)),
      ),
    );
    expect(find.byKey(const ValueKey('importTextbook')), findsOneWidget);
    expect(find.text('阅读教材.txt'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('textbook_${item.id}')));
    await tester.pump();
    expect(find.text('阅读教材正文'), findsOneWidget);
    expect(find.text('文本教材 · 可选择与复制'), findsOneWidget);
  });
}
