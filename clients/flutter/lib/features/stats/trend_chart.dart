import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/stats.dart';

class TrendChartData {
  const TrendChartData({
    required this.maxValue,
    required this.newMistakes,
    required this.reviewed,
    required this.mastered,
  });

  final int maxValue;
  final List<Offset> newMistakes;
  final List<Offset> reviewed;
  final List<Offset> mastered;
}

TrendChartData buildTrendChartData(List<TrendPoint> points) {
  var maxValue = 1;
  for (final point in points) {
    maxValue = math.max(
      maxValue,
      math.max(point.newMistakes, math.max(point.reviewed, point.mastered)),
    );
  }
  List<Offset> map(int Function(TrendPoint point) value) {
    return [
      for (var index = 0; index < points.length; index += 1)
        Offset(
          points.length == 1 ? 0 : index / (points.length - 1),
          value(points[index]) / maxValue,
        ),
    ];
  }

  return TrendChartData(
    maxValue: maxValue,
    newMistakes: map((point) => point.newMistakes),
    reviewed: map((point) => point.reviewed),
    mastered: map((point) => point.mastered),
  );
}

class TrendChart extends StatelessWidget {
  const TrendChart({super.key, required this.points});

  final List<TrendPoint> points;

  @override
  Widget build(BuildContext context) {
    final data = buildTrendChartData(points);
    return Column(
      children: [
        Wrap(
          spacing: 12,
          children: const [
            _Legend(color: Colors.indigo, label: '新增'),
            _Legend(color: Colors.orange, label: '复习'),
            _Legend(color: Colors.green, label: '掌握'),
          ],
        ),
        const SizedBox(height: 8),
        SizedBox(
          key: const ValueKey('trendChart'),
          height: 220,
          width: double.infinity,
          child: CustomPaint(
            painter: _TrendChartPainter(
              data: data,
              axisColor: Theme.of(context).colorScheme.outlineVariant,
            ),
          ),
        ),
        if (points.isNotEmpty)
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  points.first.date,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text('峰值 ${data.maxValue}'),
              ),
              Expanded(
                child: Text(
                  points.last.date,
                  textAlign: TextAlign.right,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
      ],
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 12, height: 12, color: color),
        const SizedBox(width: 4),
        Text(label),
      ],
    );
  }
}

class _TrendChartPainter extends CustomPainter {
  const _TrendChartPainter({required this.data, required this.axisColor});

  final TrendChartData data;
  final Color axisColor;

  @override
  void paint(Canvas canvas, Size size) {
    final axis = Paint()
      ..color = axisColor
      ..strokeWidth = 1;
    for (var index = 0; index <= 4; index += 1) {
      final y = size.height * index / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), axis);
    }
    _drawSeries(canvas, size, data.newMistakes, Colors.indigo);
    _drawSeries(canvas, size, data.reviewed, Colors.orange);
    _drawSeries(canvas, size, data.mastered, Colors.green);
  }

  void _drawSeries(Canvas canvas, Size size, List<Offset> points, Color color) {
    if (points.isEmpty) {
      return;
    }
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    final path = Path();
    for (var index = 0; index < points.length; index += 1) {
      final point = points[index];
      final position = Offset(
        point.dx * size.width,
        size.height * (1 - point.dy),
      );
      if (index == 0) {
        path.moveTo(position.dx, position.dy);
      } else {
        path.lineTo(position.dx, position.dy);
      }
      canvas.drawCircle(position, 2.5, Paint()..color = color);
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_TrendChartPainter oldDelegate) {
    return oldDelegate.data != data || oldDelegate.axisColor != axisColor;
  }
}
