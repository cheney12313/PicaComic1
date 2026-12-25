import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/foundation/log.dart';

import 'font_store.dart';
import 'model_store.dart';
import 'ocr_engine.dart';
import 'ocr_types.dart';
import 'ort.dart';
import 'page_renderer.dart';
import 'translation_settings.dart';
import 'translation_store.dart';
import 'translator.dart';

/// What happened to a page that was asked to be translated.
enum PageTranslationState {
  working,

  /// The translated page is shown.
  done,

  /// Nothing to translate: no text, or it is already in the target language.
  noText,

  /// The original is shown; [PageTranslationStatus.message] says why.
  failed,
}

/// Fine-grained pipeline stage while a page is being translated.
enum PageTranslationStage {
  checkingCache('读取缓存中...'),
  decoding('解码图片中...'),
  ocr('识别文字中...'),
  translating('AI 翻译中...'),
  rendering('嵌字合成中...'),
  done('翻译完成'),
  noText('无需翻译'),
  failed('翻译失败');

  const PageTranslationStage(this.label);

  final String label;
}

class PageTranslationStatus {
  const PageTranslationStatus(
    this.state, [
    this.message,
    this.stage,
    this.progress,
    this.detail,
  ]);

  final PageTranslationState state;
  final String? message;
  final PageTranslationStage? stage;

  /// Stage progress in `0.0..1.0` while [state] is [PageTranslationState.working].
  final double? progress;

  /// Optional extra context such as `(12 块)`.
  final String? detail;

  String get stageLabel {
    if (stage == null) return '翻译处理中...';
    if (detail != null && detail!.isNotEmpty) {
      return '${stage!.label} $detail';
    }
    return stage!.label;
  }
}

/// Why page translation cannot run at all right now.
enum TranslationProblem {
  /// No model runtime on this platform.
  unsupported,
  modelsMissing,
  noProvider,
}

/// Text read by OCR is in this script. Used to skip text that is already in
/// the target language.
enum TextScript { chinese, japanese, korean, latin, other }

/// The script [text] is written in: kana makes it Japanese even among kanji,
/// Hangul makes it Korean, Han characters alone are Chinese.
TextScript scriptOf(String text) {
  var han = 0, kana = 0, hangul = 0, latin = 0;
  for (var rune in text.runes) {
    if ((rune >= 0x3040 && rune <= 0x30FF) || (rune >= 0x31F0 && rune <= 0x31FF)) {
      kana++;
    } else if ((rune >= 0xAC00 && rune <= 0xD7AF) ||
        (rune >= 0x3130 && rune <= 0x318F)) {
      hangul++;
    } else if ((rune >= 0x4E00 && rune <= 0x9FFF) ||
        (rune >= 0x3400 && rune <= 0x4DBF)) {
      han++;
    } else if ((rune >= 0x41 && rune <= 0x5A) || (rune >= 0x61 && rune <= 0x7A)) {
      latin++;
    }
  }
  if (kana > 0) return TextScript.japanese;
  if (hangul > 0) return TextScript.korean;
  if (han > 0) return TextScript.chinese;
  if (latin > 0) return TextScript.latin;
  return TextScript.other;
}

/// Whether [text] is already in [target] as far as its script tells. Latin
/// text counts as English only; other Latin-script languages are translated.
///
/// [sourceIsJapanese] covers the lines that are all kanji (「大丈夫」「無題」):
/// on a page written in Japanese they are Japanese too, and must be
/// translated rather than taken for Chinese.
bool alreadyIn(String text, TargetLanguage target,
    {bool sourceIsJapanese = false}) {
  var script = scriptOf(text);
  if (sourceIsJapanese && script == TextScript.chinese) return false;
  return switch (target.code) {
    'zh' || 'zh-TW' => script == TextScript.chinese,
    'ja' => script == TextScript.japanese,
    'ko' => script == TextScript.korean,
    _ => false,
  };
}

