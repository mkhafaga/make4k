import 'package:flutter/material.dart';

/// The indigo of the app icon (tools/make_icon.dart); every colour in the app
/// is derived from it, so light and dark mode match the icon.
const brandSeed = Color(0xFF4338CA);

/// Make4K's look in [brightness]. Widgets take their colours from the
/// resulting [ColorScheme] (never fixed colours), so both modes work.
ThemeData buildTheme(Brightness brightness) {
  // Fidelity keeps the icon's strong indigo; the default variant greys it out.
  final scheme = ColorScheme.fromSeed(
    seedColor: brandSeed,
    brightness: brightness,
    dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
  );
  return ThemeData(colorScheme: scheme, useMaterial3: true);
}
