/// 在仓库根目录执行 dart run tool/build_t5_vocab.dart。
/// 原始 web 词表不改动，包内只保留 NaiT5Tokenizer 实际读取的字段。
library;

import 'dart:convert';
import 'dart:io';

void main() {
  final source = File('assets/t5_tokenizer.json');
  final data = jsonDecode(source.readAsStringSync()) as Map<String, dynamic>;
  final model = data['model'] as Map<String, dynamic>;
  final compact = {
    'model': {'vocab': model['vocab'], 'unk_id': model['unk_id']},
    'added_tokens': [
      for (final token in data['added_tokens'] as List)
        {'content': token['content'], 'id': token['id']},
    ],
  };
  final output = File('assets/t5_vocab.json.gz');
  output.writeAsBytesSync(gzip.encode(utf8.encode(jsonEncode(compact))));
  stdout.writeln('${source.lengthSync()} -> ${output.lengthSync()} bytes');
}
