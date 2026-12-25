import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Resolved background style for a single manga page (solid colour or a
/// top-to-bottom split gradient), ported from Mihon's `ImageUtil.chooseBackground`.
class ReaderPageBackground {
  const ReaderPageBackground.solid(this.primaryColor) : gradientColors = null;

  ReaderPageBackground.gradient(List<Color> colors)
      : primaryColor = colors.first,
        gradientColors = colors;

  /// Dominant/top colour (also used for smooth transitions & text contrast).
  final Color primaryColor;

  /// Non-null when the page has a top/bottom contrast split (e.g. dark top
  /// bleed + white bottom margin).
  final List<Color>? gradientColors;

  bool get isDark => primaryColor.computeLuminance() < 0.5;

  bool get isBottomDark =>
      (gradientColors?.last ?? primaryColor).computeLuminance() < 0.5;

  BoxDecoration toDecoration() {
    if (gradientColors != null && gradientColors!.length >= 2) {
      return BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: gradientColors!,
        ),
      );
    }
    return BoxDecoration(color: primaryColor);
  }
}

/// Computes the automatic reader background from a decoded Flutter [ui.Image].
Future<ReaderPageBackground> computeAutoBackground(
  ui.Image image, {
  required bool isLandscape,
}) async {
  if (image.width < 50 || image.height < 50) {
    return const ReaderPageBackground.solid(Colors.white);
  }
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  if (data == null) {
    return const ReaderPageBackground.solid(Colors.white);
  }
  return chooseBackgroundFromRgba(
    data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    image.width,
    image.height,
    isLandscape: isLandscape,
  );
}

