import 'package:flutter/material.dart';

enum Style {
  calm(
    '日常',
    0xfff6f8f5,
    0xff5b8a72,
    0xffe8f0eb,
    0xff3e6b55,
    0xffe8f0eb,
    0xff2f5844,
  ),
  light(
    '活跃',
    0xfff4f8fc,
    0xff2e86de,
    0xff48dbfb,
    0xff005da6,
    0xffeaf1ff,
    0xff004e92,
  ),
  fire(
    '高度活跃',
    0xfffff8f6,
    0xffff5e3a,
    0xffe84118,
    0xffc43210,
    0xffffeae3,
    0xffa9280b,
  );

  const Style(
    this.label,
    this.bg,
    this.base,
    this.accent,
    this.deep,
    this.tint,
    this.dark,
  );
  final String label;
  final int bg, base, accent, deep, tint, dark;
  ThemeData get darkTheme => ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(
      seedColor: Color(base),
      brightness: Brightness.dark,
    ),
    bottomSheetTheme: const BottomSheetThemeData(showDragHandle: true),
  );
  ThemeData get theme {
    final scheme = ColorScheme.fromSeed(seedColor: Color(base)).copyWith(
      primary: Color(deep),
      secondary: Color(base),
      tertiary: Color(accent),
      primaryContainer: Color(tint),
      surface: Colors.white,
      onSurface: const Color(0xff171c1f),
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: Color(bg),
      appBarTheme: AppBarTheme(
        backgroundColor: Color(bg),
        foregroundColor: Color(deep),
        elevation: 0,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Color(tint).withValues(alpha: .42),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Colors.white,
        showDragHandle: true,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
      ),
    );
  }
}
