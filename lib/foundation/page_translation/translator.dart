import 'dart:async';
import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/http_client.dart';

/// The request format a translation service speaks.
enum TranslatorKind {
  /// Google Translate's keyless endpoint. Plain machine translation.
  google('google'),

  /// `POST {url}/chat/completions`, the format most model vendors offer.
  openai('openai'),

  /// Anthropic's Messages API (Claude).
  anthropic('anthropic'),

  /// Google's Gemini API.
  gemini('gemini');

  const TranslatorKind(this.token);

  /// Stored in settings; never rename.
  final String token;

  static TranslatorKind fromToken(Object? token) =>
      values.firstWhere((kind) => kind.token == token, orElse: () => openai);

  bool get needsKey => this == anthropic || this == gemini;

  bool get usesModel => this != google;
}

/// One configured translation service.
class TranslatorProvider {
  const TranslatorProvider({
    required this.id,
    required this.name,
    required this.kind,
    this.url = '',
    this.key = '',
    this.model = '',
  });

  /// Stable identity, so renaming an entry does not lose which one is active.
  final String id;

  final String name;

  final TranslatorKind kind;

  /// Base address. Empty means the vendor's own for Claude and Gemini.
  final String url;

  final String key;

  final String model;

  /// Whether enough is filled in to send a request.
  bool get isUsable => switch (kind) {
        TranslatorKind.google => true,
        TranslatorKind.openai => url.trim().isNotEmpty && model.trim().isNotEmpty,
        _ => key.trim().isNotEmpty && model.trim().isNotEmpty,
      };

  TranslatorProvider copyWith({
    String? name,
    TranslatorKind? kind,
    String? url,
    String? key,
    String? model,
  }) =>
      TranslatorProvider(
        id: id,
        name: name ?? this.name,
        kind: kind ?? this.kind,
        url: url ?? this.url,
        key: key ?? this.key,
        model: model ?? this.model,
      );

  /// A copy of this provider with a different [id].
  TranslatorProvider withId(String id) => TranslatorProvider(
        id: id,
        name: name,
        kind: kind,
        url: url,
        key: key,
        model: model,
      );

  /// Whether this entry and [other] point to the same service (even if created
  /// separately on another device with a different id).
  bool sameService(TranslatorProvider other) {
    if (kind != other.kind) return false;
    if (kind == TranslatorKind.google) return true;
    String normUrl(String raw) =>
        raw.trim().replaceFirst(RegExp(r'/+$'), '').toLowerCase();
    return normUrl(url) == normUrl(other.url) &&
        model.trim().toLowerCase() == other.model.trim().toLowerCase();
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'kind': kind.token,
        'url': url,
        'key': key,
        'model': model,
      };

  static TranslatorProvider? fromJson(Object? json) {
    if (json is! Map || json['id'] is! String) return null;
    return TranslatorProvider(
      id: json['id'] as String,
      name: '${json['name'] ?? ''}'.trim(),
      kind: TranslatorKind.fromToken(json['kind']),
      url: '${json['url'] ?? ''}'.trim(),
      key: '${json['key'] ?? ''}'.trim(),
      model: '${json['model'] ?? ''}'.trim(),
    );
  }
}

/// A ready-made starting point for a well-known service: picking one fills in
/// the address and a model name, leaving only the key to type. The model is a
/// suggestion; vendors rename models, so the settings page can also fetch the
/// current list with [Translator.listModels].
class TranslatorPreset {
  const TranslatorPreset(this.name, this.kind, this.url, this.model);

  final String name;
  final TranslatorKind kind;
  final String url;
  final String model;
}

