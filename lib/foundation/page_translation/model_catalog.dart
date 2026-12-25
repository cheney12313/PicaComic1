import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/app_dio.dart';

import 'translator.dart';

/// How suitable a model returned by a provider's `/models` endpoint is for
/// comic dialogue translation.
enum ModelTier {
  /// Fast, low-cost (or free-tier friendly), and strong at dialogue translation.
  recommended('推荐'),

  /// Stronger quality, typically slower or higher cost per page.
  quality('优质'),

  /// General chat model without a specific translation profile.
  balanced(''),

  /// Thinking/reasoning model: slower and burns extra output tokens.
  reasoning('偏慢'),

  /// Non-text or specialized model (embedding, image, audio, video, etc.).
  unsuitable('不适合'),

  /// Verified uncallable via probe (e.g. HTTP 404 / deprecated / no access).
  unavailable('不可用');

  const ModelTier(this.label);

  final String label;

  static ModelTier fromToken(Object? token) => switch (token) {
        'recommended' => ModelTier.recommended,
        'quality' => ModelTier.quality,
        'balanced' => ModelTier.balanced,
        'reasoning' => ModelTier.reasoning,
        'unsuitable' => ModelTier.unsuitable,
        'unavailable' => ModelTier.unavailable,
        _ => ModelTier.balanced,
      };
}

class ModelRecommendation {
  const ModelRecommendation({
    required this.id,
    required this.tier,
    required this.score,
    this.note,
  });

  final String id;
  final ModelTier tier;
  final int score;

  /// Concise note covering 速度 / 效果 / 费用 / 用量限制.
  final String? note;
}

class CatalogRule {
  CatalogRule({
    required this.pattern,
    required this.tier,
    required this.score,
    required this.note,
  }) : regex = RegExp(pattern, caseSensitive: false);

  final String pattern;
  final RegExp regex;
  final ModelTier tier;
  final int score;
  final String note;

  static CatalogRule? fromJson(Map<dynamic, dynamic> json) {
    final pattern = json['pattern'];
    final note = json['note'];
    final score = json['score'];
    if (pattern is! String || pattern.isEmpty || score is! num) return null;
    try {
      return CatalogRule(
        pattern: pattern,
        tier: ModelTier.fromToken(json['tier']),
        score: score.toInt(),
        note: note is String ? note : '',
      );
    } catch (_) {
      return null;
    }
  }
}

/// Hot-updatable catalog of translation provider presets and model-ranking
/// rules. Loads from local cache (`${App.dataPath}/page_translation_catalog.json`),
/// falling back to the bundled `assets/translation_catalog.json` and built-in
/// defaults so pure unit tests without Flutter bindings also work seamlessly.
class ModelCatalog {
  ModelCatalog._();

  static final ModelCatalog instance = ModelCatalog._();

  static const _assetPath = 'assets/translation_catalog.json';
  static const _cacheFileName = 'page_translation_catalog.json';
  static const _staleAfter = Duration(hours: 24);

  /// China mainland mirrors first, then GitHub raw fallback.
  static const List<String> remoteUrls = [
    'https://cdn.jsdelivr.net/gh/cheney12313/PicaComic1@master/assets/translation_catalog.json',
    'https://gh-proxy.com/https://raw.githubusercontent.com/cheney12313/PicaComic1/master/assets/translation_catalog.json',
    'https://raw.githubusercontent.com/cheney12313/PicaComic1/master/assets/translation_catalog.json',
  ];

  bool _loaded = false;
  DateTime? _lastCheckedAt;
  String _updatedAt = '内置默认';
  List<TranslatorPreset> _presets = translatorPresets;
  List<CatalogRule> _rules = _defaultRules;

  String get updatedAt => _updatedAt;
  List<TranslatorPreset> get presets => _presets;
  List<CatalogRule> get rules => _rules;

  File? _cacheFile() {
    try {
      final path = App.dataPath;
      if (path.isEmpty) return null;
      return File('$path/$_cacheFileName');
    } catch (_) {
      return null;
    }
  }