/// Whether a page's recognized lines are written in Japanese: kana is the
/// one thing Chinese and Korean do not use, so a single run of it decides.
bool looksJapanese(Iterable<String> lines) =>
    lines.any((line) => scriptOf(line) == TextScript.japanese);

/// Translates reader pages: OCR on the device, the text through the chosen
/// service, the result drawn over the page. Results are kept, so a page is
/// recognized and translated once per target language.
class PageTranslationService extends ChangeNotifier {
  PageTranslationService({
    required this.settings,
    required this.models,
    required this.store,
    this.readText = _readWithWorker,
  });

  static PageTranslationService? _instance;

  static PageTranslationService get instance =>
      _instance ??= PageTranslationService(
        settings: TranslationSettings.instance,
        models: ModelStore.instance,
        store: TranslationStore('${App.dataPath}/page_translation.db'),
      );

  @visibleForTesting
  static set instance(PageTranslationService value) => _instance = value;

  final TranslationSettings settings;
  final ModelStore models;
  final TranslationStore store;

  /// Reads the text blocks of a decoded page. Replaced in tests, where no
  /// model runtime is available.
  final Future<List<OcrBlock>> Function(DecodedPage page, OcrModelPaths paths)
      readText;

  static Future<List<OcrBlock>> _readWithWorker(
          DecodedPage page, OcrModelPaths paths) =>
      OcrWorker.instance.read(page.rgba, paths);

  /// Rendered pages are a cache of what [store] holds.
  static const _renderedLifetime = 30 * 24 * 60 * 60 * 1000;

  final _statuses = <String, PageTranslationStatus>{};
  final _running = <String, Future<Uint8List>>{};
  final _translating = <String, Future<StoredPage>>{};
  final _japaneseChapters = <String>{};

  static String _chapterKeyOf(String pageKey) {
    final at = pageKey.lastIndexOf('@');
    if (at > 0) return pageKey.substring(0, at);
    final slash = pageKey.lastIndexOf('/');
    if (slash > 0) return pageKey.substring(0, slash);
    return pageKey;
  }

  static bool? _supported;

  /// Whether a model runtime can be loaded on this device.
  static bool get isSupported => _supported ??= OrtRuntime.isAvailable;

  /// Tests have no runtime and supply the recognized text themselves.
  @visibleForTesting
  static set isSupported(bool value) => _supported = value;

  /// What has to be set up before pages can be translated, if anything.
  TranslationProblem? get problem {
    if (!isSupported) return TranslationProblem.unsupported;
    if (!models.isInstalled) return TranslationProblem.modelsMissing;
    var provider = settings.activeProvider;
    if (provider == null || !provider.isUsable) {
      return TranslationProblem.noProvider;
    }
    return null;
  }

  /// Version of the rendered-image format. Bumping this invalidates cached
  /// rendered PNGs so pages are redrawn with the new lettering without running
  /// OCR or translation requests again.
  static const renderVersion = 5;

  /// Key of a page's saved translation in [store]. It takes the target
  /// language, the service and the prompt into account: another of any of them
  /// is another translation, so changing the prompt or the model does not keep
  /// showing text written by the old one.
  String keyFor(String pageKey) {
    var provider = settings.activeProvider;
    var recipe = [
      settings.target.code,
      provider == null
          ? '-'
          : '${provider.kind.token}:${provider.model}:${_hostOf(provider.url)}',
      _stableHash(settings.prompt).toRadixString(16),
    ].join('@');
    return 'pageTranslation@2@$recipe@$pageKey';
  }

  /// Host of a service address, so that a path change alone keeps the cache.
  static String _hostOf(String url) {
    var uri = Uri.tryParse(url.trim());
    if (uri == null || uri.host.isEmpty) return url.trim();
    return uri.host;
  }

  /// FNV-1a: stable across runs and Dart versions, unlike String.hashCode.
  static int _stableHash(String value) {
    var hash = 0x811c9dc5;
    for (var unit in value.codeUnits) {
      hash = ((hash ^ unit) * 0x01000193) & 0x7fffffff;
    }
    return hash;
  }

