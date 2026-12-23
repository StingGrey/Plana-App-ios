import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:plana_app/core/store/app_stores.dart';
import 'package:plana_app/core/theme/app_theme.dart';
import 'package:plana_app/features/inpaint/censor_model_store.dart';
import 'package:plana_app/features/inpaint/inpaint_overlay.dart';

class _OfflineStore extends CensorModelStore {
  int attempts = 0;
  final download = Completer<String>();

  @override
  Future<bool> installed() async => false;

  @override
  Future<String> ensure({ValueChanged<int>? onBytes}) {
    attempts++;
    onBytes?.call((censorModelBytes + 1) ~/ 2);
    return download.future;
  }
}

void main() {
  testWidgets('进入打码不下载，点自动识别才显示进度，下载失败后仍可手动涂抹', (tester) async {
    final store = _OfflineStore();
    final bytes = File('assets/app_icon.png').readAsBytesSync();
    tester.view.physicalSize = const Size(420, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appStoresProvider.overrideWithValue(AppStores.ephemeral()),
          censorModelStoreProvider.overrideWithValue(store),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: InpaintOverlay(session: InpaintSession(imageBytes: bytes)),
          ),
        ),
      ),
    );
    // 原生图片解码完成才会播放面板的入场动画。
    for (
      var i = 0;
      i < 50 && find.text('打码').hitTestable().evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    await tester.tap(find.text('打码'));
    await tester.pumpAndSettle();
    final button = find.textContaining('自动识别 · 需下载');
    expect(button, findsOneWidget);
    expect(store.attempts, 0);
    await tester.tap(button);
    await tester.pump();
    expect(find.textContaining('正在下载打码模型 50%'), findsOneWidget);
    expect(store.attempts, 1);
    store.download.completeError(const SocketException('offline'));
    await tester.pumpAndSettle();
    expect(button, findsOneWidget);
    expect(find.textContaining('仍可手动涂抹'), findsOneWidget);
    await tester.dragFrom(const Offset(200, 300), const Offset(60, 40));
    await tester.pumpAndSettle();
    expect(find.text('保存'), findsOneWidget);
    expect(store.attempts, 1);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  });
}
