import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plana_app/core/store/app_stores.dart';
import 'package:plana_app/core/store/storage_stats.dart';
import 'package:plana_app/features/profile/storage_page.dart';
import 'package:plana_app/l10n/l10n.dart';

Future<void> _deleteDir(Directory dir) async {
  for (var i = 0; i < 10; i++) {
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
      return;
    } catch (_) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory root;
  late Directory supDir;
  late Directory tmpDir;
  late Directory docsDir;

  setUp(() {
    root = Directory.systemTemp.createTempSync('plana_retired_upscale_test');
    supDir = Directory('${root.path}/support')..createSync();
    tmpDir = Directory('${root.path}/temp')..createSync();
    docsDir = Directory('${root.path}/docs')..createSync();
    lastStorageReport = null;
    messenger.setMockMethodCallHandler(pathProviderChannel, (call) async {
      return switch (call.method) {
        'getApplicationSupportDirectory' => supDir.path,
        'getTemporaryDirectory' => tmpDir.path,
        'getApplicationDocumentsDirectory' => docsDir.path,
        _ => supDir.path,
      };
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(pathProviderChannel, null);
    lastStorageReport = null;
    await _deleteDir(root);
  });

  test('clearRetiredUpscaleModels 只清支持目录顶层遗留模型文件，不碰 blobs 与正常文件', () async {
    final legacyFiles = [
      File('${supDir.path}/upscayl-lite-4x.bin'),
      File('${supDir.path}/upscayl-lite-4x.param'),
      File('${supDir.path}/digital-art-4x.bin'),
      File('${supDir.path}/digital-art-4x.param'),
      File('${supDir.path}/digital-art-4x.bin.tmp'),
      File('${supDir.path}/upscayl-lite-4x.param.tmp'),
    ];
    for (final f in legacyFiles) {
      f.writeAsBytesSync([1, 2, 3, 4]);
    }
    final keepSettings = File('${supDir.path}/settings.json')
      ..writeAsStringSync('{}');
    final blobsDir = Directory('${supDir.path}/blobs')..createSync();
    final keepBlob = File('${blobsDir.path}/abcdef.bin')
      ..writeAsBytesSync([9, 8, 7]);

    await clearRetiredUpscaleModels(root: supDir);

    for (final f in legacyFiles) {
      expect(f.existsSync(), isFalse, reason: f.path);
    }
    expect(keepSettings.existsSync(), isTrue);
    expect(keepBlob.existsSync(), isTrue);
  });

  test('AppStores.clearRetiredFiles 启动清理遗留超分模型与旧角色库缓存', () async {
    final modelBin = File('${supDir.path}/digital-art-4x.bin')
      ..writeAsBytesSync([1, 2, 3]);
    final modelParam = File('${supDir.path}/digital-art-4x.param')
      ..writeAsStringSync('param');
    final roleLexicon = File('${supDir.path}/role_tag_mapping.json')
      ..writeAsStringSync('{}');
    final stores = await AppStores.open(rootOverride: supDir);
    final blobHash = await stores.blobs.put(Uint8List.fromList([4, 5, 6]));

    await stores.clearRetiredFiles();

    expect(modelBin.existsSync(), isFalse);
    expect(modelParam.existsSync(), isFalse);
    expect(roleLexicon.existsSync(), isFalse);
    expect(await stores.blobs.get(blobHash), equals([4, 5, 6]));
  });

  // iOS 移植版的「超分模型」一组是本地 Core ML 超分按需下载的模型(upscale_models/),
  // 开机清理只按上游旧模型白名单删顶层文件,不能碰到它们;存储页照常列出、由用户点删。
  Directory makeCoreMlModel() {
    final pkg = Directory(
      '${supDir.path}/upscale_models/waifu2x-12345678/waifu2x.mlpackage',
    )..createSync(recursive: true);
    File('${pkg.path}/Manifest.json').writeAsStringSync('{"v":1}');
    return pkg;
  }

  test('开机清理不碰下载的 Core ML 超分模型，scanStorage 照常计入 models', () async {
    final pkg = makeCoreMlModel();
    File('${supDir.path}/digital-art-4x.bin').writeAsBytesSync([1, 2, 3]);

    await clearRetiredUpscaleModels(root: supDir);

    expect(File('${pkg.path}/Manifest.json').existsSync(), isTrue);
    expect(File('${supDir.path}/digital-art-4x.bin').existsSync(), isFalse);
    final rep = await scanStorage();
    expect(rep['models']?.bytes, greaterThan(0));
  });

  testWidgets('StoragePage 的超分模型一行不再标「遗留」', (tester) async {
    makeCoreMlModel();
    final stores = await tester.runAsync(
      () => AppStores.open(rootOverride: supDir),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appStoresProvider.overrideWithValue(stores!)],
        child: MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: kSupportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: const StoragePage(),
        ),
      ),
    );
    await tester.runAsync(() async {
      for (var i = 0; i < 40 && lastStorageReport == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });
    await tester.pump();
    await tester.pump();

    expect(lastStorageReport, isNotNull);
    expect(find.text('超分模型'), findsWidgets);
    expect(find.byIcon(Icons.hd_outlined), findsWidgets);
    expect(find.textContaining('遗留'), findsNothing);
  });
}
