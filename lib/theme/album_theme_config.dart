import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

@immutable
class AlbumThemeConfig {
  const AlbumThemeConfig({
    this.liquidGlass = LiquidGlassQuality.ultra,
    this.colorStyle = ColorStyle.monochrome,
    this.seedColor = const Color(0xFF808080),
    this.themeMode = ThemeMode.system,
  });

  final LiquidGlassQuality? liquidGlass;
  final ColorStyle colorStyle;
  final Color seedColor;
  final ThemeMode themeMode;

  ThemeData buildTheme(Brightness brightness) {
    final scheme = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: brightness,
      style: colorStyle,
    );
    return ThemeData(
      colorScheme: scheme,
    );
  }
}
