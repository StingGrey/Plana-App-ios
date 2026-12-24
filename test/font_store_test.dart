import 'dart:convert';
import 'dart:io';
import 'dart:ui' show loadFontFromList;

import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:plana_app/core/theme/app_fonts.dart';
import 'package:plana_app/core/theme/font_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('安装包只含可离线显示的预览字体，完整字库不在清单中', () async {
    final fonts =
        jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
    var total = 0;
    for (final f in AppFont.values.where((f) => f != AppFont.system)) {
      expect(fonts.where((e) => e['family'] == f.family), isEmpty);
      final entry = fonts.singleWhere((e) => e['family'] == f.previewFamily);
      final bytes = await rootBundle.load(
        entry['fonts'].single['asset'] as String,
      );
      total += bytes.lengthInBytes;
      expect(
        f.url.pathSegments.last,
        f == AppFont.openDyslexic
            ? 'OpenDyslexic-Regular.otf'
            : '${f.family}.ttf',
      );
    }
    expect(total, lessThan(100 * 1024));
  });

  test('OpenDyslexic 2.001 的离线样字和下载后正文在字号 18 下等宽', () async {
    const font = AppFont.openDyslexic;
    const source = 'assets/fonts/OpenDyslexic.otf';
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    expect(manifest.listAssets(), isNot(contains(source)));
    final root = await Directory.systemTemp.createTemp('plana_fonts_');
    addTearDown(() => root.delete(recursive: true));
    final store = FontStore(
      directory: () async => root,
      client: () => MockClient((request) async {
        expect(request.url.host, 'raw.githubusercontent.com');
        expect(request.url.path, startsWith('/antijingoist/open-dyslexic/'));
        return http.Response.bytes(await File(source).readAsBytes(), 200);
      }),
    );
    await store.ensure(font);
    final preview = await rootBundle.load(
      'assets/fonts/previews/PlanaSample05.otf',
    );
    await loadFontFromList(
      Uint8List.sublistView(preview),
      fontFamily: font.previewFamily,
    );

    double width(String? family) {
      final painter = TextPainter(
        text: TextSpan(
          text: 'Berry pudding',
          style: TextStyle(fontFamily: family, fontSize: 18),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      addTearDown(painter.dispose);
      return painter.width;
    }

    final body = width(font.family);
    expect(body, closeTo(132.9, 0.2));
    expect(width(font.previewFamily), closeTo(body, 0.01));
  });

  test('系统字体与启动恢复不联网，缓存损坏回退系统，重复请求合并，失败可重试', () async {
    final root = await Directory.systemTemp.createTemp('plana_fonts_');
    addTearDown(() => root.delete(recursive: true));
    const font = AppFont.openDyslexic;
    final corrupt = Uint8List(font.bytes);
    final dir = await Directory('${root.path}/ui_fonts').create();
    await File('${dir.path}/${font.family}-${font.digest.substring(0, 12)}')
        .writeAsBytes(corrupt);
    var requests = 0;
    var registered = 0;
    final store = FontStore(
      directory: () async => root,
      register: (family, data) async {
        registered++;
      },
      client: () => MockClient((request) async {
        expect(request.url, font.url);
        requests++;
        return switch (requests) {
          1 => http.Response('offline', 503),
          2 => http.Response.bytes(corrupt, 200),
          3 => http.Response.bytes(Uint8List(100), 200),
          _ => http.Response.bytes(Uint8List(font.bytes + 1), 200),
        };
      }),
    );
    await store.ensure(AppFont.system);
    expect(
      await store.restore((chinese: AppFont.maiyuan, english: font)),
      systemFonts,
    );
    expect(requests, 0);
    expect(await store.available(font), isFalse);
    final first = store.ensure(font);
    expect(store.ensure(font), same(first));
    await expectLater(first, throwsA(isA<HttpException>()));
    for (var i = 0; i < 3; i++) {
      await expectLater(store.ensure(font), throwsFormatException);
    }
    expect(requests, 4);
    expect(registered, 0);
    expect(dir.listSync(), isEmpty);
  });
}