const translatorPresets = [
  TranslatorPreset('Google 翻译（免 Key）', TranslatorKind.google, '', ''),
  // 主流官方
  TranslatorPreset('OpenAI', TranslatorKind.openai,
      'https://api.openai.com/v1', ''),
  TranslatorPreset('Claude', TranslatorKind.anthropic,
      'https://api.anthropic.com', ''),
  TranslatorPreset('Gemini', TranslatorKind.gemini,
      'https://generativelanguage.googleapis.com', 'gemini-flash-latest'),
  TranslatorPreset('xAI (Grok)', TranslatorKind.openai,
      'https://api.x.ai/v1', ''),
  TranslatorPreset('Mistral', TranslatorKind.openai,
      'https://api.mistral.ai/v1', ''),
  // 国内模型厂商
  TranslatorPreset('DeepSeek', TranslatorKind.openai,
      'https://api.deepseek.com/v1', 'deepseek-chat'),
  TranslatorPreset('通义千问', TranslatorKind.openai,
      'https://dashscope.aliyuncs.com/compatible-mode/v1', 'qwen-plus'),
  TranslatorPreset('智谱 GLM', TranslatorKind.openai,
      'https://open.bigmodel.cn/api/paas/v4', ''),
  TranslatorPreset('Kimi', TranslatorKind.openai,
      'https://api.moonshot.cn/v1', ''),
  TranslatorPreset('豆包（火山引擎）', TranslatorKind.openai,
      'https://ark.cn-beijing.volces.com/api/v3', ''),
  TranslatorPreset('腾讯混元', TranslatorKind.openai,
      'https://api.hunyuan.cloud.tencent.com/v1', ''),
  TranslatorPreset('百度千帆', TranslatorKind.openai,
      'https://qianfan.baidubce.com/v2', ''),
  TranslatorPreset('讯飞星火', TranslatorKind.openai,
      'https://spark-api-open.xf-yun.com/v1', ''),
  TranslatorPreset('MiniMax（国内）', TranslatorKind.openai,
      'https://api.minimaxi.com/v1', ''),
  TranslatorPreset('MiniMax（国际）', TranslatorKind.openai,
      'https://api.minimax.io/v1', ''),
  TranslatorPreset('零一万物', TranslatorKind.openai,
      'https://api.lingyiwanwu.com/v1', ''),
  TranslatorPreset('阶跃星辰', TranslatorKind.openai,
      'https://api.stepfun.com/v1', ''),
  TranslatorPreset('百川智能', TranslatorKind.openai,
      'https://api.baichuan-ai.com/v1', ''),
  // 聚合与推理平台
  TranslatorPreset('硅基流动', TranslatorKind.openai,
      'https://api.siliconflow.cn/v1', ''),
  TranslatorPreset('魔搭 ModelScope', TranslatorKind.openai,
      'https://api-inference.modelscope.cn/v1', ''),
  TranslatorPreset('OpenRouter', TranslatorKind.openai,
      'https://openrouter.ai/api/v1', ''),
  TranslatorPreset('Groq', TranslatorKind.openai,
      'https://api.groq.com/openai/v1', ''),
  TranslatorPreset('Cerebras', TranslatorKind.openai,
      'https://api.cerebras.ai/v1', ''),
  TranslatorPreset('Together AI', TranslatorKind.openai,
      'https://api.together.xyz/v1', ''),
  TranslatorPreset('Fireworks AI', TranslatorKind.openai,
      'https://api.fireworks.ai/inference/v1', ''),
  TranslatorPreset('NVIDIA NIM', TranslatorKind.openai,
      'https://integrate.api.nvidia.com/v1', ''),
  // 本机与自定义
  TranslatorPreset('Ollama（本机）', TranslatorKind.openai,
      'http://127.0.0.1:11434/v1', ''),
  TranslatorPreset('LM Studio（本机）', TranslatorKind.openai,
      'http://127.0.0.1:1234/v1', ''),
  TranslatorPreset('自定义（OpenAI 兼容）', TranslatorKind.openai, '', ''),
];

/// A language pages can be translated into.
class TargetLanguage {
  const TargetLanguage(this.code, this.label, this.promptName, this.googleCode);

  /// Stored in settings and in the keys of saved translations; never rename.
  final String code;

  /// Shown in settings.
  final String label;

