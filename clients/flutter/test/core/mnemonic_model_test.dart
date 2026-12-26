import 'package:flutter_test/flutter_test.dart';
import 'package:exercitare/core/models/mnemonic.dart';

void main() {
  test('mnemonic content preserves governed fields and recall cards', () {
    final source = MnemonicContent(
      id: 'content-1',
      status: 'draft',
      sourceTitle: '原创整理',
      license: 'original',
      body: MnemonicBody(
        title: '平方差助记',
        strategy: 'rhyme',
        lines: const [
          MnemonicLine(
            text: '平方差，和乘差',
            meaning: '两数平方的差等于和与差的乘积',
            formulaAnchors: ['a^2-b^2=(a+b)(a-b)'],
          ),
        ],
        cautions: const ['注意两项的位置'],
        recallCards: const [
          MnemonicRecallCard(
            kind: 'reconstruct',
            cue: '写出公式',
            answer: 'a^2-b^2=(a+b)(a-b)',
          ),
        ],
        sourceContext: const {
          'catalog_version': 7,
          'kp_code': 'math.test',
          'formulas': ['a^2-b^2=(a+b)(a-b)'],
        },
        aiAssistance: const {
          'purpose_version': 'learning_mnemonic_v1',
          'provider': 'mock',
          'model': 'mock-text',
          'mock': true,
          'degraded': false,
        },
      ),
    );

    final decoded = MnemonicContent.fromJson({
      ...source.toJson(),
      'id': 'content-1',
      'status': 'draft',
    });
    expect(decoded.id, 'content-1');
    expect(decoded.body.lines.single.formulaAnchors.single, contains('a+b'));
    expect(decoded.body.recallCards.single.kind, 'reconstruct');
    expect(decoded.body.aiAssistance?['provider'], 'mock');
    expect(decoded.toJson(), source.toJson());
  });
}
