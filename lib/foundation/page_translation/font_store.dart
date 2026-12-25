import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/app_dio.dart';

import 'ocr_types.dart';

/// Metadata for a built-in downloadable open-source CJK font preset.
class BuiltInFontPreset {
  const BuiltInFontPreset({
    required this.kind,
    required this.displayName,
    required this.fileName,
    required this.familyName,
    required this.approxSizeLabel,
    required this.urls,
  });

  final TextStyleKind kind;
  final String displayName;
  final String fileName;
  final String familyName;
  final String approxSizeLabel;

  /// China mainland mirrors first, followed by international GitHub fallback.
  final List<String> urls;
}

/// Metadata for a user-imported local `.ttf` / `.otf` font file.
class LocalFontEntry {
  const LocalFontEntry({
    required this.fileName,
    required this.filePath,
    required this.familyName,
    required this.sizeBytes,
  });

  final String fileName;
  final String filePath;
  final String familyName;
  final int sizeBytes;
}

/// Manages downloadable open-source CJK fonts (matched to [TextStyleKind]) and
/// user-imported local `.ttf` / `.otf` fonts, registering them dynamically via
/// Flutter's [FontLoader].
///
/// Downloads never block translation: if a font is missing and auto-download is
/// enabled, it downloads in the background while the current page renders with
/// the system fallback font.
class FontStore {
  FontStore._();

  static final FontStore instance = FontStore._();

  static const List<BuiltInFontPreset> builtInPresets = [
    BuiltInFontPreset(
      kind: TextStyleKind.sans,
      displayName: '思源黑体 Medium（常规对白）',
      fileName: 'builtin_sans.otf',
      familyName: 'PicaTransSans',
      approxSizeLabel: '约 8.5 MB',
      urls: [
        'https://cdn.jsdelivr.net/gh/adobe-fonts/source-han-sans@release/OTF/SimplifiedChinese/SourceHanSansSC-Medium.otf',
        'https://gh-proxy.com/https://github.com/adobe-fonts/source-han-sans/raw/release/OTF/SimplifiedChinese/SourceHanSansSC-Medium.otf',
        'https://github.com/adobe-fonts/source-han-sans/raw/release/OTF/SimplifiedChinese/SourceHanSansSC-Medium.otf',
      ],
    ),
    BuiltInFontPreset(
      kind: TextStyleKind.bold,
      displayName: '思源黑体 Heavy（喊叫/强调）',
      fileName: 'builtin_bold.otf',
      familyName: 'PicaTransBold',
      approxSizeLabel: '约 9.0 MB',
      urls: [
        'https://cdn.jsdelivr.net/gh/adobe-fonts/source-han-sans@release/OTF/SimplifiedChinese/SourceHanSansSC-Heavy.otf',
        'https://gh-proxy.com/https://github.com/adobe-fonts/source-han-sans/raw/release/OTF/SimplifiedChinese/SourceHanSansSC-Heavy.otf',
        'https://github.com/adobe-fonts/source-han-sans/raw/release/OTF/SimplifiedChinese/SourceHanSansSC-Heavy.otf',
      ],
    ),
    BuiltInFontPreset(
      kind: TextStyleKind.serif,
      displayName: '思源宋体 SemiBold（旁白/独白）',
      fileName: 'builtin_serif.otf',
      familyName: 'PicaTransSerif',
      approxSizeLabel: '约 11.0 MB',
      urls: [
        'https://cdn.jsdelivr.net/gh/adobe-fonts/source-han-serif@release/OTF/SimplifiedChinese/SourceHanSerifSC-SemiBold.otf',
        'https://gh-proxy.com/https://github.com/adobe-fonts/source-han-serif/raw/release/OTF/SimplifiedChinese/SourceHanSerifSC-SemiBold.otf',
        'https://github.com/adobe-fonts/source-han-serif/raw/release/OTF/SimplifiedChinese/SourceHanSerifSC-SemiBold.otf',
      ],
    ),
  ];

