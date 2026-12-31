import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:plana_app/core/store/app_stores.dart';
import 'package:plana_app/features/gallery/gallery_state.dart';

/// 1×1 PNG,够走完落盘/读回这一整程。
final _png = Uint8List.fromList(const [
  137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, //
  0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, 137, //
  0, 0, 0, 10, 73, 68, 65, 84, 120, 156, 99, 0, 1, 0, 0, 5, 0, 1, //
  13, 10, 45, 180, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130,
]);

Future<void> _until(Future<bool> Function() cond) async {
  for (var i = 0; i < 200; i++) {
    if (await cond()) return;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  fail('等待条件超时');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('批次内位置要落盘:seed 一样,靠 batchIndex 区分,不存就再也复现不出来', () async {
    final root = await Directory.systemTemp.createTemp('plana_batch');
    addTearDown(() async {
      try {
        await root.delete(recursive: true);
      } catch (_) {}
    });

    final stores1 = await AppStores.open(rootOverride: root);
    final c1 = ProviderContainer(
      overrides: [appStoresProvider.overrideWithValue(stores1)],
    );
    addTearDown(c1.dispose);

    final gal = c1.read(galleryProvider.notifier);
    // 一批 4 张:同一个 seed,位置 0..3
    final ids = [
      for (var i = 0; i < 4; i++)
        gal
            .addResult(
              bytes: _png,
              width: 8,
              height: 8,
              seed: 777,
              batchIndex: i,
              select: i == 0,
            )
            .id,
    ];
    // 单张生成:不写这个键
    final single = gal.addResult(bytes: _png, width: 8, height: 8, seed: 5);
    expect(single.batchIndex, -1);

    stores1.flushNow();
    final indexFile = File('${root.path}/gallery/index.json');
    await _until(() async => indexFile.exists());

    final stores2 = await AppStores.open(rootOverride: root);
    final back = {for (final r in stores2.gallery.initialResults) r.id: r};
    for (var i = 0; i < 4; i++) {
      expect(back[ids[i]]!.seed, 777);
      expect(back[ids[i]]!.batchIndex, i, reason: '第 $i 张的位置读回来要还是 $i');
    }
    expect(back[single.id]!.batchIndex, -1, reason: '老记录/单张一律 -1');
  });
}