  /// Key of the rendered page in [CacheManager] and the reader's image cache.
  /// Includes [renderVersion], rendering settings and translation recipe so
  /// old or differently configured renders are rebuilt cleanly.
  String renderKeyFor(String pageKey) => _renderKey(
        pageKey,
        mode: settings.letteringMode,
        orientation: settings.orientation,
      );

  String _renderKey(
    String pageKey, {
    required TranslationLetteringMode mode,
    required TranslationOrientation orientation,
  }) =>
      'pageTranslationRender@$renderVersion@${mode.token}@${orientation.token}@${keyFor(pageKey)}';

  PageTranslationStatus? statusOf(String pageKey) => _statuses[keyFor(pageKey)];

  /// Pages of the current reading session that failed, by page key.
  bool get hasFailures => _statuses.values
      .any((status) => status.state == PageTranslationState.failed);

  void _setStatus(String key, PageTranslationStatus status) {
    _statuses[key] = status;
    notifyListeners();
  }

  /// Forgets the statuses of a finished reading session.
  void clearStatuses() {
    _statuses.clear();
  }

  /// Passes [source] through and replaces its final image with the translated
  /// page. A page that cannot be translated is shown as it is.
  Stream<DownloadProgress> wrap(
      Stream<DownloadProgress> source, String pageKey) async* {
    DownloadProgress? last;
    await for (var progress in source) {
      if (progress.finished) {
        last = progress;
      } else {
        yield progress;
      }
    }
    if (last == null) return;
    var original = last.data ?? await last.getFile().readAsBytes();
    // The image is here; what remains is the translation.
    yield DownloadProgress(
        original.length, original.length + 1, last.url, last.savePath);
    Uint8List shown;
    try {
      shown = await translate(original, pageKey);
    } catch (e, s) {
      Log.error('Page Translation', '$e\n$s');
      _setStatus(keyFor(pageKey),
          PageTranslationStatus(PageTranslationState.failed, _messageOf(e)));
      shown = original;
    }
    yield DownloadProgress(
        shown.length, shown.length, last.url, last.savePath, shown, last.ext);
  }

  /// Starts the failure message of a page whose service turned down the API
  /// key (401/403). Every other page would fail the same way, so background
  /// translation stops at once.
  static const keyRejected = 'Key rejected: ';

  static String _messageOf(Object e) => e is TranslationException
      ? e.failure == TranslationFailure.unauthorized
          ? '$keyRejected${e.message}'
          : e.message
      : '$e';

  static bool isKeyRejected(String? message) =>
      message?.startsWith(keyRejected) ?? false;

  /// [message] as shown to the user, without the marker above.
  static String? shownReason(String? message) =>
      isKeyRejected(message) ? message!.substring(keyRejected.length) : message;

  /// Loads a page from [source] and translates it without showing it, so it
  /// is ready when the reader gets there. Returns null when the page is done
  /// or has nothing to translate, otherwise why it failed.
  Future<String?> translateInBackground(
      Stream<DownloadProgress> source, String pageKey) async {
    // Already drawn for the current render settings: nothing to load or pay for.
    if (!_redo.contains(keyFor(pageKey)) &&
        await CacheManager().findCache(renderKeyFor(pageKey)) != null) {
      return null;
    }
    try {
      await for (var _ in wrap(source, pageKey)) {}
    } catch (e) {
      // The image itself could not be loaded.
      return '$e';
    }
    var status = statusOf(pageKey);
    return switch (status?.state) {
      PageTranslationState.done || PageTranslationState.noText => null,
      PageTranslationState.failed => status!.message ?? '',
      _ => 'The image did not finish loading',
    };
  }

