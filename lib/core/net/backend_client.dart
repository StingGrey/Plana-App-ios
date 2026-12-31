import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import 'backend_config.dart';
import 'backend_http.dart';

/// 后端请求失败(网络/非 2xx/格式)。`message` 为可直接展示的人类可读文案。
class BackendException implements Exception {
  BackendException(this.message, {this.status});
  final String message;
  final int? status;

  @override
  String toString() => message;
}

class BackendClient {
  BackendClient(this.baseUrl);

  /// 形如 `http://host:8765`,末尾无斜杠。
  final String baseUrl;

  /// 首次请求时取定,见 [backendHttpClient]。
  late final http.Client _http = backendHttpClient();

  static const _timeout = Duration(seconds: 15);
  Future<Map<String, dynamic>> _getJson(String path) async {
    if (baseUrl.isEmpty) throw BackendException('未配置后端地址');
    final http.Response resp;
    try {
      resp = await _http
          .get(
            Uri.parse('$baseUrl/api$path'),
            headers: {'Content-Type': 'application/json'},
          )
          .timeout(_timeout);
    } on TimeoutException {
      throw BackendException('连接后端超时,请检查地址与网络');
    } catch (_) {
      throw BackendException('无法连接后端,请检查地址与网络');
    }

    // 大响应在后台解析
    if (resp.statusCode >= 200 &&
        resp.statusCode < 300 &&
        resp.bodyBytes.length > 256 * 1024) {
      try {
        final j = await _jsonOfBytesInIsolate(resp.bodyBytes);
        if (j is Map<String, dynamic>) return j;
      } catch (_) {}
      throw BackendException('后端返回格式异常');
    }
    return _decode(resp);
  }

  /// 响应体 → JSON 对象;非 2xx 抛 [BackendException](优先用 body 里的 detail)。
  Map<String, dynamic> _decode(http.Response resp) {
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      var detail = '请求失败(${resp.statusCode})';
      try {
        final j = jsonDecode(utf8.decode(resp.bodyBytes));
        if (j is Map) {
          if (j['detail'] is String) detail = j['detail'] as String;
        }
      } catch (_) {}
      throw BackendException(detail, status: resp.statusCode);
    }

    try {
      final j = jsonDecode(utf8.decode(resp.bodyBytes));
      if (j is Map<String, dynamic>) return j;
    } catch (_) {}
    throw BackendException('后端返回格式异常');
  }

  Future<Map<String, dynamic>> getNaiStatus() => _getJson('/nai-status');

  /// 旧备份中通过哈希引用的公开预览图。
  String tagPreviewUrl(String sha) => '$baseUrl/api/user-tag-previews/$sha';

  /// 取一张云端预览图。
  Future<Uint8List> fetchTagPreview(String sha) async {
    if (baseUrl.isEmpty) throw BackendException('未配置后端地址');
    final http.Response resp;
    try {
      resp = await _http
          .get(Uri.parse(tagPreviewUrl(sha)))
          .timeout(const Duration(seconds: 60));
    } on TimeoutException {
      throw BackendException('取预览图超时,请检查网络');
    } catch (_) {
      throw BackendException('取预览图失败,请检查网络');
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw BackendException(
        '取预览图失败(${resp.statusCode})',
        status: resp.statusCode,
      );
    }
    return resp.bodyBytes;
  }
}

/// 用当前后端基址构造 client(基址变更自动重建)。
final backendClientProvider = Provider<BackendClient>((ref) {
  final base = ref.watch(backendBaseProvider).value ?? '';
  return BackendClient(base);
});

/// 字节直接解成 JSON(UTF-8 解码与 JSON 解析融成一步):不先拼出一个几十 MB 的
/// String —— 带中文时那是两字节一字符,峰值内存再翻一倍。
Future<Object?> _jsonOfBytesInIsolate(Uint8List bytes) =>
    Isolate.run(() => utf8.decoder.fuse(json.decoder).convert(bytes));
