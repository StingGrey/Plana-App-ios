/// 朗读前的文字处理:Markdown 回复 → 念得出口的纯文本 → 按句切成一段段。
///
/// 念出来的只该是「人会读出来的话」:代码块(提示词、tag 串)整块跳过 —— 那是拿去复制的,
/// 念一串 `1girl, solo, long_hair` 只是噪音;链接只念文字、裸网址不念;标题井号、列表符号、
/// 加粗星号、表格竖线、emoji 一律去掉。
///
/// 切段是为了**开口快**:整段几百字一起合成要等好几秒,先把第一句送去,边放边合成下一段。
/// 第一段尽量短([splitForSpeech] 的 `first`),后面的段按各家单次上限([ttsMaxChars])装满。
library;

import 'tts_config.dart';

/// 各家单次请求的文字上限(按字符数,留了余量)。腾讯云最紧:中文 150 字。
int ttsMaxChars(TtsService s) => switch (s.format) {
  TtsFormat.tencent => 140,
  TtsFormat.dashscope => 500,
  TtsFormat.openai when s.model.startsWith('gpt-realtime') => 600,
  TtsFormat.gemini => 800,
  _ => 1000,
};

// 没收尾的代码块(回复写到一半)一路吞到结尾。Dart 的正则没有 \Z,用 $(?![\s\S])。
final _fence = RegExp(
  r'^ {0,3}(```|~~~)[^\n]*\n[\s\S]*?(?:^ {0,3}\1[ \t]*$|$(?![\s\S]))',
  multiLine: true,
);
final _image = RegExp(r'!\[[^\]]*\]\([^)]*\)');
final _link = RegExp(r'\[([^\]]+)\]\([^)]*\)');
final _url = RegExp(r'''https?://[^\s<>()\[\]"'，。！？]+''');
final _html = RegExp(r'</?[A-Za-z][^>]*>');
final _heading = RegExp(r'^ {0,3}#{1,6}\s+', multiLine: true);
final _quote = RegExp(r'^ {0,3}>\s?', multiLine: true);
final _bullet = RegExp(r'^\s*(?:[-*+•]|\d{1,3}[.)])\s+', multiLine: true);
final _rule = RegExp(r'^ {0,3}([-*_])(\s*\1){2,}\s*$', multiLine: true);
final _tableSep = RegExp(
  r'^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?\s*$',
  multiLine: true,
);
final _wordUnderscore = RegExp(r'(?<=[A-Za-z0-9])_(?=[A-Za-z0-9])');
final _marks = RegExp(r'[*_~`#|\\]');
final _emoji = RegExp(
  r'[\u{1F000}-\u{1FAFF}\u{2600}-\u{27BF}\u{2B00}-\u{2BFF}\u{FE0F}\u{200D}\u{20E3}]',
  unicode: true,
);
final _spaces = RegExp(r'[ \t\u3000]+');
final _blankLines = RegExp(r'\n{2,}');

/// Markdown 回复 → 念得出口的纯文本。段落之间留一个换行(切段时当句末)。
String speakableText(String markdown) {
  var t = markdown.replaceAll('\r\n', '\n');
  t = t.replaceAll(_fence, '\n');
  t = t.replaceAll(_image, '');
  t = t.replaceAllMapped(_link, (m) => m[1]!);
  t = t.replaceAll(_url, '');
  t = t.replaceAll(_html, '');
  t = t.replaceAll(_rule, '');
  t = t.replaceAll(_tableSep, '');
  t = t.replaceAll(_heading, '');
  t = t.replaceAll(_quote, '');
  t = t.replaceAll(_bullet, '');
  // 表格一行的几格之间念出停顿
  t = t
      .split('\n')
      .map((line) {
        final l = line.trim();
        if (l.startsWith('|') && l.endsWith('|') && l.length > 1) {
          return l
              .substring(1, l.length - 1)
              .split('|')
              .map((c) => c.trim())
              .where((c) => c.isNotEmpty)
              .join('，');
        }
        return line;
      })
      .join('\n');
  // long_hair → long hair:tag 里的下划线念成空格
  t = t.replaceAll(_wordUnderscore, ' ');
  t = t.replaceAll(_marks, '');
  t = t.replaceAll(_emoji, '');
  t = t.replaceAll(_spaces, ' ');
  t = t.split('\n').map((l) => l.trim()).join('\n');
  t = t.replaceAll(_blankLines, '\n');
  return t.trim();
}

/// 句末:中文的句号问号叹号分号省略号、英文后面跟空白的 `.!?;`、换行。
final _sentence = RegExp(
  r'[^。！？；…\n]*?(?:[。！？；…]+[”’」』）)]*|[.!?;]+[”’"\x27)]*(?=\s|$)|\n|$)',
);

/// 句中可以断开的地方(一句太长、装不进一段时用)。
final _clause = RegExp(r'[^，、,：:]*[，、,：:]?');

/// 按句切成一段段:每段不超过 [max] 个字;第一段尽量不超过 [first],开口快。
/// 一句本身就超长的先按逗号断,还不行就硬切。
List<String> splitForSpeech(String text, {int max = 1000, int first = 90}) {
  final out = <String>[];
  final buf = StringBuffer();
  int limit() => out.isEmpty ? (first < max ? first : max) : max;

  void flush() {
    final s = buf.toString().trim();
    buf.clear();
    if (s.isNotEmpty) out.add(s);
  }

  void add(String piece) {
    final p = piece.trim();
    if (p.isEmpty) return;
    if (buf.isNotEmpty && buf.length + p.length + 1 > limit()) flush();
    if (p.length <= limit()) {
      if (buf.isNotEmpty && !_cjkEnd(buf.toString())) buf.write(' ');
      buf.write(p);
      return;
    }
    // 一句装不下:先按逗号断
    final clauses = [
      for (final m in _clause.allMatches(p))
        if (m[0]!.trim().isNotEmpty) m[0]!.trim(),
    ];
    if (clauses.length > 1) {
      for (final c in clauses) {
        add(c);
      }
      return;
    }
    // 连逗号都没有:硬切
    var rest = p;
    while (rest.isNotEmpty) {
      flush();
      final n = limit();
      final cut = rest.length <= n ? rest.length : n;
      buf.write(rest.substring(0, cut));
      rest = rest.substring(cut);
    }
  }

  for (final m in _sentence.allMatches(text)) {
    final s = m[0]!;
    if (s.trim().isEmpty) continue;
    add(s);
  }
  flush();
  return out;
}

/// 末尾是中日文字符或全角标点:接下一句时不补空格。
bool _cjkEnd(String s) {
  if (s.isEmpty) return true;
  final c = s.codeUnitAt(s.length - 1);
  return c >= 0x2E80;
}
