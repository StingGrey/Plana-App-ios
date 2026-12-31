import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/net/backend_client.dart';
import '../../core/store/atomic_file.dart';
import 'tag_library.dart';

/// 本机预览图的 sha256 缓存(`<support>/tag_preview_hashes.json`):路径 → [大小, 修改时间毫秒, sha]。
/// 预览文件落盘后不再改写,大小和修改时间都没变就不重算。
class PreviewHashes {
  PreviewHashes._(this._file, this._map);

  final File _file;
  final Map<String, (int, int, String)> _map;
  var _dirty = false;

  static Future<PreviewHashes> open() async {
    final sup = await getApplicationSupportDirectory();
    final f = File('${sup.path}/tag_preview_hashes.json');
    final map = <String, (int, int, String)>{};
    try {
      final j = jsonDecode(await f.readAsString());
      if (j is Map) {
        for (final e in j.entries) {
          if (e.value case [final int size, final int ms, final String sha]) {
            map['${e.key}'] = (size, ms, sha);
          }
        }
      }
    } catch (_) {} // 没有或坏了:按空的重算
    return PreviewHashes._(f, map);
  }

  /// 文件内容的 sha256;文件不在返回 null。
  Future<String?> shaOf(String path) async {
    final st = await File(path).stat();
    if (st.type != FileSystemEntityType.file) return null;
    final ms = st.modified.millisecondsSinceEpoch;
    final hit = _map[path];
    if (hit != null && hit.$1 == st.size && hit.$2 == ms) return hit.$3;
    final sha = await Isolate.run(
      () => sha256.convert(File(path).readAsBytesSync()).toString(),
    );
    _map[path] = (st.size, ms, sha);
    _dirty = true;
    return sha;
  }

  /// 一批文件里没算过的,在后台 isolate 里一次算完(之后 [shaOf] 直接命中)。
  Future<void> prime(
    List<String> paths, {
    void Function(int done, int total)? onProgress,
  }) async {
    final miss = <String>[];
    final stats = <String, (int, int)>{};
    for (final p in paths) {
      try {
        final st = await File(p).stat();
        if (st.type != FileSystemEntityType.file) continue;
        final ms = st.modified.millisecondsSinceEpoch;
        final hit = _map[p];
        if (hit != null && hit.$1 == st.size && hit.$2 == ms) continue;
        miss.add(p);
        stats[p] = (st.size, ms);
      } catch (_) {}
    }
    const chunk = 64;
    for (var i = 0; i < miss.length; i += chunk) {
      final part = miss.sublist(i, math.min(i + chunk, miss.length));
      final shas = await _shaOfFilesInIsolate(part);
      for (var k = 0; k < part.length; k++) {
        final sha = shas[k];
        if (sha == null) continue;
        final st = stats[part[k]]!;
        _map[part[k]] = (st.$1, st.$2, sha);
        _dirty = true;
      }
      onProgress?.call(math.min(i + chunk, miss.length), miss.length);
    }
  }

  /// 记下刚落盘的文件(内容已知是 [sha])。
  Future<void> remember(String path, String sha) async {
    final st = await File(path).stat();
    _map[path] = (st.size, st.modified.millisecondsSinceEpoch, sha);
    _dirty = true;
  }

  /// 内容是 [sha] 的一个本机文件(缓存里记过、且还在);没有返回 null。
  String? pathOf(String sha) {
    for (final e in _map.entries) {
      if (e.value.$3 == sha && File(e.key).existsSync()) return e.key;
    }
    return null;
  }

  /// 落盘,顺手去掉已经不在的文件。
  Future<void> save() async {
    final gone = await _missingInIsolate(_map.keys.toList());
    if (!_dirty && gone.isEmpty) return;
    gone.forEach(_map.remove);
    try {
      await writeStringAtomic(
        _file,
        jsonEncode({
          for (final e in _map.entries)
            e.key: [e.value.$1, e.value.$2, e.value.$3],
        }),
      );
      _dirty = false;
    } catch (_) {} // 下次重算,不影响备份本身
  }
}

Future<List<String?>> _shaOfFilesInIsolate(List<String> paths) => Isolate.run(
  () => [
    for (final p in paths)
      () {
        try {
          return sha256.convert(File(p).readAsBytesSync()).toString();
        } catch (_) {
          return null;
        }
      }(),
  ],
);

Future<List<String>> _missingInIsolate(List<String> paths) => Isolate.run(
  () => [
    for (final p in paths)
      if (!File(p).existsSync()) p,
  ],
);

final tagCloudBackupProvider = Provider<TagCloudBackup>(TagCloudBackup.new);

/// 从备份或本机已有图片恢复预览，兼容旧备份中的公开预览地址。
class TagCloudBackup {
  TagCloudBackup(this.ref);

  final Ref ref;

  BackendClient get _client => ref.read(backendClientProvider);

  /// 给 [TagLibrary.mergeBackup] 用的云端预览解析:本地同条目里内容相同的那张直接沿用,
  /// [source](本地备份包、云端硬盘)里有的、本机别处有的拷一份,都没有才尝试从旧版备份的公开地址
  /// 下载;下载失败退成网址。
  /// [onEach] 每解析一张调一次。
  Future<T> withResolver<T>(
    Future<T> Function(PreviewResolver resolve) body, {
    void Function()? onEach,
    bool strictSource = false,
    FutureOr<Uint8List?> Function(String sha)? source,
  }) async {
    final hashes = await PreviewHashes.open();
    Future<String> resolve(
      String sha,
      String entryId,
      int index,
      List<String> localPaths,
    ) async {
      onEach?.call();
      for (final p in localPaths) {
        if (p.startsWith('http')) continue;
        try {
          if (await hashes.shaOf(p) == sha) return p;
        } catch (_) {}
      }
      if (strictSource) {
        final data = await source!(sha);
        if (data == null || sha256.convert(data).toString() != sha) {
          throw const FormatException('Missing or invalid Drive preview');
        }
        final path = await TagLibrary.savePreviewBytes(entryId, index, data);
        await hashes.remember(path, sha);
        return path;
      }
      Uint8List? bytes;
      try {
        bytes = await source?.call(sha);
      } catch (_) {} // 取不到:往下找
      if (bytes == null) {
        if (hashes.pathOf(sha) case final String known) {
          try {
            bytes = await File(known).readAsBytes();
          } catch (_) {}
        }
      }
      try {
        bytes ??= await _client.fetchTagPreview(sha);
        final path = await TagLibrary.savePreviewBytes(entryId, index, bytes);
        await hashes.remember(path, sha);
        return path;
      } catch (_) {
        return _client.tagPreviewUrl(sha);
      }
    }

    try {
      return await body(resolve);
    } finally {
      await hashes.save();
    }
  }
}
