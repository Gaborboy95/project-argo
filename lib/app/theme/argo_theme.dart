import 'package:material_ui/material_ui.dart';

import '../../features/shared/argo_components.dart';

import '../../core/settings/app_setting_keys.dart';
import '../../core/settings/settings_service.dart';

/// Flutter-only resolution; system brightness is supplied by MaterialApp.
abstract final class ArgoTheme {
  static ThemeMode mode(SettingsService settings) =>
      switch (settings.get(AppSettingKeys.appearanceThemeMode)) {
        'light' => ThemeMode.light,
        'system' => ThemeMode.system,
        _ => ThemeMode.dark,
      };

  static ThemeData build(SettingsService settings, Brightness brightness) {
    final seed = settings.get(AppSettingKeys.appearanceSeedColor);
    final dark = brightness == Brightness.dark;
    final scheme =
        ColorScheme.fromSeed(
          seedColor: Color(
            0xff000000 | int.parse(seed.substring(1), radix: 16),
          ),
          brightness: brightness,
        ).copyWith(
          surface: dark ? const Color(0xff17191c) : const Color(0xfff2f3f4),
          surfaceContainerLowest: dark ? const Color(0xff101113) : Colors.white,
          surfaceContainerLow: dark
              ? const Color(0xff1e2023)
              : const Color(0xfffafafa),
          surfaceContainer: dark
              ? const Color(0xff242629)
              : const Color(0xffedeef0),
          surfaceContainerHigh: dark
              ? const Color(0xff2b2e32)
              : const Color(0xffe5e7e9),
          surfaceContainerHighest: dark
              ? const Color(0xff34383d)
              : const Color(0xffdcdfe2),
          onSurface: dark ? const Color(0xfff1f3f5) : const Color(0xff202327),
          onSurfaceVariant: dark
              ? const Color(0xffb6bbc2)
              : const Color(0xff545a62),
          outlineVariant: dark
              ? const Color(0xff43484f)
              : const Color(0xffc7cbcf),
        );
    final base = ThemeData(colorScheme: scheme, useMaterial3: true);
    final fallback = [
      ...?base.textTheme.bodyMedium?.fontFamilyFallback,
      'Argo CJK',
    ];
    final size = settings.get(AppSettingKeys.appearanceControlSize);
    return base.copyWith(
      cardTheme: CardThemeData(
        elevation: 0,
        color: dark
            ? scheme.surfaceContainerLow
            : scheme.surfaceContainerLowest,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(ArgoSpacing.radius),
          side: BorderSide(color: scheme.outlineVariant.withValues(alpha: .48)),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: Size(ArgoSpacing.touch * size, ArgoSpacing.touch * size),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: Size(ArgoSpacing.touch * size, ArgoSpacing.touch * size),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: Size(ArgoSpacing.touch * size, ArgoSpacing.touch * size),
        ),
      ),
      textTheme: base.typography.englishLike
          .merge(base.textTheme)
          .apply(fontSizeFactor: size, fontFamilyFallback: fallback),
      primaryTextTheme: base.primaryTextTheme.apply(
        fontFamilyFallback: fallback,
      ),
      iconTheme: base.iconTheme.copyWith(size: 24 * size),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(minimumSize: Size(48 * size, 48 * size)),
      ),
    );
  }
}
