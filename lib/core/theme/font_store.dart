import 'dart:async';
import 'dart:io';
import 'dart:ui' show loadFontFromList;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../store/atomic_file.dart';
import 'app_fonts.dart';

final fontStoreProvider = Provider((_) => FontStore());

/// 样字由 Flutter 随包注册。完整字库仅在选用时下载，启动只恢复已选的本地文件。
class FontStore {
  FontStore({
    Future<Directory> Function()? directory,
    http.Client Function()? client,
    Future<void> Function(String, Uint8List)? register,
  }) : _directory = directory ?? getApplicationSupportDirectory,
       _client = client ?? http.Client.new,
       _register = register ?? _load;

  final Future<Directory> Function() _directory;
  final http.Client Function() _client;
  final Future<void> Function(String, Uint8List) _register;
  final _loaded = <AppFont>{};
  final _jobs = <AppFont, Future<void>>{};

  static Future<void> _load(String family, Uint8List data) =>
      loadFontFromList(data, fontFamily: family);

  Future<File> _file(AppFont font) async {
    final root = await _directory();
    return File(
      '${root.path}/ui_fonts/${font.family}-${font.digest.substring(0, 12)}',
    );
  }

  /// 菜单只查大小，不为预览读入整套字库。
  Future<bool> available(AppFont font) async {
    if (font == AppFont.system || _loaded.contains(font)) return true;
    final file = await _file(font);
    return await file.exists() && await file.length() == font.bytes;
  }

  Future<AppFonts> restore(AppFonts fonts) async {
    Future<AppFont> local(AppFont font) async {
      if (font == AppFont.system) return font;
      try {
        if (await _fromCache(font, await _file(font))) return font;
      } catch (_) {
        // 旧存档、本地文件损坏或不可读都不阻塞启动，不自动发起网络请求。
      }
      return AppFont.system;
    }

    final (chinese, english) = await (
      local(fonts.chinese),
      local(fonts.english),
    ).wait;
    return (chinese: chinese, english: english);
  }

  Future<void> ensure(AppFont font, {ValueChanged<double>? progress}) {
    if (font == AppFont.system || _loaded.contains(font)) return Future.value();
    return _jobs[font] ??= _install(font, progress).whenComplete(() {
      _jobs.remove(font);
    });
  }

  Future<bool> _fromCache(AppFont font, File file) async {
    if (_loaded.contains(font)) return true;
    if (!await file.exists()) return false;
    if (await file.length() == font.bytes) {
      final bytes = await file.readAsBytes();
      if (await compute(_digest, bytes) == font.digest) {
        await _register(font.family!, bytes);
        _loaded.add(font);
        return true;
      }
    }
    await file.delete();
    return false;
  }

  static String _digest(Uint8List bytes) => sha256.convert(bytes).toString();

  Future<void> _install(AppFont font, ValueChanged<double>? progress) async {
    final file = await _file(font);
    if (await _fromCache(font, file)) return;
    final client = _client();
    const timeout = Duration(seconds: 30);
    final bytes = Uint8List(font.bytes);
    var offset = 0;
    try {
      final response = await client
          .send(http.Request('GET', font.url))
          .timeout(timeout);
      if (response.statusCode != 200) {
        throw HttpException('HTTP ${response.statusCode}', uri: font.url);
      }
      await for (final chunk in response.stream.timeout(timeout)) {
        if (offset + chunk.length > bytes.length) {
          throw const FormatException('Font exceeds expected size');
        }
        bytes.setRange(offset, offset + chunk.length, chunk);
        offset += chunk.length;
        progress?.call(offset / bytes.length);
      }
    } finally {
      client.close();
    }
    if (offset != bytes.length ||
        await compute(_digest, bytes) != font.digest) {
      throw const FormatException('Font integrity check failed');
    }
    await writeBytesAtomic(file, bytes);
    await _register(font.family!, bytes);
    _loaded.add(font);
  }
}
