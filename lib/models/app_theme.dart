/// Copyright (C) 2026 jiangjie977
///
/// This file is part of Wecho.
///
/// Wecho is free software: you can redistribute it and/or modify
/// it under the terms of the GNU General Public License as published by
/// the Free Software Foundation, either version 3 of the License, or
/// (at your option) any later version.
///
/// Wecho is distributed in the hope that it will be useful,
/// but WITHOUT ANY WARRANTY; without even the implied warranty of
/// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
/// GNU General Public License for more details.
///
/// You should have received a copy of the GNU General Public License
/// along with Wecho.  If not, see <https://www.gnu.org/licenses/>.

import 'dart:math';
import 'package:flutter/material.dart';

enum AppTheme {
  defaultTheme,
  greenApple,
  honey,
  strawberry,
  yinYang,
  coralMagenta,
  lavenderPurple,
  tealCyan,
  random
}

Color _randomSeed = const Color(0xFF448AFF);

void rollRandomSeed() {
  final hue = Random().nextDouble() * 360;
  _randomSeed = HSLColor.fromAHSL(1.0, hue, 0.6, 0.5).toColor();
}

/// Build ColorScheme for a given theme and brightness, generated from seeds.
class AppThemeBuilder {
  static const Map<AppTheme, Color> _seeds = {
    AppTheme.defaultTheme: Color(0xFF448AFF),
    AppTheme.greenApple: Color(0xFF006D2F),
    AppTheme.honey: Color(0xFF885200),
    AppTheme.strawberry: Color(0xFFB61E40),
    AppTheme.yinYang: Color(0xFF000000),
    AppTheme.coralMagenta: Color(0xFFD9376E),
    AppTheme.lavenderPurple: Color(0xFF6750A4),
    AppTheme.tealCyan: Color(0xFF006A6A),
  };

  static ColorScheme build(AppTheme theme, Brightness brightness) {
    final seed = theme == AppTheme.random
        ? _randomSeed
        : _seeds[theme] ?? _seeds[AppTheme.defaultTheme]!;
    return ColorScheme.fromSeed(seedColor: seed, brightness: brightness);
  }
}
