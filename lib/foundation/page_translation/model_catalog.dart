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

  // 3. Gemini 3.x / newer flash & pro families.
  if (RegExp(r'gemini-3(\.\d+)?-flash-lite').hasMatch(lower)) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.recommended,
      score: 102 + previewPenalty,
      note: '速度极快 · 效果良好 · 费用极低（有免费层） · 免费层有频次/日配额$previewSuffix',
    );
  }
  if (RegExp(r'gemini-3(\.\d+)?-flash').hasMatch(lower)) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.recommended,
      score: 104 + previewPenalty,
      note: '速度快 · 效果优秀 · 费用低（有免费层） · 免费层有频次/日配额$previewSuffix',
    );
  }
  if (RegExp(r'gemini-3(\.\d+)?-pro').hasMatch(lower)) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.quality,
      score: 84 + previewPenalty,
      note: '速度偏慢 · 效果极佳 · 费用较高 · 免费层限额很严$previewSuffix',
    );
  }

  // 4. Recommended fast & cost-effective models.
  if (lower.contains('gemini-2.5-flash-lite')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.recommended,
      score: 96 + previewPenalty,
      note: '速度极快 · 效果良好 · 费用极低（有免费层） · 免费层有频次/日配额$previewSuffix',
    );
  }
  if (lower.contains('gemini-flash-latest')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.recommended,
      score: 99,
      note: '速度快 · 效果优秀 · 费用低（有免费层） · 自动指向最新 Flash',
    );
  }
  if (lower.contains('gemini-2.5-flash')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.recommended,
      score: 95 + previewPenalty,
      note: '速度快 · 效果优秀 · 费用低（有免费层） · 若报 404 请改选其他版本$previewSuffix',
    );
  }
  if (lower.contains('gemini-2.0-flash-lite')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.recommended,
      score: 84 + previewPenalty,
      note: '速度极快 · 效果够用 · 费用极低 · 较旧版本，若报 404 请换新版$previewSuffix',
    );
  }
  if (lower.contains('gemini-2.0-flash') ||
      lower.contains('gemini-1.5-flash')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.recommended,
      score: 80 + previewPenalty,
      note: '速度快 · 效果良好 · 费用低 · 较旧版本，可能已受限/下线$previewSuffix',
    );
  }
  if (lower.contains('gpt-4.1-mini') || lower.contains('gpt-4o-mini')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.recommended,
      score: 96 + previewPenalty,
      note: '速度快 · 效果优秀 · 费用低 · 按账户等级限流（TPM/RPM）$previewSuffix',
    );
  }
  if (lower.contains('gpt-4.1-nano') || lower.contains('gpt-5-nano')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.recommended,
      score: 90 + previewPenalty,
      note: '速度极快 · 效果够用 · 费用极低 · 按账户等级限流$previewSuffix',
    );
  }
  if (lower.contains('gpt-5-mini')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.recommended,
      score: 95 + previewPenalty,
      note: '速度较快 · 效果优秀 · 费用低 · 按账户等级限流$previewSuffix',
    );
  }
  if (lower.contains('deepseek-chat') || lower.contains('deepseek-v3')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.recommended,
      score: 97 + previewPenalty,
      note: '速度较快 · 中文自然度优秀 · 费用低 · 并发按账号动态限流$previewSuffix',
    );
  }
  if (lower.contains('glm-4.5-flash') || lower.contains('glm-4-flash')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.recommended,
      score: 94 + previewPenalty,
      note: '速度快 · 效果良好 · 免费/极低价 · 免费版有并发限制$previewSuffix',
    );
  }
  if (lower.contains('glm-4-air')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.recommended,
      score: 88 + previewPenalty,
      note: '速度快 · 效果良好 · 费用低 · 按平台等级限流$previewSuffix',
    );
  }
  if (lower.contains('qwen-plus') ||
      lower.contains('qwen-flash') ||
      lower.contains('qwen-turbo')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.recommended,
      score: 93 + previewPenalty,
      note: '速度快 · 效果良好 · 费用低 · 按账号等级限流$previewSuffix',
    );
  }
  if (lower.contains('claude') && lower.contains('haiku')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.recommended,
      score: 92 + previewPenalty,
      note: '速度快 · 效果良好 · 费用中低 · 按账号等级限流$previewSuffix',
    );
  }
  if (lower.contains('moonshot-v1-8k') || lower.contains('kimi-k2')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.recommended,
      score: 89 + previewPenalty,
      note: '速度较快 · 中文润色好 · 费用低至中 · 按平台等级限流$previewSuffix',
    );
  }
  if (lower.contains('mistral-small') ||
      lower.contains('grok-3-mini') ||
      lower.contains('llama-3.3-70b')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.recommended,
      score: 85 + previewPenalty,
      note: '速度快 · 效果良好 · 费用低 · 限额视平台而定$previewSuffix',
    );
  }
  if (lower.contains('qwen2.5-7b') ||
      lower.contains('qwen2.5-14b') ||
      lower.contains('qwen2.5-32b') ||
      lower.contains('qwen3-8b') ||
      lower.contains('qwen3-14b') ||
      lower.contains('qwen3-32b')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.recommended,
      score: 84 + previewPenalty,
      note: '速度快 · 效果够用至良好 · 免费/极低价（多见于聚合平台）$previewSuffix',
    );
  }

  // 5. Higher-quality / larger models.
  if (lower.contains('gemini-2.5-pro') ||
      lower.contains('gemini-pro-latest') ||
      lower.contains('gemini-1.5-pro')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.quality,
      score: 76 + previewPenalty,
      note: '速度偏慢 · 效果极佳 · 费用较高 · 免费层限额很严$previewSuffix',
    );
  }
  if (lower.contains('claude') && lower.contains('sonnet')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.quality,
      score: 80 + previewPenalty,
      note: '速度中 · 译文自然度极佳 · 费用中高 · 按账号等级限流$previewSuffix',
    );
  }
  if (lower.contains('claude') && lower.contains('opus')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.quality,
      score: 72 + previewPenalty,
      note: '速度慢 · 效果顶级 · 费用很高 · 并发限制较严$previewSuffix',
    );
  }
  if (lower.contains('gpt-5') ||
      lower.contains('gpt-4.1') ||
      lower.contains('gpt-4o')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.quality,
      score: 78 + previewPenalty,
      note: '速度中 · 效果极佳 · 费用中高 · 按账户等级限流$previewSuffix',
    );
  }
  if (lower.contains('qwen-max') ||
      lower.contains('glm-4-plus') ||
      lower.contains('mistral-large')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.quality,
      score: 74 + previewPenalty,
      note: '速度中 · 效果优秀 · 费用中高 · 按平台等级限流$previewSuffix',
    );
  }

  // 6. Generic catch-all using word-boundary tokens (never matches `ge[mini]`).
  if (_hasToken(lower, 'flash') ||
      _hasToken(lower, 'lite') ||
      _hasToken(lower, 'mini') ||
      _hasToken(lower, 'nano') ||
      _hasToken(lower, 'turbo')) {
    return ModelRecommendation(
      id: id,
      tier: ModelTier.recommended,
      score: 70 + previewPenalty,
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