  /// What a model is asked to translate into.
  final String promptName;

  final String googleCode;

  static const all = [
    TargetLanguage('zh', '简体中文', '简体中文', 'zh-CN'),
    TargetLanguage('zh-TW', '繁體中文', '繁體中文', 'zh-TW'),
    TargetLanguage('en', 'English', 'English', 'en'),
    TargetLanguage('ja', '日本語', '日本語', 'ja'),
    TargetLanguage('ko', '한국어', '한국어', 'ko'),
  ];

  static TargetLanguage of(String? code) =>
      all.firstWhere((lang) => lang.code == code, orElse: () => all.first);
}

/// Why a translation request did not produce a translation.
enum TranslationFailure {
  /// The service declined to translate this content.
  refused,

  /// 401/403: wrong key, or the key may not use this model.
  unauthorized,

  /// 404: wrong address or model name.
  notFound,

  /// 429.
  rateLimited,

  /// The answer could not be matched to the lines that were sent.
  badAnswer,

  /// Network trouble or any other error status.
  other,
}

class TranslationException implements Exception {
  TranslationException(this.failure, this.message);

  final TranslationFailure failure;

  /// For the log and the settings page's test button.
  final String message;

  @override
  String toString() => 'TranslationException(${failure.name}): $message';
}

/// The system message sent to a model. `$target` is replaced with the target
/// language's name.
const builtInTranslationPrompt = '''
你是漫画翻译员，任务是把所有日文/外文漫画对白翻译成\$target。

硬性规则：
1. 输出必须全部是地道自然的\$target。绝对禁止输出日文、禁止在人物台词中残留日文假名、禁止只做日文纠错或改写！
2. 输入 JSON 为 {"lines": [...]}，由文字识别得到（可能含少量错字），请结合上下文直接意译为自然的\$target口语对白。
3. 原文是什么尺度和语气，译文就保持同等尺度和语气，不要弱化、省略、加注释，也禁止用星号 * 打码或拆字，同一页的人名和称呼前后一致。
4. 所有人物对白、独白和旁白必须完整译成\$target；纯背景拟声词/音效字可按习惯简译或原样保留。
5. 输出条数和顺序必须与输入完全一致，只返回 JSON：{"translations": [...]}，不要输出其他任何内容。''';

/// Sends lines of dialogue to a translation service.
class Translator {
  Translator(
    this.provider, {
    this.systemPrompt = builtInTranslationPrompt,
    this.thinkingLevel = 'minimal',
  });

  final TranslatorProvider provider;

  /// With `$target` still in it.
  final String systemPrompt;

  /// Desired thinking depth token: `minimal`, `low`, `medium`, or `high`.
  final String thinkingLevel;

  static const _anthropicVersion = '2023-06-01';

  /// Room for the answer including a model's own reasoning; the translations
  /// themselves are a few hundred tokens.
  static const _maxTokens = 16000;

  /// Translates [lines] into [target]. The result has one entry per line, in
  /// the same order.
  ///
  /// Rate limits and network hiccups are retried once: a page flipping past
  /// is a bad moment to give up, and the second try is usually answered.
  Future<List<String>> translate(
      List<String> lines, TargetLanguage target) async {
    if (lines.isEmpty) return const [];
    for (var attempt = 0;; attempt++) {
      try {
        return await _translateOnce(lines, target);
      } on TranslationException catch (e) {
        if (attempt >= 1 || !_worthRetry(e.failure)) rethrow;
        await Future.delayed(const Duration(milliseconds: 1200));
      }
    }
  }

  /// A refusal or a wrong key will not get better by asking again.
  static bool _worthRetry(TranslationFailure failure) =>
      failure == TranslationFailure.rateLimited ||
      failure == TranslationFailure.other;

