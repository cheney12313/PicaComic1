import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/model_catalog.dart';

void main() {
  test('ranks translation-friendly models and avoids matching mini inside gemini', () {
    final ranked = rankModelsForTranslation([
      'text-embedding-004',
      'gemini-2.5-flash-preview-tts',
      'gemini-2.5-flash-image',
      'deepseek-reasoner',
      'models/gemini-3.1-pro-preview',
      'gemini-2.5-pro',
      'o3-mini',
      'models/gemini-3.1-flash-lite',
      'models/gemini-2.5-flash',
      'deepseek-chat',
      'gpt-4o-mini',
      'custom-chat-model',
    ]);

    expect(ranked.first.tier, ModelTier.recommended);
    expect(ranked.first.id, 'models/gemini-3.1-flash-lite');

    final byId = {for (final item in ranked) item.id: item};
    expect(byId['models/gemini-3.1-pro-preview']!.tier, ModelTier.quality);
    expect(byId['models/gemini-2.5-flash']!.tier, ModelTier.recommended);
    expect(byId['deepseek-chat']!.tier, ModelTier.recommended);
    expect(byId['gpt-4o-mini']!.tier, ModelTier.recommended);
    expect(byId['gemini-2.5-pro']!.tier, ModelTier.quality);
    expect(byId['custom-chat-model']!.tier, ModelTier.balanced);
    expect(byId['deepseek-reasoner']!.tier, ModelTier.reasoning);
    expect(byId['o3-mini']!.tier, ModelTier.reasoning);
    expect(byId['text-embedding-004']!.tier, ModelTier.unsuitable);
    expect(byId['gemini-2.5-flash-preview-tts']!.tier, ModelTier.unsuitable);
    expect(byId['gemini-2.5-flash-image']!.tier, ModelTier.unsuitable);

    expect(
      ranked.sublist(ranked.length - 3).every((m) => m.tier == ModelTier.unsuitable),
      isTrue,
    );
  });

  test('demotes probed unavailable models to the very bottom', () {
    final ranked = rankModelsForTranslation(
      [
        'models/gemini-2.5-flash',
        'models/gemini-3.1-flash-lite',
        'text-embedding-004',
      ],
      probeErrors: {
        'models/gemini-2.5-flash': 'HTTP 404',
        'models/gemini-3.1-flash-lite': null,
      },
    );

    expect(ranked.first.id, 'models/gemini-3.1-flash-lite');
    expect(ranked.last.id, 'models/gemini-2.5-flash');
    expect(ranked.last.tier, ModelTier.unavailable);
    expect(ranked.last.note, contains('HTTP 404'));
  });

  test('supports DeepSeek 4.1 flash/pro and version-aware ranking for future models', () {
    final ranked = rankModelsForTranslation([
      'gemini-2.5-flash',
      'gemini-3.8-flash',
      'deepseek-v4.1-flash',
      'deepseek-v4.1-pro',
      'deepseek-chat',
    ]);

    final byId = {for (final item in ranked) item.id: item};
    expect(byId['deepseek-v4.1-flash']!.tier, ModelTier.recommended);
    expect(byId['deepseek-v4.1-pro']!.tier, ModelTier.quality);
    expect(byId['gemini-3.8-flash']!.tier, ModelTier.recommended);
    expect(
      byId['gemini-3.8-flash']!.score,
      greaterThan(byId['gemini-2.5-flash']!.score),
    );
    expect(
      byId['deepseek-v4.1-flash']!.score,
      greaterThan(byId['deepseek-chat']!.score),
    );
  });
}
