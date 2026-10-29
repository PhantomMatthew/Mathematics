import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:math_mistakes/shared/math_formula.dart';

void main() {
  testWidgets('有效 LaTeX 使用公式组件渲染', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: MathFormula(r'\frac{a}{b}'))),
    );

    expect(find.byType(Math), findsOneWidget);
    expect(find.text(r'\frac{a}{b}'), findsNothing);
  });

  testWidgets('非法 LaTeX 回退为可选中的原始文本', (tester) async {
    const source = r'\notARealCommand{';
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: MathFormula(source))),
    );

    expect(find.byType(SelectableText), findsOneWidget);
    expect(find.text(source), findsOneWidget);
  });
}
