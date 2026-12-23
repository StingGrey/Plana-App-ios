import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

String _digest(Uint8List bytes) => sha256.convert(bytes).toString();

Future<bool> matchesDigest(Uint8List bytes, String digest) async =>
    await compute(_digest, bytes) == digest;

/// 固定版本的小型资源。只按已知长度分配内存，完整校验后才交给调用方。
/// 客户端由调用方管理，便于同一模型的多个文件共用连接。
Future<Uint8List> downloadVerifiedBytes(
  http.Client client,
  Uri uri, {
  required int size,
  required String digest,
  ValueChanged<int>? onBytes,
  Duration timeout = const Duration(seconds: 30),
}) async {
  final response = await client.send(http.Request('GET', uri)).timeout(timeout);
  if (response.statusCode != 200) {
    throw HttpException('HTTP ${response.statusCode}', uri: uri);
  }
  final bytes = Uint8List(size);
  var offset = 0;
  await for (final chunk in response.stream.timeout(timeout)) {
    if (offset + chunk.length > size) {
      throw const FormatException('Resource exceeds expected size');
    }
    bytes.setRange(offset, offset + chunk.length, chunk);
    offset += chunk.length;
    onBytes?.call(offset);
  }
  if (offset != size || !await matchesDigest(bytes, digest)) {
    throw const FormatException('Resource integrity check failed');
  }
  return bytes;
}
