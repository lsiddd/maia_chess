import 'package:flutter/material.dart';
import 'package:material_color_utilities/palettes/tonal_palette.dart';

/// Names are persisted keys. Fixed tone pairs keep the pieces legible
/// regardless of the host system palette and brightness.
enum BoardTheme {
  brown('Amber', 76),
  blue('Azure', 245),
  green('Sage', 158),
  purple('Violet', 302);

  const BoardTheme(this.label, this.hue);
  final String label;
  final double hue;
  static final _tones = {
    for (final theme in values)
      theme: (
        light: Color(TonalPalette.of(theme.hue, 19).get(92)),
        dark: Color(TonalPalette.of(theme.hue, 31).get(59)),
        ink: Color(TonalPalette.of(theme.hue, 40).get(15)),
        highlight: Color(TonalPalette.of((theme.hue + 155) % 360, 64).get(78)),
      ),
  };
  Color get light => _tones[this]!.light;
  Color get dark => _tones[this]!.dark;
  Color get ink => _tones[this]!.ink;
  Color get highlight => _tones[this]!.highlight;
}

class BoardSurface extends StatelessWidget {
  const BoardSurface(this.theme, {super.key});
  final BoardTheme theme;
  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(painter: _Squares(theme), size: Size.infinite),
  );
}

class _Squares extends CustomPainter {
  const _Squares(this.theme);
  final BoardTheme theme;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = theme.light);
    final paint = Paint()
      ..color = theme.dark
      ..isAntiAlias = false;
    final cell = size.width / 8;
    for (int y = 0; y < 8; y++) {
      for (int x = 1 - y % 2; x < 8; x += 2) {
        canvas.drawRect(Rect.fromLTWH(cell * x, cell * y, cell, cell), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_Squares oldDelegate) => theme != oldDelegate.theme;
}

class BoardAppearance extends ThemeExtension<BoardAppearance> {
  const BoardAppearance({this.boardTheme = BoardTheme.brown});

  final BoardTheme boardTheme;

  static BoardAppearance of(BuildContext context) =>
      Theme.of(context).extension<BoardAppearance>() ?? const BoardAppearance();

  @override
  BoardAppearance copyWith({BoardTheme? boardTheme}) =>
      BoardAppearance(boardTheme: boardTheme ?? this.boardTheme);

  @override
  BoardAppearance lerp(covariant BoardAppearance? other, double t) =>
      other == null || t < 0.5 ? this : other;
}