  static BuiltInFontPreset presetFor(TextStyleKind kind) =>
      builtInPresets.firstWhere((p) => p.kind == kind);

  final Set<String> _loadedFamilies = {};
  final Map<TextStyleKind, Future<String?>> _inFlight = {};

  Directory? _rootDir() {
    try {
      final base = App.dataPath;
      if (base.isEmpty) return null;
      return Directory('$base/translation_fonts');
    } catch (_) {
      return null;
    }
  }

  Directory? _customDir() {
    final root = _rootDir();
    if (root == null) return null;
    return Directory('${root.path}/custom');
  }

  File? _builtInFile(TextStyleKind kind) {
    final root = _rootDir();
    if (root == null) return null;
    return File('${root.path}/${presetFor(kind).fileName}');
  }

  bool isBuiltInDownloaded(TextStyleKind kind) {
    final file = _builtInFile(kind);
    return file != null && file.existsSync() && file.lengthSync() > 100 * 1024;
  }

  bool isDownloading(TextStyleKind kind) => _inFlight.containsKey(kind);

  int? builtInFileSize(TextStyleKind kind) {
    final file = _builtInFile(kind);
    if (file == null || !file.existsSync()) return null;
    return file.lengthSync();
  }

  static String customFamilyName(String fileName) => 'PicaTransCustom_$fileName';

