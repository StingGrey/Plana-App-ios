import 'package:flutter_test/flutter_test.dart';
import 'package:plana_app/features/assistant/tts/tts_config.dart';
import 'package:plana_app/features/assistant/tts/tts_text.dart';

void main() {
  group('speakableText', () {
    test('代码块整块跳过,没收尾的也吞到结尾', () {
      const md =
          '给你一版提示词:\n\n```\n1girl, solo, long_hair\n```\n\n喜欢的话直接导入。\n\n```text\n半截';
      expect(speakableText(md), '给你一版提示词:\n喜欢的话直接导入。');
    });

    test('标题、列表、加粗、引用、链接、裸网址、表情都去掉', () {
      const md = '''
## 小结
- **光影**:逆光 ✨
1. 角色 [Plana](https://example.com/a) 的设定
> 见 https://danbooru.donmai.us/posts?tags=x 。
''';
      expect(speakableText(md), '小结\n光影:逆光\n角色 Plana 的设定\n见 。');
    });

    test('tag 里的下划线念成空格,表格一行念成逗号隔开', () {
      const md = '| 名字 | 说明 |\n|---|---|\n| long_hair | 长发 |';
      expect(speakableText(md), '名字，说明\nlong hair，长发');
    });

    test('纯代码的回复清完是空的', () {
      expect(speakableText('```\nmasterpiece\n```'), '');
    });
  });

  group('splitForSpeech', () {
    test('按句切,第一段短一点,开口快', () {
      final text = List.filled(30, '这是一句话。').join();
      final parts = splitForSpeech(text, max: 60, first: 20);
      expect(parts.first.length, lessThanOrEqualTo(20));
      expect(parts.every((p) => p.length <= 60), isTrue);
      expect(parts.join(), text);
    });

    test('英文句子之间补空格,不在缩写的点上断', () {
      final parts = splitForSpeech(
        'Hello there. This is v1.2 ok! Next one?',
        max: 20,
        first: 20,
      );
      expect(parts, ['Hello there.', 'This is v1.2 ok!', 'Next one?']);
    });

    test('一句超长先按逗号断,还不行硬切', () {
      final long = '${'甲' * 30}，${'乙' * 30}，${'丙' * 30}。';
      final parts = splitForSpeech(long, max: 40, first: 40);
      expect(parts.every((p) => p.length <= 40), isTrue);
      expect(parts.join(), long);

      final noComma = '字' * 95;
      final cut = splitForSpeech(noComma, max: 40, first: 40);
      expect(cut.map((p) => p.length), [40, 40, 15]);
    });

    test('句末的叹号问号不会把字吞掉', () {
      final parts = splitForSpeech('Wow!x 好的!? 嗯', max: 100, first: 100);
      expect(parts.join(' '), 'Wow!x 好的!? 嗯');
    });

    test('换行当句末', () {
      final parts = splitForSpeech('第一行\n第二行', max: 4, first: 4);
      expect(parts, ['第一行', '第二行']);
    });
  });

  test('各家单次上限', () {
    expect(
      ttsMaxChars(const TtsService(id: 'a', format: TtsFormat.tencent)),
      140,
    );
    expect(
      ttsMaxChars(
        const TtsService(
          id: 'a',
          format: TtsFormat.openai,
          model: 'gpt-realtime-2.1-mini',
        ),
      ),
      200,
    );
    expect(
      ttsMaxChars(
        const TtsService(id: 'a', format: TtsFormat.openai, model: 'tts-1'),
      ),
      300,
    );
  });

  test('段长从短到长翻倍,到封顶为止', () {
    final text = List.filled(80, '一二三四五六七八九。').join();
    final parts = splitForSpeech(text, max: 100, first: 20);
    expect(parts.take(4).map((p) => p.length), [20, 40, 80, 100]);
    expect(parts.skip(3).every((p) => p.length <= 100), isTrue);
    expect(parts.join(), text);
  });
}
