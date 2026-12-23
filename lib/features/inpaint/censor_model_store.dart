import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../../core/net/verified_download.dart';
import '../../core/store/storage_stats.dart'
    show kCensorModelsDir, kCensorCompiledDir;

final censorModelStoreProvider = Provider((_) => CensorModelStore());

/// 只查本地状态。进入打码面板和手动涂抹都不下载模型。
final censorModelInstalledProvider = FutureProvider.autoDispose<bool>(
  (ref) => ref.watch(censorModelStoreProvider).installed(),
);

// 固定到原随包模型所在提交。换模型须同步更新三个文件的长度和 SHA-256。
const _revision = 'aee4281b5dda106d4ae85135feeb963b414a23aa';
const _files = [
  (
    path: 'Manifest.json',
    size: 617,
    hash: 'd1fad9ef2eb4323118744a3a9f2700fa00bfe01d03091c18565c83a119c0134f',
  ),
  (
    path: 'Data/com.apple.CoreML/model.mlmodel',
    size: 118516,
    hash: '81cfdf013e876e2dd5e63da5176370f4879bdeae7ba4d5670ddef2c26b7a5308',
  ),
  (
    path: 'Data/com.apple.CoreML/weights/weight.bin',
    size: 6071136,
    hash: 'e845ea3b030d023ad589e4d90e903c8e44f640090f69d1eb6de4599f9e61c3f6',
  ),
];

final censorModelBytes = _files.fold<int>(0, (sum, f) => sum + f.size);

bool _validPackage(String path) {
  for (final f in _files) {
    final file = File('$path/${f.path}');
    if (!file.existsSync() ||
        file.lengthSync() != f.size ||
        sha256.convert(file.readAsBytesSync()).toString() != f.hash) {
      return false;
    }
  }
  return true;
}

/// 一个 Core ML 包包含清单、模型和权重。三个文件都通过校验后才原子移入正式目录。
class CensorModelStore {
  CensorModelStore({
    Future<Directory> Function()? support,
    Future<Directory> Function()? cache,
    http.Client Function()? client,
  }) : _support = support ?? getApplicationSupportDirectory,
       _cache = cache ?? getTemporaryDirectory,
       _client = client ?? http.Client.new;

  final Future<Directory> Function() _support;
  final Future<Directory> Function() _cache;
  final http.Client Function() _client;
  Future<String>? _inflight;
  final _listeners = <ValueChanged<int>>{};

  Future<Directory> _root() async =>
      Directory('${(await _support()).path}/$kCensorModelsDir');

  Directory _package(Directory root) =>
      Directory('${root.path}/censor_n-$_revision.mlpackage');

  Future<bool> installed() async {
    final dir = _package(await _root());
    if (!await dir.exists()) return false;
    for (final f in _files) {
      final file = File('${dir.path}/${f.path}');
      if (!await file.exists() || await file.length() != f.size) return false;
    }
    return true;
  }

  Future<String> ensure({ValueChanged<int>? onBytes}) async {
    if (onBytes != null) _listeners.add(onBytes);
    try {
      return await (_inflight ??= _ensure().whenComplete(
        () => _inflight = null,
      ));
    } finally {
      _listeners.remove(onBytes);
    }
  }

  Future<String> _ensure() async {
    final root = await _root();
    final dest = _package(root);
    if (await dest.exists()) {
      if (await compute(_validPackage, dest.path)) return dest.path;
      await dest.delete(recursive: true);
    }
    await root.create(recursive: true);
    // 强制退出可能留下未完成的临时目录，单一下载任务重试时再回收。
    await for (final entry in root.list(followLinks: false)) {
      if (entry is Directory &&
          entry.path.startsWith('${root.path}/.download-')) {
        await entry.delete(recursive: true);
      }
    }
    final tmp = await root.createTemp('.download-');
    http.Client? client;
    try {
      client = _client();
      var received = 0;
      void report(int n) {
        for (final listener in _listeners) {
          listener(received + n);
        }
      }

      report(0);
      for (final f in _files) {
        final uri = Uri.https(
          'raw.githubusercontent.com',
          '/StingGrey/Plana-App-ios/$_revision/assets/models/censor_n.mlpackage/${f.path}',
        );
        final bytes = await downloadVerifiedBytes(
          client,
          uri,
          size: f.size,
          digest: f.hash,
          onBytes: report,
        );
        final file = File('${tmp.path}/${f.path}');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes, flush: true);
        received += f.size;
      }
      await tmp.rename(dest.path);
      return dest.path;
    } finally {
      client?.close();
      if (await tmp.exists()) await tmp.delete(recursive: true);
    }
  }

  /// 只清理打码模型和它在 iOS 上编译的缓存，不影响本地超分。
  Future<void> clear() async {
    try {
      await _inflight;
    } catch (_) {
      // 下载失败也可以清掉旧缓存。
    }
    final root = await _root();
    final compiled = Directory('${(await _cache()).path}/$kCensorCompiledDir');
    for (final dir in [root, compiled]) {
      if (await dir.exists()) await dir.delete(recursive: true);
    }
  }
}