/// Pure-Dart port of Mihon's `ImageUtil.chooseBackground` algorithm operating
/// directly on raw RGBA8888 pixels.
ReaderPageBackground chooseBackgroundFromRgba(
  Uint8List rgba,
  int width,
  int height, {
  required bool isLandscape,
}) {
  const whiteColor = Color(0xFFFFFFFF);
  if (width < 50 || height < 50 || rgba.length < width * height * 4) {
    return const ReaderPageBackground.solid(whiteColor);
  }

  int pixelAt(int x, int y) {
    final cx = x.clamp(0, width - 1);
    final cy = y.clamp(0, height - 1);
    final p = (cy * width + cx) * 4;
    final r = rgba[p];
    final g = rgba[p + 1];
    final b = rgba[p + 2];
    final a = rgba[p + 3];
    return (a << 24) | (r << 16) | (g << 8) | b;
  }

  bool isDark(int argb) {
    final a = (argb >> 24) & 0xFF;
    final r = (argb >> 16) & 0xFF;
    final g = (argb >> 8) & 0xFF;
    final b = argb & 0xFF;
    return r < 40 && g < 40 && b < 40 && a > 200;
  }

  bool isWhite(int argb) {
    final r = (argb >> 16) & 0xFF;
    final g = (argb >> 8) & 0xFF;
    final b = argb & 0xFF;
    return r + g + b > 740;
  }

  bool isCloseTo(int a, int b) {
    final r1 = (a >> 16) & 0xFF, g1 = (a >> 8) & 0xFF, b1 = a & 0xFF;
    final r2 = (b >> 16) & 0xFF, g2 = (b >> 8) & 0xFF, b2 = b & 0xFF;
    return (r1 - r2).abs() < 30 &&
        (g1 - g2).abs() < 30 &&
        (b1 - b2).abs() < 30;
  }

  Color toOpaqueColor(int argb) => Color(0xFF000000 | (argb & 0x00FFFFFF));

  const top = 5;
  final bot = height - 5;
  final left = (width * 0.0275).toInt();
  final right = width - left;
  final midX = width ~/ 2;
  final midY = height ~/ 2;
  final offsetX = (width * 0.01).toInt();
  final leftOffsetX = left - offsetX;
  final rightOffsetX = right + offsetX;

  final topLeftPixel = pixelAt(left, top);
  final topRightPixel = pixelAt(right, top);
  final midLeftPixel = pixelAt(left, midY);
  final midRightPixel = pixelAt(right, midY);
  final topCenterPixel = pixelAt(midX, top);
  final botLeftPixel = pixelAt(left, bot);
  final bottomCenterPixel = pixelAt(midX, bot);
  final botRightPixel = pixelAt(right, bot);

  final topLeftIsDark = isDark(topLeftPixel);
  final topRightIsDark = isDark(topRightPixel);
  final midLeftIsDark = isDark(midLeftPixel);
  final midRightIsDark = isDark(midRightPixel);
  final topMidIsDark = isDark(topCenterPixel);
  final botLeftIsDark = isDark(botLeftPixel);
  final botRightIsDark = isDark(botRightPixel);

  var darkBG = (topLeftIsDark &&
          (botLeftIsDark ||
              botRightIsDark ||
              topRightIsDark ||
              midLeftIsDark ||
              topMidIsDark)) ||
      (topRightIsDark &&
          (botRightIsDark ||
              botLeftIsDark ||
              midRightIsDark ||
              topMidIsDark));

  // If all 6 top/bottom border pixels are non-white and close to each other
  // (e.g. a coloured cover or sepia/tinted page), use that exact border colour.
  final topAndBotPixels = [
    topLeftPixel,
    topCenterPixel,
    topRightPixel,
    botRightPixel,
    bottomCenterPixel,
    botLeftPixel,
  ];
  var allNotWhiteAndClose = true;
  for (var i = 0; i < topAndBotPixels.length; i++) {
    final cur = topAndBotPixels[i];
    final next = topAndBotPixels[(i + 1) % topAndBotPixels.length];
    if (isWhite(cur) || !isCloseTo(cur, next)) {
      allNotWhiteAndClose = false;
      break;
    }
  }
  if (allNotWhiteAndClose) {
    return ReaderPageBackground.solid(toOpaqueColor(topLeftPixel));
  }

  final cornerPixels = [
    topLeftPixel,
    topRightPixel,
    botLeftPixel,
    botRightPixel,
  ];
  final numberOfWhiteCorners = cornerPixels.where(isWhite).length;
  if (numberOfWhiteCorners > 2) {
    darkBG = false;
  }

  var blackColor = topLeftIsDark
      ? toOpaqueColor(topLeftPixel)
      : topRightIsDark
          ? toOpaqueColor(topRightPixel)
          : botLeftIsDark
              ? toOpaqueColor(botLeftPixel)
              : botRightIsDark
                  ? toOpaqueColor(botRightPixel)
                  : whiteColor;

  var overallWhitePixels = 0;
  var overallBlackPixels = 0;
  var topBlackStreak = 0;
  var topWhiteStreak = 0;
  var botBlackStreak = 0;
  var botWhiteStreak = 0;

  final stepY = (height ~/ 25).clamp(1, height);
  final xs = [left, right, leftOffsetX, rightOffsetX];
  for (final x in xs) {
    var whitePixelsStreak = 0;
    var whitePixels = 0;
    var blackPixelsStreak = 0;
    var blackPixels = 0;
    var blackStreak = false;
    var whiteStreak = false;
    final notOffset = x == left || x == right;

    var index = 0;
    for (var y = 0; y < height; y += stepY, index++) {
      final pixel = pixelAt(x, y);
      final pixelOff = pixelAt(x + (x < width ~/ 2 ? -offsetX : offsetX), y);
      if (isWhite(pixel)) {
        whitePixelsStreak++;
        whitePixels++;
        if (notOffset) overallWhitePixels++;
        if (whitePixelsStreak > 14) whiteStreak = true;
        if (whitePixelsStreak > 6 && whitePixelsStreak >= index - 1) {
          topWhiteStreak = whitePixelsStreak;
        }
      } else {
        whitePixelsStreak = 0;
        if (isDark(pixel) && isDark(pixelOff)) {
          blackPixels++;
          if (notOffset) overallBlackPixels++;
          blackPixelsStreak++;
          if (blackPixelsStreak >= 14) blackStreak = true;
          continue;
        }
      }
      if (blackPixelsStreak > 6 && blackPixelsStreak >= index - 1) {
        topBlackStreak = blackPixelsStreak;
      }
      blackPixelsStreak = 0;
    }

    if (blackPixelsStreak > 6) {
      botBlackStreak = blackPixelsStreak;
    } else if (whitePixelsStreak > 6) {
      botWhiteStreak = whitePixelsStreak;
    }

    if (blackPixels > 22) {
      if (x == right || x == rightOffsetX) {
        if (topRightIsDark) {
          blackColor = toOpaqueColor(topRightPixel);
        } else if (botRightIsDark) {
          blackColor = toOpaqueColor(botRightPixel);
        }
      }
      darkBG = true;
      overallWhitePixels = 0;
      break;
    } else if (blackStreak) {
      darkBG = true;
      if (x == right || x == rightOffsetX) {
        if (topRightIsDark) {
          blackColor = toOpaqueColor(topRightPixel);
        } else if (botRightIsDark) {
          blackColor = toOpaqueColor(botRightPixel);
        }
      }
      if (blackPixels > 18) {
        overallWhitePixels = 0;
        break;
      }
    } else if (whiteStreak || whitePixels > 22) {
      darkBG = false;
    }
  }

  final topIsBlackStreak = topBlackStreak > topWhiteStreak;
  final bottomIsBlackStreak = botBlackStreak > botWhiteStreak;
  if (overallWhitePixels > 9 && overallWhitePixels > overallBlackPixels) {
    darkBG = false;
  }
  if (topIsBlackStreak && bottomIsBlackStreak) {
    darkBG = true;
  }

  if (isLandscape) {
    return ReaderPageBackground.solid(darkBG ? blackColor : whiteColor);
  }

  final botCornersIsWhite = isWhite(botLeftPixel) && isWhite(botRightPixel);
  final topCornersIsWhite = isWhite(topLeftPixel) && isWhite(topRightPixel);
  final topCornersIsDark = topLeftIsDark && topRightIsDark;
  final botCornersIsDark = botLeftIsDark && botRightIsDark;
  final topOffsetCornersIsDark =
      isDark(pixelAt(leftOffsetX, top)) && isDark(pixelAt(rightOffsetX, top));
  final botOffsetCornersIsDark =
      isDark(pixelAt(leftOffsetX, bot)) && isDark(pixelAt(rightOffsetX, bot));

  if (darkBG && botCornersIsWhite) {
    return ReaderPageBackground.gradient(
        [blackColor, blackColor, whiteColor, whiteColor]);
  }
  if (darkBG && topCornersIsWhite) {
    return ReaderPageBackground.gradient(
        [whiteColor, whiteColor, blackColor, blackColor]);
  }
  if (darkBG) {
    return ReaderPageBackground.solid(blackColor);
  }
  if (topIsBlackStreak ||
      (topCornersIsDark &&
          topOffsetCornersIsDark &&
          (topMidIsDark || overallBlackPixels > 9))) {
    return ReaderPageBackground.gradient(
        [blackColor, blackColor, whiteColor, whiteColor]);
  }
  if (bottomIsBlackStreak ||
      (botCornersIsDark &&
          botOffsetCornersIsDark &&
          (isDark(bottomCenterPixel) || overallBlackPixels > 9))) {
    return ReaderPageBackground.gradient(
        [whiteColor, whiteColor, blackColor, blackColor]);
  }
  return const ReaderPageBackground.solid(whiteColor);
}