  /// Loads the local hot-updated catalog if present, otherwise the bundled asset.
  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    final file = _cacheFile();
    if (file != null && file.existsSync()) {
      try {
        if (_applyJsonString(await file.readAsString())) {
          return;
        }
      } catch (_) {}
    }
    try {
      final raw = await rootBundle.loadString(_assetPath);
      _applyJsonString(raw);
    } catch (_) {
      // Pure Dart tests or missing asset: keep built-in defaults.
    }
  }

  /// Triggers a silent background refresh if the local cache is older than 24h.
  void refreshIfStale() {
    final now = DateTime.now();
    if (_lastCheckedAt != null && now.difference(_lastCheckedAt!) < _staleAfter) {
      return;
    }
    final file = _cacheFile();
    if (file != null && file.existsSync()) {
      try {
        final modified = file.lastModifiedSync();
        if (now.difference(modified) < _staleAfter) {
          _lastCheckedAt = now;
          return;
        }
      } catch (_) {}
    }
    _lastCheckedAt = now;
    refreshFromNetwork().ignore();
  }

  /// Fetches the latest catalog JSON from mirrors/GitHub and persists it.
  /// Returns a user-facing status message on failure, or `null` on success.
  Future<String?> refreshFromNetwork() async {
    await ensureLoaded();
    final dio = logDio(BaseOptions(
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 10),
      responseType: ResponseType.plain,
    ));
    String? lastError;
    for (final url in remoteUrls) {
      try {
        final resp = await dio.get<String>(url);
        final body = resp.data;
        if (resp.statusCode == 200 && body != null && _applyJsonString(body)) {
          _lastCheckedAt = DateTime.now();
          final file = _cacheFile();
          if (file != null) {
            try {
              await file.writeAsString(body);
            } catch (_) {}
          }
          Log.info('Translation', 'Updated model catalog from $url ($_updatedAt)');
          return null;
        }
        lastError = 'HTTP ${resp.statusCode ?? '?'}';
      } catch (e) {
        lastError = e.toString();
      }
    }
    return lastError ?? '所有更新源均不可达';
  }

  bool _applyJsonString(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return false;

      final presetsRaw = decoded['presets'];
      final rulesRaw = decoded['rules'];

      final parsedPresets = <TranslatorPreset>[];
      if (presetsRaw is List) {
        for (final item in presetsRaw) {
          if (item is! Map) continue;
          final name = item['name'];
          if (name is! String || name.isEmpty) continue;
          parsedPresets.add(TranslatorPreset(
            name,
            TranslatorKind.fromToken(item['kind']),
            item['url'] is String ? item['url'] as String : '',
            item['model'] is String ? item['model'] as String : '',
          ));
        }
      }

      final parsedRules = <CatalogRule>[];
      if (rulesRaw is List) {
        for (final item in rulesRaw) {
          if (item is! Map) continue;
          final rule = CatalogRule.fromJson(item);
          if (rule != null) parsedRules.add(rule);
        }
      }

      if (parsedPresets.isEmpty && parsedRules.isEmpty) return false;
      if (parsedPresets.isNotEmpty) _presets = parsedPresets;
      if (parsedRules.isNotEmpty) _rules = parsedRules;
      if (decoded['updatedAt'] is String && (decoded['updatedAt'] as String).isNotEmpty) {
        _updatedAt = decoded['updatedAt'] as String;
      }
      return true;
    } catch (_) {
      return false;
    }
  }
}