  /// The translated version of the page image [original], or [original]
  /// itself when there is nothing to translate.
  Future<Uint8List> translate(Uint8List original, String pageKey) {
    var mode = settings.letteringMode;
    var orientation = settings.orientation;
    var targetCode = settings.target.code;
    var storeKey = keyFor(pageKey);
    var renderKey = _renderKey(pageKey, mode: mode, orientation: orientation);
    var running = _running[renderKey];
    if (running != null) return running;
    late final Future<Uint8List> started;
    started = _translate(
      original,
      pageKey,
      storeKey,
      renderKey,
      mode: mode,
      orientation: orientation,
      targetCode: targetCode,
    ).whenComplete(() {
      // [redo] may have made room for a newer one.
      if (identical(_running[renderKey], started)) _running.remove(renderKey);
    });
    return _running[renderKey] = started;
  }

  Future<Uint8List> _translate(
    Uint8List original,
    String pageKey,
    String storeKey,
    String renderKey, {
    required TranslationLetteringMode mode,
    required TranslationOrientation orientation,
    required String targetCode,
  }) async {
    var redo = _redo.contains(storeKey);
    var round = _rounds[storeKey];
    _setStatus(
      storeKey,
      const PageTranslationStatus(
        PageTranslationState.working,
        null,
        PageTranslationStage.checkingCache,
        0.08,
      ),
    );
    var rendered = redo ? null : await CacheManager().findCache(renderKey);
    if (rendered != null) {
      _setStatus(
        storeKey,
        const PageTranslationStatus(
          PageTranslationState.done,
          null,
          PageTranslationStage.done,
          1.0,
        ),
      );
      return File(rendered).readAsBytes();
    }
    _setStatus(
      storeKey,
      const PageTranslationStatus(
        PageTranslationState.working,
        null,
        PageTranslationStage.decoding,
        0.16,
      ),
    );

    var page = await decodePage(original);
    var ocrMs = 0;
    var translateMs = 0;
    var lineCount = 0;
    var blockCount = 0;
    try {
      var stored = store.get(storeKey);
      String? failure;
      if (stored == null || redo) {
        try {
          // Shared by renders with different settings: one page is paid for
          // once.
          stored = await (_translating[storeKey] ??= () async {
            try {
              var result = await _recognizeAndTranslate(
                page,
                pageKey: pageKey,
                storeKey: storeKey,
                onMetrics: (o, t, l, b) {
                  ocrMs = o;
                  translateMs = t;
                  lineCount = l;
                  blockCount = b;
                },
              );
              store.put(storeKey, result);
              _redo.remove(storeKey);
              return result;
            } finally {
              _translating.remove(storeKey);
            }
          }());
        } catch (e, s) {
          if (stored == null) rethrow;
          // The translation it already had is better than none.
          Log.error('Page Translation', '$e\n$s');
          failure = _messageOf(e);
        }
      }
      var failed = failure == null
          ? null
          : PageTranslationStatus(
              PageTranslationState.failed,
              failure,
              PageTranslationStage.failed,
            );
      if (stored.blocks.isEmpty) {
        _setStatus(
          storeKey,
          failed ??
              const PageTranslationStatus(
                PageTranslationState.noText,
                null,
                PageTranslationStage.noText,
                1.0,
              ),
        );
        return original;
      }

      _setStatus(
        storeKey,
        const PageTranslationStatus(
          PageTranslationState.working,
          null,
          PageTranslationStage.rendering,
          0.88,
        ),
      );
      Map<TextStyleKind, String?>? styleFonts;
      try {
        styleFonts = await FontStore.instance.prepareForStyles(
          TextStyleKind.values,
          autoDownload: settings.autoDownloadFonts,
          customAssignments: settings.customFonts,
        );
      } catch (_) {
        styleFonts = null;
      }

      var renderTiming = RenderTiming();
      var bytes = await renderTranslatedPage(
        page.image,
        _scaled(stored, page.image.width, page.image.height),
        rgba: page.rgba,
        mode: mode,
        orientation: orientation,
        targetLanguageCode: targetCode,
        styleFontFamilies: styleFonts,
        timing: renderTiming,
      );
      Log.info(
        'Perf/Translation',
        'ocr ${ocrMs}ms, translate ${translateMs}ms, '
            'erase ${renderTiming.eraseMs}ms, '
            'layout ${renderTiming.layoutMs}ms, '
            'encode ${renderTiming.encodeMs}ms '
            '($lineCount lines, ${blockCount == 0 ? stored.blocks.length : blockCount} blocks, '
            '${settings.activeProvider?.model ?? '-'})',
      );
      if (failed != null) {
        _setStatus(storeKey, failed);
        return bytes;
      }
      // Asked to be done again meanwhile: this drawing is out of date.
      if (_rounds[storeKey] != round) return bytes;
      await CacheManager().writeCache(renderKey, bytes, _renderedLifetime);
      _setStatus(
        storeKey,
        const PageTranslationStatus(
          PageTranslationState.done,
          null,
          PageTranslationStage.done,
          1.0,
        ),
      );
      return bytes;
    } finally {
      page.dispose();
    }
  }

