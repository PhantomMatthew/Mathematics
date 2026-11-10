import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/core/models/competition.dart';
import 'package:math_mistakes/features/competition/content_editor_page.dart';

void main() {
  test('unchanged editor code keeps every original block and caption', () {
    const problem = ContentProblem(
      codeBlocks: [
        ContentCodeBlock(
          language: 'cpp',
          source: 'int main() {}',
          caption: '参考程序',
        ),
        ContentCodeBlock(language: 'text', source: 'sample output'),
      ],
      images: ['content/author/image.png'],
    );
    const source = 'int main() {}\nsample output';
    final blocks = editorCodeBlocks(problem, source, source);
    expect(blocks, hasLength(2));
    expect(blocks[0]['language'], 'cpp');
    expect(blocks[0]['caption'], '参考程序');
    expect(blocks[1]['source'], 'sample output');
    expect(problem.images, ['content/author/image.png']);

    final edited = editorCodeBlocks(problem, source, 'print(1)');
    expect(edited, [
      {'language': 'text', 'source': 'print(1)'},
    ]);
  });

  test(
    'paper editor preserves sections and only moves newly selected items',
    () {
      const paper = ContentPaper(
        sections: [
          ContentPaperSection(
            title: '选择',
            items: [ContentPaperItem(contentId: 'p1', revision: 2)],
          ),
          ContentPaperSection(
            title: '证明',
            items: [ContentPaperItem(contentId: 'p2', revision: 3)],
          ),
        ],
      );
      final unchanged = editorPaperSections(paper, {'p1', 'p2'}, const []);
      expect(unchanged, hasLength(2));
      expect(unchanged[0]['title'], '选择');
      expect(unchanged[1]['title'], '证明');
      expect(unchanged[1]['items'], [
        {'content_id': 'p2', 'revision': 3},
      ]);

      final changed = editorPaperSections(
        paper,
        {'p2', 'p3'},
        const [ContentDocument(id: 'p3', publishedRevision: 4)],
      );
      expect(changed, hasLength(1));
      expect(changed.single['title'], '证明');
      expect(changed.single['items'], [
        {'content_id': 'p2', 'revision': 3},
        {'content_id': 'p3', 'revision': 4},
      ]);
    },
  );
}
