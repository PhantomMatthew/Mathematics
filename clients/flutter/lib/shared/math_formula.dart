import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';

class MathFormula extends StatelessWidget {
  const MathFormula(this.latex, {super.key, this.textStyle});

  final String latex;
  final TextStyle? textStyle;

  @override
  Widget build(BuildContext context) {
    if (latex.trim().isEmpty) {
      return const SizedBox.shrink();
    }
    final style = Theme.of(context).textTheme.bodyLarge?.merge(textStyle);
    return Semantics(
      label: '公式：$latex',
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Math.tex(
          latex,
          mathStyle: MathStyle.display,
          textStyle: style,
          onErrorFallback: (_) => SelectableText(latex, style: style),
        ),
      ),
    );
  }
}