  List<LocalFontEntry> listLocalFonts() {
    final dir = _customDir();
    if (dir == null || !dir.existsSync()) return const [];
    final entries = <LocalFontEntry>[];
    for (final entity in dir.listSync()) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      final lower = name.toLowerCase();
      if (!lower.endsWith('.ttf') && !lower.endsWith('.otf')) continue;
      entries.add(LocalFontEntry(
        fileName: name,
        filePath: entity.path,
        familyName: customFamilyName(name),
        sizeBytes: entity.lengthSync(),
      ));
    }
    entries.sort((a, b) => a.fileName.compareTo(b.fileName));
    return entries;
  }

  Future<bool> _ensureLoadedFromFile(String familyName, File file) async {
    if (_loadedFamilies.contains(familyName)) return true;
    if (!file.existsSync()) return false;
    try {
      final bytes = await file.readAsBytes();
      if (bytes.length < 1024) return false;
      final loader = FontLoader(familyName)
        ..addFont(Future.value(ByteData.sublistView(bytes)));
      await loader.load();
      _loadedFamilies.add(familyName);
      return true;
    } catch (e) {
      Log.warning('Translation', 'Failed to load font $familyName: $e');
      return false;
    }
  }

  /// Prepares available fonts for [kinds], returning a map of `TextStyleKind`
  /// to loaded Flutter `fontFamily` names (null means use system default).
  ///
  /// When [autoDownload] is true and a built-in font is not yet present on
  /// disk, this triggers a background download without blocking the caller.
  Future<Map<TextStyleKind, String?>> prepareForStyles(
    Iterable<TextStyleKind> kinds, {
    required bool autoDownload,
    Map<TextStyleKind, String?> customAssignments = const {},
  }) async {
    final result = <TextStyleKind, String?>{};
    for (final kind in kinds) {
      // 1. Check user-assigned local font first.
      final customFileName = customAssignments[kind];
      if (customFileName != null && customFileName.isNotEmpty) {
        final dir = _customDir();
        if (dir != null) {
          final file = File('${dir.path}/$customFileName');
          final family = customFamilyName(customFileName);
          if (await _ensureLoadedFromFile(family, file)) {
            result[kind] = family;
            continue;
          }
        }
      }

      // 2. Check downloaded built-in font.
      final preset = presetFor(kind);
      final file = _builtInFile(kind);
      if (file != null && isBuiltInDownloaded(kind)) {
        if (await _ensureLoadedFromFile(preset.familyName, file)) {
          result[kind] = preset.familyName;
          continue;
        }
      }

      // 3. Kick off non-blocking background download if enabled.
      if (autoDownload) {
        downloadBuiltIn(kind).ignore();
      }
      result[kind] = null;
    }
    return result;
  }

  /// Downloads the built-in font for [kind] using China mainland mirrors first
  /// and falling back to GitHub. Returns `null` on success or an error message.
  Future<String?> downloadBuiltIn(
    TextStyleKind kind, {
    void Function(int received, int total)? onProgress,
  }) {
    final existing = _inFlight[kind];
    if (existing != null) return existing;
    final future = _doDownloadBuiltIn(kind, onProgress: onProgress);
    _inFlight[kind] = future;
    future.whenComplete(() => _inFlight.remove(kind));
    return future;
  }

  Future<String?> _doDownloadBuiltIn(
    TextStyleKind kind, {
    void Function(int received, int total)? onProgress,
  }) async {
    final preset = presetFor(kind);
    final target = _builtInFile(kind);
    if (target == null) return '应用数据目录不可用';
    if (!target.parent.existsSync()) {
      target.parent.createSync(recursive: true);
    }
    final tmp = File('${target.path}.tmp');
    final dio = logDio(BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(minutes: 3),
      followRedirects: true,
    ));

    String? lastError;
    for (final url in preset.urls) {
      try {
        if (tmp.existsSync()) tmp.deleteSync();
        await dio.download(
          url,
          tmp.path,
          onReceiveProgress: onProgress,
        );
        if (tmp.existsSync() && tmp.lengthSync() > 100 * 1024) {
          if (target.existsSync()) target.deleteSync();
          await tmp.rename(target.path);
          await _ensureLoadedFromFile(preset.familyName, target);
          Log.info('Translation', 'Downloaded font ${preset.displayName} from $url');
          return null;
        }
        lastError = '下载的文件不完整';
      } catch (e) {
        lastError = e.toString();
      } finally {
        if (tmp.existsSync()) {
          try {
            tmp.deleteSync();
          } catch (_) {}
        }
      }
    }
    Log.warning('Translation', 'Failed to download font ${preset.displayName}: $lastError');
    return lastError ?? '所有字体镜像均下载失败';
  }

  Future<void> deleteBuiltIn(TextStyleKind kind) async {
    final file = _builtInFile(kind);
    if (file != null && file.existsSync()) {
      await file.delete();
    }
    _loadedFamilies.remove(presetFor(kind).familyName);
  }

  /// Copies a local `.ttf` or `.otf` font file into app storage and loads it.
  Future<LocalFontEntry> importLocalFont(String sourcePath) async {
    final src = File(sourcePath);
    if (!src.existsSync()) {
      throw Exception('找不到选中的字体文件');
    }
    final rawName = src.uri.pathSegments.last;
    final lower = rawName.toLowerCase();
    if (!lower.endsWith('.ttf') && !lower.endsWith('.otf')) {
      throw Exception('仅支持 .ttf 或 .otf 字体文件');
    }
    final dir = _customDir();
    if (dir == null) throw Exception('应用数据目录不可用');
    if (!dir.existsSync()) dir.createSync(recursive: true);

    final dest = File('${dir.path}/$rawName');
    await src.copy(dest.path);
    final family = customFamilyName(rawName);
    _loadedFamilies.remove(family);
    final ok = await _ensureLoadedFromFile(family, dest);
    if (!ok) {
      await dest.delete();
      throw Exception('字体文件无法解析，请确认是有效的 TTF/OTF 字体');
    }
    return LocalFontEntry(
      fileName: rawName,
      filePath: dest.path,
      familyName: family,
      sizeBytes: dest.lengthSync(),
    );
  }

  Future<void> deleteLocalFont(String fileName) async {
    final dir = _customDir();
    if (dir == null) return;
    final file = File('${dir.path}/$fileName');
    if (file.existsSync()) {
      await file.delete();
    }
    _loadedFamilies.remove(customFamilyName(fileName));
  }
}
