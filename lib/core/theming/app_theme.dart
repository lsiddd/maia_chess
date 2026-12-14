import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'board_theme.dart';

/// A four-point rhythm shared by screens and controls.
abstract final class AppSpacing {
  static const xs = 4.0;
  static const s = 8.0;
  static const m = 12.0;
  static const l = 16.0;
  static const xl = 24.0;
  static const xxl = 32.0;
}

abstract final class AppRadius {
  static const small = 12.0;
  static const medium = 16.0;
  static const large = 20.0;
  static const xl = 28.0;
  static const pill = 999.0;
}

abstract final class AppMotion {
  static const fast = Duration(milliseconds: 150);
  static const medium = Duration(milliseconds: 250);
  static const slow = Duration(milliseconds: 350);
  static const curve = Easing.emphasizedDecelerate;

  static Duration duration(BuildContext context, Duration duration) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : duration;
}

abstract final class AppTypography {
  static const accentFontFamily = 'Roboto Flex';
}

abstract final class AppTheme {
  static ThemeData get light => lightFor(BoardTheme.brown);
  static ThemeData get dark => darkFor(BoardTheme.brown);
  static ThemeData lightFor(BoardTheme board, [ColorScheme? dynamicScheme]) =>
      _build(Brightness.light, board, dynamicScheme);
  static ThemeData darkFor(BoardTheme board, [ColorScheme? dynamicScheme]) =>
      _build(Brightness.dark, board, dynamicScheme);

  static ThemeData _build(
    Brightness brightness,
    BoardTheme board,
    ColorScheme? scheme,
  ) {
    final colors =
        scheme ??
        ColorScheme.fromSeed(
          seedColor: const Color(0xff6750a4),
          brightness: brightness,
        );
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: colors,
      fontFamily: AppTypography.accentFontFamily,
      extensions: [BoardAppearance(boardTheme: board)],
    );
    final t = base.textTheme;
    TextStyle? emphasized(TextStyle? style) => style?.copyWith(
      fontWeight: FontWeight.w600,
      fontVariations: const [FontVariation('GRAD', 30)],
    );
    final text = t.copyWith(
      headlineLarge: emphasized(t.headlineLarge),
      headlineMedium: emphasized(t.headlineMedium),
      headlineSmall: emphasized(t.headlineSmall),
      titleLarge: emphasized(t.titleLarge),
      titleMedium: emphasized(t.titleMedium),
      labelLarge: emphasized(t.labelLarge),
    );
    final icons = brightness == Brightness.light
        ? Brightness.dark
        : Brightness.light;
    const size = WidgetStatePropertyAll(Size(48, 48));
    final button = ButtonStyle(
      minimumSize: size,
      textStyle: WidgetStatePropertyAll(text.labelLarge),
      shape: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.pressed)
            ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))
            : const StadiumBorder(),
      ),
      animationDuration: AppMotion.fast,
    );
    return base.copyWith(
      textTheme: text,
      scaffoldBackgroundColor: colors.surface,
      appBarTheme: AppBarThemeData(
        centerTitle: false,
        titleTextStyle: text.titleLarge?.copyWith(
          fontSize: 22,
          fontWeight: FontWeight.w600,
        ),
        backgroundColor: colors.surface,
        foregroundColor: colors.onSurface,
        systemOverlayStyle: SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarBrightness: brightness,
          statusBarIconBrightness: icons,
          systemNavigationBarColor: Colors.transparent,
          systemNavigationBarIconBrightness: icons,
        ),
      ),
      cardTheme: CardThemeData(
        margin: EdgeInsets.zero,
        elevation: 0,
        color: colors.surfaceContainer,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      filledButtonTheme: FilledButtonThemeData(style: button),
      outlinedButtonTheme: OutlinedButtonThemeData(style: button),
      segmentedButtonTheme: const SegmentedButtonThemeData(
        style: ButtonStyle(minimumSize: size),
      ),
      iconButtonTheme: const IconButtonThemeData(
        style: ButtonStyle(minimumSize: size),
      ),
      listTileTheme: ListTileThemeData(
        iconColor: colors.onSurfaceVariant,
        titleTextStyle: text.titleMedium,
        subtitleTextStyle: text.bodyMedium?.copyWith(
          color: colors.onSurfaceVariant,
        ),
        minVerticalPadding: 12,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      ),
      dividerTheme: DividerThemeData(space: 1, color: colors.outlineVariant),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: colors.surfaceContainerLow,
        showDragHandle: true,
      ),
      inputDecorationTheme: const InputDecorationThemeData(filled: true),
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: colors.surfaceContainer,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        linearTrackColor: colors.secondaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
    );
  }
}