final List<CatalogRule> _defaultRules = [
  CatalogRule(
    pattern: r'deepseek[-_]?v?\d+(\.\d+)?[-_]?flash',
    tier: ModelTier.recommended,
    score: 106,
    note: '速度快 · 中文对白自然度极佳 · 费用低 · 并发按账号动态限流',
  ),
  CatalogRule(
    pattern: r'deepseek[-_]?v?\d+(\.\d+)?[-_]?pro',
    tier: ModelTier.quality,
    score: 86,
    note: '速度偏慢 · 长独白与剧情润色极佳 · 费用中高 · 适合后台整章翻译',
  ),
  CatalogRule(
    pattern: r'deepseek[-_]?chat|deepseek[-_]?v\d+',
    tier: ModelTier.recommended,
    score: 100,
    note: '速度较快 · 中文自然度优秀 · 费用低 · 并发按账号动态限流',
  ),
  CatalogRule(
    pattern: r'gemini[-_]?\d+(\.\d+)?[-_]?flash[-_]?lite',
    tier: ModelTier.recommended,
    score: 102,
    note: '速度极快 · 效果良好 · 费用极低（有免费层） · 免费层有频次/日配额',
  ),
  CatalogRule(
    pattern: r'gemini[-_]?\d+(\.\d+)?[-_]?flash|gemini[-_]?flash[-_]?latest',
    tier: ModelTier.recommended,
    score: 104,
    note: '速度快 · 效果优秀 · 费用低（有免费层） · 关闭思考后约 1.5~3s/页',
  ),
  CatalogRule(
    pattern: r'gemini[-_]?\d+(\.\d+)?[-_]?pro|gemini[-_]?pro[-_]?latest',
    tier: ModelTier.quality,
    score: 84,
    note: '速度偏慢 · 效果极佳 · 费用较高 · 免费层限额很严',
  ),
  CatalogRule(
    pattern: r'gpt[-_]?\d+(\.\d+)?o?[-_]?(mini|nano)',
    tier: ModelTier.recommended,
    score: 96,
    note: '速度快 · 效果优秀 · 费用低 · 按账户等级限流（TPM/RPM）',
  ),
  CatalogRule(
    pattern: r'gpt[-_]?\d+(\.\d+)?o?',
    tier: ModelTier.quality,
    score: 78,
    note: '速度中 · 效果极佳 · 费用中高 · 按账户等级限流',
  ),
  CatalogRule(
    pattern: r'claude.*haiku',
    tier: ModelTier.recommended,
    score: 93,
    note: '速度快 · 效果良好 · 费用中低 · 按账号等级限流',
  ),
  CatalogRule(
    pattern: r'claude.*sonnet',
    tier: ModelTier.quality,
    score: 82,
    note: '速度中 · 译文自然度极佳 · 费用中高 · 按账号等级限流',
  ),
  CatalogRule(
    pattern: r'claude.*opus',
    tier: ModelTier.quality,
    score: 74,
    note: '速度慢 · 效果顶级 · 费用很高 · 并发限制较严',
  ),
  CatalogRule(
    pattern: r'qwen.*(flash|turbo|plus)',
    tier: ModelTier.recommended,
    score: 94,
    note: '速度快 · 效果良好 · 费用低 · 按账号等级限流',
  ),
  CatalogRule(
    pattern: r'qwen.*max',
    tier: ModelTier.quality,
    score: 74,
    note: '速度中 · 效果优秀 · 费用中高 · 按平台等级限流',
  ),
  CatalogRule(
    pattern: r'glm[-_]?\d+(\.\d+)?[-_]?(flash|air)',
    tier: ModelTier.recommended,
    score: 94,
    note: '速度快 · 效果良好 · 免费/极低价 · 免费版有并发限制',
  ),
  CatalogRule(
    pattern: r'kimi[-_]?k\d+|moonshot',
    tier: ModelTier.recommended,
    score: 90,
    note: '速度较快 · 中文润色好 · 费用低至中 · 按平台等级限流',
  ),
];

/// Evaluates and sorts [modelIds] so translation-friendly models appear first.
///
/// If [probeErrors] contains a non-null error string for a model id, that model
/// is demoted to [ModelTier.unavailable] at the very bottom.
List<ModelRecommendation> rankModelsForTranslation(
  Iterable<String> modelIds, {
  Map<String, String?> probeErrors = const {},
}) {
  final items = [
    for (final id in modelIds)
      if (probeErrors[id] != null)
        ModelRecommendation(
          id: id,
          tier: ModelTier.unavailable,
          score: -100,
          note: '实测不可调用：${probeErrors[id]}',
        )
      else
        classifyModelForTranslation(id),
  ];
  items.sort((a, b) {
    final tierDiff = a.tier.index.compareTo(b.tier.index);
    if (tierDiff != 0) return tierDiff;
    final scoreDiff = b.score.compareTo(a.score);
    if (scoreDiff != 0) return scoreDiff;
    return a.id.compareTo(b.id);
  });
  return items;
}

