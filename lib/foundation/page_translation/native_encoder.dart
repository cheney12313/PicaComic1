import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

const _channel = MethodChannel('pica_comic/imageEncode');

/// Encodes RGBA pixels as JPEG through the platform encoder, or returns null
/// when that is not possible (other platforms, channel failure).
///
/// Skia's PNG encoding of a detailed page takes 300 ms and more on a phone,
/// which is the bulk of the time between a finished translation and the page
/// being shown; the system JPEG encoder does the same picture in tens of
/// milliseconds. The result is only used for the rendered page cache, so the
/// small quality loss of JPEG is not visible at reading size.
Future<Uint8List?> encodeJpegNative(
  Uint8List rgba,
  int width,
  int height, {
  int quality = 98,
}) async {
  if (!Platform.isAndroid) return null;
  // A 12 MP page would hold 48 MB in the bitmap; leave those to PNG rather
  // than risk running out of memory.
  if (width * height > 12 * 1000 * 1000) return null;
  try {
    return await _channel.invokeMethod<Uint8List>('encodeJpeg', {
      'rgba': rgba,
      'width': width,
      'height': height,
      'quality': quality,
    });
  } catch (_) {
    return null;
  }
}
