import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:plana_app/core/store/storage_stats.dart';
import 'package:plana_app/features/inpaint/censor_model_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('安装包不再内置打码模型', () async {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    expect(
      manifest.listAssets().where((p) => p.contains('censor_n.mlpackage')),
      isEmpty,
    );
  });

  late Directory root;
  late Directory cache;
  late List<Uri> requests;
  late CensorModelStore store;

  // 使用仓库原始模型做完整性基准，测试期间不连接 GitHub。
  const source = 'assets/models/censor_n.mlpackage/';
  CensorModelStore makeStore({bool corrupt = false, bool offline = false}) {
    return CensorModelStore(
      support: () async => root,
      cache: () async => cache,
      client: () => MockClient((req) async {
        requests.add(req.url);
        expect(req.method, 'GET');
        expect(req.bodyBytes, isEmpty);
        expect(req.url.host, 'raw.githubusercontent.com');
        expect(req.url.query, isEmpty);
        expect(req.url.path, contains(source));
        if (offline) return http.Response('unavailable', 503);
        final path = req.url.path.substring(req.url.path.indexOf(source));
        final data = await File(path).readAsBytes();
        if (corrupt && path.endsWith('weight.bin')) data[0] ^= 1;
        return http.Response.bytes(data, 200);
      }),
    );
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('plana-censor-');
    cache = Directory('${root.path}/cache');
    requests = [];
    store = makeStore();
  });
  tearDown(() => root.delete(recursive: true));

  test('查询不联网，首次并发安装只下一份，重启后断网仍可使用原版模型', () async {
    expect(await store.installed(), isFalse);
    expect(requests, isEmpty);
    final progress = <int>[];
    final paths = await Future.wait([
      store.ensure(onBytes: progress.add),
      store.ensure(),
    ]);
    expect(progress.first, 0);
    expect(progress.last, censorModelBytes);
    expect(progress, orderedEquals(progress.toList()..sort()));
    expect(paths.toSet(), hasLength(1));
    expect(requests, hasLength(3));
    expect(paths.first, endsWith('.mlpackage'));
    for (final uri in requests) {
      final name = uri.path.split(source).last;
      final file = File('${paths.first}/$name');
      expect(await file.exists(), isTrue);
      expect(await file.length(), File('$source$name').lengthSync());
    }
    expect(await store.installed(), isTrue);
    expect(await makeStore(offline: true).ensure(), paths.first);
    expect(requests, hasLength(3));
  });

  test('权重损坏不安装，失败可重试，本地同长度损坏可重新下载', () async {
    final broken = makeStore(corrupt: true);
    await expectLater(broken.ensure(), throwsFormatException);
    expect(await broken.installed(), isFalse);
    expect(Directory('${root.path}/$kCensorModelsDir').listSync(), isEmpty);
    await expectLater(
      makeStore(offline: true).ensure(),
      throwsA(isA<HttpException>()),
    );
    final path = await store.ensure();
    final f = File('$path/Manifest.json');
    final data = await f.readAsBytes();
    data[0] ^= 1;
    await f.writeAsBytes(data);
    requests.clear();
    expect(await store.ensure(), path);
    expect(requests, hasLength(3));
    expect(
      await f.readAsBytes(),
      File('${source}Manifest.json').readAsBytesSync(),
    );
  });

  test('存储管理清理原包与已编译缓存，保留超分模型', () async {
    await store.ensure();
    final compiled = await Directory(
      '${cache.path}/$kCensorCompiledDir/censor_n-v.mlmodelc',
    ).create(recursive: true);
    final other = await Directory('${cache.path}/coreml-upscale').create();
    final upscale = await Directory('${root.path}/upscale_models').create();
    await store.clear();
    expect(await store.installed(), isFalse);
    expect(await compiled.exists(), isFalse);
    expect(await other.exists(), isTrue);
    expect(await upscale.exists(), isTrue);
  });
}