/// Word-boundary token match so e.g. `mini` never matches inside `gemini`.
bool _hasToken(String lower, String token) =>
    RegExp('(^|[/:_.-])${RegExp.escape(token)}([/:_.-]|\$)').hasMatch(lower);

/// Extracts a version bonus from model IDs like `3.8`, `4.1`, `2.5` so newer
/// generations automatically outrank older ones without hardcoding model names.
int _versionBonus(String lower) {
  if (_hasToken(lower, 'latest')) return 16;
  final match = RegExp(r'(?:^|[-_v/])(\d{1,2})(?:\.(\d{1,2}))?(?:[-_]|$)')
      .firstMatch(lower);
  if (match == null) return 0;
  final major = int.tryParse(match.group(1) ?? '') ?? 0;
  final minor = int.tryParse(match.group(2) ?? '') ?? 0;
  // Ignore date-like stamps (e.g. 20250219) or huge numbers.
  if (major <= 0 || major > 15) return 0;
  return (major * 5 + (minor ~/ 2)).clamp(0, 35);
}

ModelRecommendation classifyModelForTranslation(String id) {
  final lower = id.toLowerCase();
  final isPreview = _hasToken(lower, 'preview') || _hasToken(lower, 'exp');
  final previewPenalty = isPreview ? -6 : 0;
  final previewSuffix = isPreview ? '（预览版，可能变动）' : '';

  // 1. Check non-translation / non-text models FIRST (so e.g.
  //    `gemini-2.5-flash-image` or `gemini-2.5-flash-preview-tts` are caught).
  if (_containsAny(lower, const [
    'embedding',
    'text-embed',
    'bge-',
    'rerank',
    'imagen',
    'dall-e',
    'flux',
    'stable-diffusion',
    'sdxl',
    'veo',
    'sora',
    'lyria',
    'whisper',
    'transcribe',
    'tts',
    'audio',
    'realtime',
    'moderation',
    'robotics',
    'computer-use',
    'deep-research',
    'nano-banana',
    '-image',
    'image-',
    'aqa',
    'live',
  ])) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.unsuitable,
      score: 0,
      note: '非文本翻译专用模型（生图/语音/向量/审核等）',
    );
  }

  // 2. Reasoning / thinking models: work for translation, but slower and
  //    consume extra thinking tokens.
  if (_containsAny(lower, const [
        'reasoner',
        'deepseek-r1',
        'thinking',
        'qwq',
      ]) ||
      RegExp(r'(^|[/:_.-])o[134]([/:_.-]|$)').hasMatch(lower)) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.reasoning,
      score: 50 + previewPenalty,
      note: '速度慢 · 效果好 · 费用偏高（思考耗 token） · 并发限制通常更严$previewSuffix',
    );
  }

  // 3. Hot-updatable catalog rules with automatic version-aware bonus.
  final verBonus = _versionBonus(lower);
  for (final rule in ModelCatalog.instance.rules) {
    if (rule.regex.hasMatch(lower)) {
      return ModelRecommendation(
        id: id,
        tier: rule.tier,
        score: rule.score + verBonus + previewPenalty,
        note: '${rule.note}$previewSuffix',
      );
    }
  }

  // 4. Generic catch-all using word-boundary tokens (never matches `ge[mini]`).
  if (_hasToken(lower, 'flash') ||
      _hasToken(lower, 'lite') ||
      _hasToken(lower, 'mini') ||
      _hasToken(lower, 'nano') ||
      _hasToken(lower, 'turbo')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.recommended,
      score: 70 + verBonus + previewPenalty,
      note: '轻快型模型 · 通常速度较快、费用较低$previewSuffix',
    );
  }

  return ModelRecommendation(
    id: id,
    tier: ModelTier.balanced,
    score: 50 + previewPenalty,
    note: isPreview ? '预览版，可能不稳定或随时下线' : null,
  );
}

bool _containsAny(String value, List<String> needles) {
  for (final needle in needles) {
    if (value.contains(needle)) return true;
  }
  return false;
}