  Future<StoredPage> _recognizeAndTranslate(
    DecodedPage page, {
    required String pageKey,
    required String storeKey,
    void Function(int ocrMs, int translateMs, int lines, int blocks)? onMetrics,
  }) async {
    var problem = this.problem;
    if (problem != null) {
      throw TranslationException(TranslationFailure.other, problem.name);
    }
    var width = page.image.width, height = page.image.height;
    var target = settings.target;
    _setStatus(
      storeKey,
      const PageTranslationStatus(
        PageTranslationState.working,
        null,
        PageTranslationStage.ocr,
        0.35,
      ),
    );
    var watch = Stopwatch()..start();
    var recognized = await readText(page, models.paths);
    var ocrMs = watch.elapsedMilliseconds;
    // 整页或同章之前页出现过假名，即判定为日文漫画：纯汉字或仅残余 1~2 个汉字的
    // 句子（「大丈夫」「無題」等）也要送翻，不能误判为中文跳过。
    var chapterKey = _chapterKeyOf(pageKey);
    var pageHasKana = looksJapanese(recognized.map((block) => block.text));
    if (pageHasKana) {
      _japaneseChapters.add(chapterKey);
    }
    var sourceIsJapanese = pageHasKana || _japaneseChapters.contains(chapterKey);
    var blocks = [
      for (var block in recognized)
        if (!alreadyIn(block.text, target, sourceIsJapanese: sourceIsJapanese))
          block,
    ];
    if (blocks.isEmpty) {
      onMetrics?.call(ocrMs, 0, 0, 0);
      return StoredPage(width, height, const []);
    }

    // 同一页里重复出现的台词（拟声词、同一句话）只发一次：省 token，
    // 也免得模型把两条相同的内容合并成一条、导致返回条数对不上。
    var unique = <String>[];
    var slotOf = <String, int>{};
    var slots = <int>[];
    for (var block in blocks) {
      var slot = slotOf[block.text];
      if (slot == null) {
        slot = unique.length;
        slotOf[block.text] = slot;
        unique.add(block.text);
      }
      slots.add(slot);
    }

    _setStatus(
      storeKey,
      PageTranslationStatus(
        PageTranslationState.working,
        null,
        PageTranslationStage.translating,
        0.65,
        '(${blocks.length} 块)',
      ),
    );
    watch.reset();
    var translations = await _translateLines(unique, target);
    var translateMs = watch.elapsedMilliseconds;
    onMetrics?.call(ocrMs, translateMs, unique.length, blocks.length);
    return StoredPage(width, height, [
      for (var i = 0; i < blocks.length; i++)
        // A model may hand a line back unchanged; that needs no plate.
        if (translations[slots[i]].isNotEmpty &&
            translations[slots[i]] != blocks[i].text)
          TranslatedBlock(
            rect: blocks[i].rect,
            lineRects: blocks[i].lineRects,
            original: blocks[i].text,
            translation: translations[slots[i]],
            vertical: blocks[i].vertical,
            background: blocks[i].background,
            foreground: blocks[i].foreground,
            bubble: blocks[i].bubble,
          ),
    ]);
  }

  /// [stored]'s blocks in the coordinates of a [width] x [height] page, in
  /// case the page was decoded at another size than when it was recognized.
  @visibleForTesting
  static List<TranslatedBlock> scaled(
          StoredPage stored, int width, int height) =>
      _scaled(stored, width, height);

