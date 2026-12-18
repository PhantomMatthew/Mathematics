import 'package:flutter/material.dart';

abstract final class ZhiyueColors {
  static const frame = Color(0xFFC6C9F3);
  static const window = Color(0xFFF1F2F0);
  static const ink = Color(0xFF25262B);
  static const sub = Color(0xFF6C707D);
  static const faint = Color(0xFFA3A6B2);
  static const line = Color(0xFFE5E6EA);
  static const blue = Color(0xFF2B6FF7);
  static const blueDark = Color(0xFF1C5AD9);
  static const blueSoft = Color(0xFFE3EEFE);
  static const cyan = Color(0xFF4EC9F5);
  static const navy = Color(0xFF16224F);
  static const yellowSoft = Color(0xFFFFF3CF);
  static const yellowInk = Color(0xFF855600);
  static const pink = Color(0xFFFF5A92);
  static const pinkSoft = Color(0xFFFFE7EF);
  static const pinkInk = Color(0xFFB51D55);
  static const green = Color(0xFF2FC06E);
  static const greenSoft = Color(0xFFDEF6E7);
  static const greenInk = Color(0xFF137A41);
}

ThemeData buildZhiyueTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: ZhiyueColors.blue,
    brightness: Brightness.light,
    surface: Colors.white,
  );
  final outline = OutlineInputBorder(
    borderRadius: BorderRadius.circular(14),
    borderSide: const BorderSide(color: ZhiyueColors.line),
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme.copyWith(
      primary: ZhiyueColors.blue,
      onPrimary: Colors.white,
      secondary: ZhiyueColors.cyan,
      surface: Colors.white,
      onSurface: ZhiyueColors.ink,
      outline: ZhiyueColors.line,
    ),
    scaffoldBackgroundColor: ZhiyueColors.window,
    canvasColor: ZhiyueColors.window,
    fontFamilyFallback: const ['PingFang SC', 'Microsoft YaHei'],
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      foregroundColor: ZhiyueColors.ink,
      elevation: 0,
      centerTitle: false,
    ),
    cardTheme: CardThemeData(
      color: Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white,
      border: outline,
      enabledBorder: outline,
      focusedBorder: outline.copyWith(
        borderSide: const BorderSide(color: ZhiyueColors.blue, width: 1.4),
      ),
      errorBorder: outline.copyWith(
        borderSide: BorderSide(color: scheme.error),
      ),
      focusedErrorBorder: outline.copyWith(
        borderSide: BorderSide(color: scheme.error, width: 1.4),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: ZhiyueColors.blue,
        foregroundColor: Colors.white,
        shape: const StadiumBorder(),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: ZhiyueColors.ink,
        side: const BorderSide(color: ZhiyueColors.line),
        backgroundColor: Colors.white,
        shape: const StadiumBorder(),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: ZhiyueColors.blueDark),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: ZhiyueColors.blue,
      foregroundColor: Colors.white,
      shape: StadiumBorder(),
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 68,
      backgroundColor: Colors.white.withValues(alpha: 0.96),
      surfaceTintColor: Colors.transparent,
      indicatorColor: ZhiyueColors.blueSoft,
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          size: 21,
          color: states.contains(WidgetState.selected)
              ? ZhiyueColors.blueDark
              : ZhiyueColors.sub,
        ),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => TextStyle(
          fontSize: 10,
          fontWeight: states.contains(WidgetState.selected)
              ? FontWeight.w600
              : FontWeight.w500,
          color: states.contains(WidgetState.selected)
              ? ZhiyueColors.blueDark
              : ZhiyueColors.sub,
        ),
      ),
    ),
    navigationRailTheme: const NavigationRailThemeData(
      backgroundColor: Colors.white,
      indicatorColor: ZhiyueColors.blueSoft,
      selectedIconTheme: IconThemeData(color: ZhiyueColors.blueDark, size: 20),
      unselectedIconTheme: IconThemeData(color: ZhiyueColors.sub, size: 20),
      selectedLabelTextStyle: TextStyle(
        color: ZhiyueColors.blueDark,
        fontWeight: FontWeight.w600,
        fontSize: 14,
      ),
      unselectedLabelTextStyle: TextStyle(
        color: ZhiyueColors.sub,
        fontWeight: FontWeight.w500,
        fontSize: 14,
      ),
    ),
    tabBarTheme: const TabBarThemeData(
      labelColor: ZhiyueColors.blueDark,
      unselectedLabelColor: ZhiyueColors.sub,
      indicatorColor: ZhiyueColors.blue,
      dividerColor: ZhiyueColors.line,
    ),
    dividerTheme: const DividerThemeData(color: ZhiyueColors.line, space: 1),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: ZhiyueColors.navy,
      contentTextStyle: const TextStyle(color: Colors.white),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
  );
}

class ZhiyueLogo extends StatelessWidget {
  const ZhiyueLogo({super.key, this.size = 40});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [ZhiyueColors.cyan, ZhiyueColors.blue],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      child: CustomPaint(painter: _ZhiyueLogoPainter(size)),
    );
  }
}

class _ZhiyueLogoPainter extends CustomPainter {
  const _ZhiyueLogoPainter(this.size);

  final double size;

  @override
  void paint(Canvas canvas, Size canvasSize) {
    final path = Path()
      ..moveTo(size * 0.22, size * 0.28)
      ..quadraticBezierTo(size * 0.5, size * 1.02, size * 0.78, size * 0.28);
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = size * 0.075
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawCircle(
      Offset(size * 0.5, size * 0.65),
      size * 0.08,
      Paint()..color = const Color(0xFFFDE28A),
    );
  }

  @override
  bool shouldRepaint(_ZhiyueLogoPainter oldDelegate) =>
      oldDelegate.size != size;
}

class ZhiyueChip extends StatelessWidget {
  const ZhiyueChip(
    this.text, {
    super.key,
    this.background = ZhiyueColors.blueSoft,
    this.foreground = ZhiyueColors.blueDark,
    this.icon,
  });

  final String text;
  final Color background;
  final Color foreground;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: foreground),
            const SizedBox(width: 5),
          ],
          Text(
            text,
            style: TextStyle(
              color: foreground,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// 一组向下开口的抛物线，作为品牌装饰（对应原生客户端的 ZYCurves）。
class ZhiyueCurves extends CustomPainter {
  const ZhiyueCurves({this.count = 7, this.opacity = 0.5, this.width = 1.2});

  final int count;
  final double opacity;
  final double width;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: opacity)
      ..style = PaintingStyle.stroke
      ..strokeWidth = width;
    for (var i = 0; i < count; i++) {
      final inset = i * 14.0;
      final path = Path()
        ..moveTo(inset, 0)
        ..quadraticBezierTo(
          size.width / 2,
          size.height * 1.8 - i * 40,
          size.width - inset,
          0,
        );
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(ZhiyueCurves oldDelegate) =>
      oldDelegate.count != count ||
      oldDelegate.opacity != opacity ||
      oldDelegate.width != width;
}
