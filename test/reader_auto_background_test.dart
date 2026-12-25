import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/pages/reader/auto_background.dart';

Uint8List _solidRgba(int w, int h, int r, int g, int b) {
  final buf = Uint8List(w * h * 4);
  for (var i = 0; i < w * h; i++) {
    final p = i * 4;
    buf[p] = r;
    buf[p + 1] = g;
    buf[p + 2] = b;
    buf[p + 3] = 255;
  }
  return buf;
}

Uint8List _splitRgba(int w, int h, List<int> topRgb, List<int> botRgb) {
  final buf = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    final rgb = y < h ~/ 2 ? topRgb : botRgb;
    for (var x = 0; x < w; x++) {
      final p = (y * w + x) * 4;
      buf[p] = rgb[0];
      buf[p + 1] = rgb[1];
      buf[p + 2] = rgb[2];
      buf[p + 3] = 255;
    }
  }
  return buf;
}

void main() {
  test('pure white page resolves to white solid background', () {
    final bg = chooseBackgroundFromRgba(
      _solidRgba(200, 300, 255, 255, 255),
      200,
      300,
      isLandscape: false,
    );
    expect(bg.gradientColors, isNull);
    expect(bg.primaryColor, const Color(0xFFFFFFFF));
  });

  test('dark manga page resolves to dark solid background', () {
    final bg = chooseBackgroundFromRgba(
      _solidRgba(200, 300, 12, 12, 12),
      200,
      300,
      isLandscape: false,
    );
    expect(bg.gradientColors, isNull);
    expect(bg.isDark, isTrue);
  });

  test('coloured cover border resolves to matching edge colour', () {
    final bg = chooseBackgroundFromRgba(
      _solidRgba(200, 300, 180, 120, 90),
      200,
      300,
      isLandscape: false,
    );
    expect(bg.gradientColors, isNull);
    expect(bg.primaryColor, const Color(0xFFB4785A));
  });

  test('top-dark bottom-white page resolves to vertical split gradient in portrait', () {
    final bg = chooseBackgroundFromRgba(
      _splitRgba(200, 300, [10, 10, 10], [255, 255, 255]),
      200,
      300,
      isLandscape: false,
    );
    expect(bg.gradientColors, isNotNull);
    expect(bg.gradientColors!.first.computeLuminance(), lessThan(0.2));
    expect(bg.gradientColors!.last, const Color(0xFFFFFFFF));
  });
}