  Future<List<String>> _translateOnce(
      List<String> lines, TargetLanguage target) async {
    await setNetworkProxy();
    try {
      if (provider.kind == TranslatorKind.google) {
        return await _google(lines, target);
      }
      var system = systemPrompt.replaceAll(r'$target', target.promptName);
      var user = '请将以下 JSON 中 lines 里的每一条漫画台词直接翻译成${target.promptName}'
          '（输出必须全部使用${target.promptName}，禁止输出日文或做日文改写），'
          '保持相同条数和顺序，只返回 {"translations": [...]}：\n'
          '${jsonEncode({'lines': lines})}';
      var answer = await switch (provider.kind) {
        TranslatorKind.anthropic => _anthropic(system, user),
        TranslatorKind.gemini => _gemini(system, user),
        _ => _openai(system, user),
      };
      return parseTranslations(answer, lines.length);
    } on DioException catch (e) {
      throw _fromDio(e);
    }
  }

  /// Checks whether this provider's model can actually be called right now.
  /// Returns `null` on success, or a short error label such as `HTTP 404`.
  Future<String?> probeModel() async {
    try {
      await _translateOnce(const ['Hi'], TargetLanguage.of('zh'));
      return null;
    } on TranslationException catch (e) {
      final statusMatch = RegExp(r'HTTP \d+').firstMatch(e.message);
      if (statusMatch != null) return statusMatch.group(0)!;
      return switch (e.failure) {
        TranslationFailure.notFound => 'HTTP 404',
        TranslationFailure.unauthorized => 'HTTP 401/403',
        TranslationFailure.rateLimited => 'HTTP 429',
        TranslationFailure.refused => '已拒绝',
        TranslationFailure.badAnswer => '格式不符',
        TranslationFailure.other => '请求失败',
      };
    } catch (_) {
      return '请求失败';
    }
  }

  /// The model names the service offers, for the settings page.
  Future<List<String>> listModels() async {
    await setNetworkProxy();
    try {
      var dio = _dio();
      switch (provider.kind) {
        case TranslatorKind.google:
          return const [];
        case TranslatorKind.openai:
          var res = await dio.get<dynamic>('${openAiBase(provider.url)}/models',
              options: Options(headers: _openAiHeaders()));
          return _ids(_json(res.data)['data'], 'id');
        case TranslatorKind.anthropic:
          var res = await dio.get<dynamic>(
              '${_base('https://api.anthropic.com')}/v1/models?limit=100',
              options: Options(headers: _anthropicHeaders()));
          return _ids(_json(res.data)['data'], 'id');
        case TranslatorKind.gemini:
          var res = await dio.get<dynamic>(
              '${_base('https://generativelanguage.googleapis.com')}'
              '/v1beta/models?pageSize=200',
              options: Options(headers: {'x-goog-api-key': provider.key}));
          final rawModels = _json(res.data)['models'];
          return [
            if (rawModels is List)
              for (final item in rawModels)
                if (item is Map &&
                    item['name'] is String &&
                    _supportsGenerateContent(item['supportedGenerationMethods']))
                  (item['name'] as String).replaceFirst('models/', ''),
          ];
      }
    } on DioException catch (e) {
      throw _fromDio(e);
    }
  }

  // ------------------------------------------------------------ services

  /// Requests carry an API key, so they do not go through the logging client.
  /// 复用同一个 client：每页新建 Dio 会重新做 TLS 握手，一页多花上百毫秒。
  static Dio? _sharedDio;

