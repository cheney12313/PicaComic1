import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/page_translation_service.dart';
import 'package:pica_comic/foundation/page_translation/translator.dart';

void main() {
  final zh = TargetLanguage.of('zh');

  test('kanji only text reads as Chinese by its script alone', () {
    expect(scriptOf('大丈夫'), TextScript.chinese);
    expect(scriptOf('本当に'), TextScript.japanese);
    expect(scriptOf('你好'), TextScript.chinese);
    expect(scriptOf('OK'), TextScript.latin);
  });

  test('a page with kana is a Japanese page', () {
    expect(looksJapanese(['こんにちは', '大丈夫']), isTrue);
    expect(looksJapanese(['你好', '大丈夫']), isFalse);
    expect(looksJapanese(const []), isFalse);
  });

  test('kanji only lines on a Japanese page are translated', () {
    // The bug this covers: 「大丈夫」 was taken for Chinese and left as is.
    expect(alreadyIn('大丈夫', zh), isTrue);
    expect(alreadyIn('大丈夫', zh, sourceIsJapanese: true), isFalse);
  });

  test('Chinese text on a Chinese page is still skipped', () {
    expect(alreadyIn('你好', zh), isTrue);
    expect(alreadyIn('你好', zh, sourceIsJapanese: false), isTrue);
  });

  test('English is always translated into Chinese', () {
    expect(alreadyIn('OK', zh), isFalse);
  });
}
