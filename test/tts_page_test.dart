import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plana_app/features/assistant/tts/tts_config.dart';
import 'package:plana_app/features/assistant/tts/tts_page.dart';
import 'package:plana_app/features/assistant/tts/tts_player.dart';
import 'package:plana_app/features/assistant/widgets/speak_button.dart';
import 'package:plana_app/l10n/app_localizations.dart';

/// 不接对话、不出声的播放器:只记点了什么。
class _QuietPlayer extends TtsPlayer {
  final toggled = <String>[];

  @override
  TtsPlayback build() => const TtsPlayback();

  @override
  Future<void> toggle(String key, String text) async {
    toggled.add(key);
    state = TtsPlayback(key: key, phase: TtsPhase.playing, total: 1);
  }
}

Widget _app(Widget home, _QuietPlayer player) => ProviderScope(
  overrides: [ttsPlayerProvider.overrideWith(() => player)],
  child: MaterialApp(
    locale: const Locale('zh'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    home: home,
  ),
);

void main() {
  testWidgets('设置页:加一个 MiniMax,没填 Key 保存会拦下', (t) async {
    // 手机竖屏的宽度,高一点:展开的表单整个放得下
    t.view.physicalSize = const Size(390, 2000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    FlutterSecureStorage.setMockInitialValues({});
    await t.pumpWidget(_app(const TtsPage(), _QuietPlayer()));
    await t.pumpAndSettle();

    expect(find.text('系统语音'), findsOneWidget);
    expect(find.text('添加服务'), findsOneWidget);

    await t.tap(find.text('添加服务'));
    await t.pumpAndSettle();
    await t.tap(find.text('MiniMax'));
    await t.pumpAndSettle();
    expect(find.text('speech-2.8-hd'), findsWidgets);
    expect(find.text('female-shaonv'), findsWidgets);

    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(find.text('还没填 Key'), findsOneWidget);

    // 换成讯飞:多出 APPID 和 Secret,没有模型那格
    await t.tap(find.text('讯飞'));
    await t.pumpAndSettle();
    expect(find.text('APPID'), findsOneWidget);
    expect(find.text('Secret'), findsOneWidget);
    expect(find.text('模型'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('设置页:读出存着的配置,选着的服务亮着', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      'assistant_tts': jsonEncode(
        const TtsConfig(
          enabled: true,
          selected: 'a',
          services: [
            TtsService(
              id: 'a',
              format: TtsFormat.gemini,
              apiKey: 'k',
              model: 'gemini-3.8-flash-tts',
              voice: 'Kore',
            ),
          ],
        ).toJson(),
      ),
    });
    await t.pumpWidget(_app(const TtsPage(), _QuietPlayer()));
    await t.pumpAndSettle();
    expect(find.text('Gemini'), findsOneWidget);
    expect(find.text('gemini-3.8-flash-tts · Kore'), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_checked), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_unchecked), findsOneWidget);
  });

  testWidgets('朗读键:点了交给播放器,读着时换成音量条', (t) async {
    final player = _QuietPlayer();
    await t.pumpWidget(
      _app(
        const Scaffold(
          body: Center(
            child: SpeakButton(id: 'm1', text: '你好'),
          ),
        ),
        player,
      ),
    );
    expect(find.byIcon(Icons.volume_up_rounded), findsOneWidget);
    await t.tap(find.byType(SpeakButton));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(player.toggled, ['m1']);
    expect(find.byIcon(Icons.volume_up_rounded), findsNothing);
    // 音量条一直在动:不能 pumpAndSettle
    await t.pump(const Duration(milliseconds: 500));
    expect(t.takeException(), isNull);
  });
}