  Dio _dio() => _sharedDio ??= plainDio(BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 120),
        sendTimeout: const Duration(seconds: 30),
        responseType: ResponseType.json,
      ));

  String _base(String fallback) {
    var url = provider.url.trim();
    if (url.isEmpty) url = fallback;
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    return url;
  }

  /// Where an OpenAI-compatible service's endpoints live. A bare host gets
  /// `/v1`; an address that already names an endpoint is cut back to its base.
  static String openAiBase(String url) {
    url = url.trim();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    for (var suffix in const ['/chat/completions', '/models']) {
      if (url.endsWith(suffix)) {
        url = url.substring(0, url.length - suffix.length);
      }
    }
    var uri = Uri.tryParse(url);
    if (uri != null && (uri.path.isEmpty || uri.path == '/')) {
      url = '$url/v1';
    }
    return url;
  }

  Map<String, String> _openAiHeaders() => {
        if (provider.key.isNotEmpty) 'Authorization': 'Bearer ${provider.key}',
      };

  Map<String, String> _anthropicHeaders() => {
        'x-api-key': provider.key,
        'anthropic-version': _anthropicVersion,
      };

  /// Per-(endpoint, model, level) cached thinking/reasoning payload accepted
  /// by an OpenAI-compatible service, so unsupported models never pay a 400
  /// retry more than once.
  static final Map<String, Map<String, dynamic>?> _openAiThinkingCache = {};

  static List<Map<String, dynamic>?> _openAiThinkingCandidates(
      String model, String level) {
    final lower = model.toLowerCase();
    final isGemini = lower.contains('gemini');
    final isQwenOrGlmOrDs = lower.contains('qwen') ||
        lower.contains('glm') ||
        lower.contains('deepseek');
    return switch (level) {
      'low' => [
          const {'reasoning_effort': 'low'},
          if (isQwenOrGlmOrDs) const {'enable_thinking': true},
          null,
        ],
      'medium' => [
          const {'reasoning_effort': 'medium'},
          if (isQwenOrGlmOrDs) const {'enable_thinking': true},
          null,
        ],
      'high' => [
          const {'reasoning_effort': 'high'},
          if (isQwenOrGlmOrDs) const {'enable_thinking': true},
          null,
        ],
      _ => [
          if (isGemini) const {'reasoning_effort': 'none'},
          const {'reasoning_effort': 'minimal'},
          if (isQwenOrGlmOrDs) const {'enable_thinking': false},
          const {'reasoning_effort': 'low'},
          null,
        ],
    };
  }

  Future<String> _openai(String system, String user) async {
    Future<Response<dynamic>> send({
      bool limitTokens = true,
      Map<String, dynamic>? thinkingExtra,
    }) =>
        _dio().post<dynamic>(
          '${openAiBase(provider.url)}/chat/completions',
          options: Options(headers: _openAiHeaders()),
          data: {
            'model': provider.model,
            'messages': [
              {'role': 'system', 'content': system},
              {'role': 'user', 'content': user},
            ],
            // 不写上限时服务端常按 4096 截断，长页会少几条译文
            if (limitTokens) 'max_tokens': _maxTokens,
            if (thinkingExtra != null) ...thinkingExtra,
          },
        );

    Future<Response<dynamic>> sendWithMaxTokensFallback(
        Map<String, dynamic>? thinkingExtra) async {
      try {
        return await send(thinkingExtra: thinkingExtra);
      } on DioException catch (e) {
        // 新模型只认 max_completion_tokens，或不收这个字段；去掉再来一次
        if (e.response?.statusCode == 400 &&
            '${e.response?.data}'.contains('max_tokens')) {
          return await send(limitTokens: false, thinkingExtra: thinkingExtra);
        }
        rethrow;
      }
    }

    final cacheKey =
        '${openAiBase(provider.url)}@${provider.model}@$thinkingLevel';
    Response<dynamic>? res;
    if (_openAiThinkingCache.containsKey(cacheKey)) {
      res = await sendWithMaxTokensFallback(_openAiThinkingCache[cacheKey]);
    } else {
      final candidates =
          _openAiThinkingCandidates(provider.model, thinkingLevel);
      for (var i = 0; i < candidates.length; i++) {
        final extra = candidates[i];
        try {
          res = await sendWithMaxTokensFallback(extra);
          _openAiThinkingCache[cacheKey] = extra;
          break;
        } on DioException catch (e) {
          final isParamErr =
              extra != null && e.response?.statusCode == 400;
          if (!isParamErr || i == candidates.length - 1) rethrow;
        }
      }
    }
    var choice = _first(_json(res!.data)['choices']);
    if (choice == null) {
      throw TranslationException(
          TranslationFailure.badAnswer, 'no choices in the answer');
    }
    if (choice['finish_reason'] == 'content_filter') {
      throw TranslationException(
          TranslationFailure.refused, 'blocked by the content filter');
    }
    if (choice['finish_reason'] == 'length') {
      throw TranslationException(
          TranslationFailure.badAnswer, 'the answer was cut off');
    }
    var message = choice['message'];
    if (message is Map && message['refusal'] is String) {
      throw TranslationException(
          TranslationFailure.refused, message['refusal'] as String);
    }
    var content = message is Map ? message['content'] : null;
    if (content is List) {
      // Some services answer with a list of parts.
      content = [
        for (var part in content)
          if (part is Map && part['text'] is String) part['text'],
      ].join();
    }
    return content is String ? content : '';
  }

  static final Map<String, Map<String, dynamic>?> _anthropicThinkingCache = {};

  Future<String> _anthropic(String system, String user) async {
    Future<Response<dynamic>> send(Map<String, dynamic>? thinking) =>
        _dio().post<dynamic>(
          '${_base('https://api.anthropic.com')}/v1/messages',
          options: Options(headers: _anthropicHeaders()),
          data: {
            'model': provider.model,
            'max_tokens': _maxTokens,
            'system': system,
            'messages': [
              {'role': 'user', 'content': user},
            ],
            if (thinking != null) 'thinking': thinking,
          },
        );

    final desiredThinking = switch (thinkingLevel) {
      'low' => const {'type': 'enabled', 'budget_tokens': 1024},
      'medium' => const {'type': 'enabled', 'budget_tokens': 4096},
      'high' => const {'type': 'enabled', 'budget_tokens': 8192},
      _ => null,
    };
    final cacheKey = '${provider.model}@$thinkingLevel';
    Response<dynamic> res;
    if (_anthropicThinkingCache.containsKey(cacheKey)) {
      res = await send(_anthropicThinkingCache[cacheKey]);
    } else {
      try {
        res = await send(desiredThinking);
        _anthropicThinkingCache[cacheKey] = desiredThinking;
      } on DioException catch (e) {
        if (desiredThinking != null && e.response?.statusCode == 400) {
          res = await send(null);
          _anthropicThinkingCache[cacheKey] = null;
        } else {
          rethrow;
        }
      }
    }
    var body = _json(res.data);
    // A declined request is a normal 200 answer; its content is not a
    // translation.
    if (body['stop_reason'] == 'refusal') {
      var details = body['stop_details'];
      throw TranslationException(TranslationFailure.refused,
          details is Map ? '${details['category'] ?? 'refusal'}' : 'refusal');
    }
    var blocks = body['content'];
    var text = [
      if (blocks is List)
        for (var block in blocks)
          if (block is Map && block['type'] == 'text') block['text'],
    ].join();
    if (body['stop_reason'] == 'max_tokens' && text.isEmpty) {
      throw TranslationException(
          TranslationFailure.badAnswer, 'the answer was cut off');
    }
    return text;
  }

  /// Per-(model, level) cached `thinkingConfig` that the endpoint accepted, so
  /// we never pay a 400 fallback round-trip more than once.
  static final Map<String, Map<String, dynamic>?> _geminiThinkingCache = {};

  static List<Map<String, dynamic>?> _geminiThinkingCandidates(
      String model, String level) {
    final lower = model.toLowerCase();
    // Gemini 2.5 uses `thinkingBudget`; Gemini 3.x / 4.x use `thinkingLevel`.
    if (lower.contains('gemini-2.5') || lower.contains('gemini-2.0')) {
      final budget = switch (level) {
        'low' => 1024,
        'medium' => 4096,
        'high' => 8192,
        _ => 0,
      };
      return [
        {'thinkingBudget': budget},
        null,
      ];
    }
    return switch (level) {
      'low' => const [
          {'thinkingLevel': 'low'},
          {'thinkingBudget': 1024},
          null,
        ],
      'medium' => const [
          {'thinkingLevel': 'medium'},
          {'thinkingBudget': 4096},
          null,
        ],
      'high' => const [
          {'thinkingLevel': 'high'},
          {'thinkingBudget': 8192},
          null,
        ],
      _ => const [
          {'thinkingLevel': 'minimal'},
          {'thinkingLevel': 'low'},
          {'thinkingBudget': 0},
          null,
        ],
    };
  }

  Future<String> _gemini(String system, String user) async {
    Future<Response<dynamic>> send(Map<String, dynamic>? thinkingConfig) =>
        _dio().post<dynamic>(
          '${_base('https://generativelanguage.googleapis.com')}'
          '/v1beta/models/${Uri.encodeComponent(provider.model)}:generateContent',
          options: Options(headers: {'x-goog-api-key': provider.key}),
          data: {
            'system_instruction': {
              'parts': [
                {'text': system},
              ],
            },
            'contents': [
              {
                'role': 'user',
                'parts': [
                  {'text': user},
                ],
              },
            ],
            'generationConfig': {
              'responseMimeType': 'application/json',
              if (thinkingConfig != null) 'thinkingConfig': thinkingConfig,
            },
          },
        );

    final cacheKey = '${provider.model}@$thinkingLevel';
    Response<dynamic>? res;
    if (_geminiThinkingCache.containsKey(cacheKey)) {
      res = await send(_geminiThinkingCache[cacheKey]);
    } else {
      final candidates =
          _geminiThinkingCandidates(provider.model, thinkingLevel);
      for (var i = 0; i < candidates.length; i++) {
        final cfg = candidates[i];
        try {
          res = await send(cfg);
          _geminiThinkingCache[cacheKey] = cfg;
          break;
        } on DioException catch (e) {
          final isThinkingErr = e.response?.statusCode == 400 &&
              '${e.response?.data}'.toLowerCase().contains('thinking');
          if (!isThinkingErr || i == candidates.length - 1) rethrow;
        }
      }
    }
    var body = _json(res!.data);
    var feedback = body['promptFeedback'];
    if (feedback is Map && feedback['blockReason'] != null) {
      throw TranslationException(
          TranslationFailure.refused, '${feedback['blockReason']}');
    }
    var candidate = _first(body['candidates']);
    if (candidate == null) {
      throw TranslationException(
          TranslationFailure.badAnswer, 'no candidates in the answer');
    }
    const blocked = {'SAFETY', 'PROHIBITED_CONTENT', 'BLOCKLIST', 'SPII'};
    if (blocked.contains(candidate['finishReason'])) {
      throw TranslationException(
          TranslationFailure.refused, '${candidate['finishReason']}');
    }
    var content = candidate['content'];
    var parts = content is Map ? content['parts'] : null;
    return [
      if (parts is List)
        for (var part in parts)
          // Parts flagged as thoughts are the model's reasoning.
          if (part is Map && part['text'] is String && part['thought'] != true)
            part['text'],
    ].join();
  }

  /// One request per line, a few at a time: the service answers one text per
  /// request, which keeps every line matched to its translation.
  ///
  /// Two at a time: the caller already runs a couple of pages in parallel, and
  /// the keyless endpoint starts answering 429 when a page's worth of lines
  /// arrives at once.
  Future<List<String>> _google(
      List<String> lines, TargetLanguage target) async {
    var dio = _dio();
    var results = List<String>.filled(lines.length, '');
    var next = 0;
    Future<void> worker() async {
      while (next < lines.length) {
        var i = next++;
        var res = await dio.get<dynamic>(
          'https://translate.googleapis.com/translate_a/single',
          queryParameters: {
            'client': 'gtx',
            'sl': 'auto',
            'tl': target.googleCode,
            'dt': 't',
            'q': lines[i],
          },
        );
        results[i] = parseGoogle(res.data);
      }
    }

    await Future.wait([for (var i = 0; i < 2; i++) worker()]);
    return results;
  }

  // ------------------------------------------------------------- parsing

  /// The translated text from Google's answer: `[[["译文","原文",...],...],...]`,
  /// one inner list per sentence.
  static String parseGoogle(Object? data) {
    if (data is String) data = jsonDecode(data);
    var sentences = data is List && data.isNotEmpty ? data[0] : null;
    if (sentences is! List) {
      throw TranslationException(
          TranslationFailure.badAnswer, 'unexpected answer from Google');
    }
    return [
      for (var sentence in sentences)
        if (sentence is List && sentence.isNotEmpty && sentence[0] is String)
          sentence[0],
    ].join();
  }

  /// The translations in a model's [answer], which should be
  /// `{"translations": [...]}` but may be wrapped in a code fence or prose, or
  /// be a bare array. Throws unless there are exactly [count] of them.
  static List<String> parseTranslations(String answer, int count) {
    Object? decoded;
    for (var candidate in _jsonCandidates(answer)) {
      try {
        decoded = jsonDecode(candidate);
        break;
      } on FormatException {
        continue;
      }
    }
    if (decoded is Map) {
      decoded = decoded['translations'] ??
          decoded.values.whereType<List>().firstOrNull;
    }
    if (decoded is! List) {
      throw TranslationException(TranslationFailure.badAnswer,
          'the answer is not the requested JSON: ${_snippet(answer)}');
    }
    if (decoded.length != count) {
      throw TranslationException(TranslationFailure.badAnswer,
          'sent $count lines, got ${decoded.length} back');
    }
    return [for (var item in decoded) item is String ? item.trim() : '$item'];
  }

  /// The whole answer, then the outermost object, then the outermost array.
  static Iterable<String> _jsonCandidates(String answer) sync* {
    var text = answer.trim();
    yield text;
    for (var (open, close) in const [('{', '}'), ('[', ']')]) {
      var start = text.indexOf(open), end = text.lastIndexOf(close);
      if (start >= 0 && end > start) yield text.substring(start, end + 1);
    }
  }

  static Map<String, dynamic> _json(Object? data) {
    if (data is String) data = jsonDecode(data);
    if (data is Map) return Map<String, dynamic>.from(data);
    throw TranslationException(
        TranslationFailure.badAnswer, 'the service did not answer with JSON');
  }

  static Map<dynamic, dynamic>? _first(Object? list) =>
      list is List && list.isNotEmpty && list.first is Map
          ? list.first as Map
          : null;

  static bool _supportsGenerateContent(Object? methods) {
    if (methods is! List) return true;
    return methods.contains('generateContent');
  }

  static List<String> _ids(Object? list, String field) => [
        if (list is List)
          for (var item in list)
            if (item is Map && item[field] is String) item[field] as String,
      ];

  static String _snippet(String text) =>
      text.length <= 120 ? text : '${text.substring(0, 120)}…';

  static TranslationException _fromDio(DioException e) {
    var status = e.response?.statusCode;
    var detail = _errorMessage(e.response?.data) ?? e.message ?? '${e.error}';
    var failure = switch (status) {
      401 || 403 => TranslationFailure.unauthorized,
      404 => TranslationFailure.notFound,
      429 => TranslationFailure.rateLimited,
      _ => TranslationFailure.other,
    };
    return TranslationException(
        failure, status == null ? detail : 'HTTP $status: $detail');
  }

  /// The message inside a service's error body: `{"error": {"message": ..}}`
  /// (OpenAI, Claude, Gemini) or `{"message": ..}`.
  static String? _errorMessage(Object? data) {
    try {
      if (data is String) data = jsonDecode(data);
    } on FormatException {
      return data is String && data.isNotEmpty ? _snippet(data) : null;
    }
    if (data is! Map) return null;
    var error = data['error'];
    if (error is Map && error['message'] is String) return error['message'];
    if (error is String) return error;
    if (data['message'] is String) return data['message'] as String;
    return null;
  }
}