  static List<TranslatedBlock> _scaled(StoredPage stored, int width, int height) {
    if (stored.width == width && stored.height == height) return stored.blocks;
    var sx = width / stored.width, sy = height / stored.height;
    PixelRect scale(PixelRect rect) => rect.scaled(sx, sy);
    return [
      for (var block in stored.blocks)
        TranslatedBlock(
          rect: scale(block.rect),
          lineRects: [for (var line in block.lineRects) scale(line)],
          original: block.original,
          translation: block.translation,
          vertical: block.vertical,
          background: block.background,
          foreground: block.foreground,
          bubble: block.bubble != null ? scale(block.bubble!) : null,
        ),
    ];
  }

  // At most two translation requests at a time, so flipping quickly through
  // a chapter does not trip a service's rate limit.
  var _active = 0;
  final _waiting = <Completer<void>>[];

  /// Translates the lines of one page. A long page goes out as two halves at
  /// once: a model's answer time grows with the tokens it has to write, so two
  /// half-page requests come back in about half the time.
  Future<List<String>> _translateLines(
      List<String> lines, TargetLanguage target) {
    var translator = Translator(
      settings.activeProvider!,
      systemPrompt: settings.prompt,
      thinkingLevel: settings.thinkingLevel.token,
    );
    const splitAbove = 10;
    if (lines.length <= splitAbove) {
      return _limit(() => translator.translate(lines, target));
    }
    var middle = (lines.length + 1) ~/ 2;
    return Future.wait([
      _limit(() => translator.translate(lines.sublist(0, middle), target)),
      _limit(() => translator.translate(lines.sublist(middle), target)),
    ]).then((results) => [for (var result in results) ...result]).catchError(
        (error) {
      // 某一半没对上条数就整页重来一次，别把一页拆成"翻译失败"
      if (error is TranslationException) {
        return _limit(() => translator.translate(lines, target));
      }
      throw error;
    });
  }

  Future<T> _limit<T>(Future<T> Function() request) async {
    while (_active >= 2) {
      var turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    }
    _active++;
    try {
      return await request();
    } finally {
      _active--;
      if (_waiting.isNotEmpty) _waiting.removeAt(0).complete();
    }
  }

  /// Pages to recognize and translate again although [store] has them, by
  /// their keys there. Not kept across restarts: whatever was not done again
  /// by then goes on showing the translation it has.
  final _redo = <String>{};

  /// How often each page was asked to be done again.
  final _rounds = <String, int>{};

  /// Has pages recognized and translated again the next time they are shown
  /// or translated in the background. The translation a page has is replaced
  /// only once the new one is there, so a failure loses nothing.
  Future<void> redo(Iterable<String> pageKeys) async {
    var drawn = <String>[];
    for (var pageKey in pageKeys) {
      var storeKey = keyFor(pageKey);
      _redo.add(storeKey);
      _rounds[storeKey] = (_rounds[storeKey] ?? 0) + 1;
      _statuses.remove(storeKey);
      drawn.add(storeKey);
      for (var mode in TranslationLetteringMode.values) {
        for (var orientation in TranslationOrientation.values) {
          var key = _renderKey(pageKey, mode: mode, orientation: orientation);
          _running.remove(key);
          drawn.add(key);
        }
      }
    }
    for (var key in drawn) {
      await CacheManager().delete(key);
    }
    notifyListeners();
  }

  /// Gives up [redo] for the pages whose keys start with [prefix] that were
  /// not done yet: they keep the translation they have.
  void stopRedo(String prefix) {
    var start = keyFor(prefix);
    _redo.removeWhere((key) => key.startsWith(start));
  }

  /// Drops every stored translation. Rendered pages still in the image cache
  /// expire on their own.
  void clearAll() {
    store.clear();
    _redo.clear();
    _statuses.clear();
    _japaneseChapters.clear();
    notifyListeners();
  }
}
