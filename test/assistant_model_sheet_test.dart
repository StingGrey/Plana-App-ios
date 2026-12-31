// 选模型弹层:对话 / 出图分两页、每个接口一组(组头一颗编辑)、模型多了才给搜索、
// 打开停在当前选的那一种。
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plana_app/features/assistant/agent_model.dart';
import 'package:plana_app/features/assistant/custom_endpoint.dart';
import 'package:plana_app/core/store/app_stores.dart';
import 'package:plana_app/features/assistant/widgets/model_sheet.dart';
import 'package:plana_app/l10n/app_localizations.dart';

class _Pref extends AssistantModelPrefNotifier {
  _Pref(this.initial);
  final String initial;
  final picked = <String>[];

  @override
  Future<String> build() async => initial;

  @override
  Future<void> set(String key) async {
    picked.add(key);
    state = AsyncData(key);
  }
}

class _Eps extends CustomEndpointsNotifier {
  _Eps(this.list);
  final List<CustomEndpoint> list;

  @override
  Future<List<CustomEndpoint>> build() async => list;
}

CustomEndpoint _ep(
  String id,
  String name,
  List<String> models, {
  List<String> images = const [],
  AgentApiFormat format = AgentApiFormat.openai,
  String key = 'k',
}) => CustomEndpoint(
  id: id,
  name: name,
  format: format,
  baseUrl: 'https://$id.example.com/v1',
  apiKey: key,
  model: models.isEmpty ? '' : models.first,
  models: models,
  imageModels: images,
);

final _router = _ep('or', 'OpenRouter', [
  'anthropic/claude-opus-5.5',
  'openai/gpt-5.6',
  'google/gemini-3.7-pro',
  'deepseek/deepseek-v4',
  'moonshotai/kimi-k3',
  'one',
  'two',
  'three',
]);
final _gemini = _ep(
  'gg',
  'Gemini',
  ['gemini-3.7-flash'],
  images: ['gemini-3.7-flash-image'],
  format: AgentApiFormat.google,
);
final _broken = _ep('relay', '公司中转', const [], key: '');

void main() {
  test('升级后清理失效的内置模型偏好，保留自定义对话与出图模型', () async {
    for (final key in [
      'retired',
      'image:retired',
      'custom:ep/m',
      'image:custom:ep/img',
    ]) {
      final stores = AppStores.ephemeral();
      await stores.prefs.write(key: 'assistant_model', value: key);
      final c = ProviderContainer(
        overrides: [appStoresProvider.overrideWithValue(stores)],
      );
      addTearDown(c.dispose);
      final current = await c.read(assistantModelPrefProvider.future);
      final keep = key.contains('custom:');
      expect(current, keep ? key : '');
      expect(stores.prefs.get('assistant_model'), keep ? key : isNull);
    }
  });

  late _Pref pref;

  Future<void> open(
    WidgetTester t, {
    String pick = '',
    List<CustomEndpoint>? endpoints,
  }) async {
    pref = _Pref(pick);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          customEndpointsProvider.overrideWith(
            () => _Eps(endpoints ?? [_router, _gemini, _broken]),
          ),
          assistantModelPrefProvider.overrideWith(() => pref),
        ],
        child: MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => showModelSheet(context),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
  }

  Future<void> scrollTo(WidgetTester t, Finder f) => t.scrollUntilVisible(
    f,
    200,
    scrollable: find
        .descendant(
          of: find.byType(SingleChildScrollView),
          matching: find.byType(Scrollable),
        )
        .first,
  );

  testWidgets('每个接口一组:名字和编辑只在组头出现一次,不在每行重复', (t) async {
    await open(t);
    expect(find.textContaining('OpenRouter'), findsOneWidget);
    await scrollTo(t, find.text('还没填全,点一下去补'));
    expect(find.textContaining('Gemini  '), findsOneWidget);
    // OpenRouter、Gemini、没填全的公司中转各一颗
    expect(find.byTooltip('编辑接口'), findsNWidgets(3));
    expect(find.byTooltip('编辑'), findsNothing);
  });

  testWidgets('对话 / 出图分两页:出图模型不混在对话那页', (t) async {
    await open(t);
    expect(find.text('对话'), findsOneWidget);
    expect(find.text('gemini-3.7-flash-image'), findsNothing);

    await t.tap(find.text('出图'));
    await t.pumpAndSettle();
    expect(find.text('gemini-3.7-flash-image'), findsOneWidget);
    expect(find.textContaining('不经过对话模型'), findsOneWidget);
  });

  testWidgets('当前选的是出图模型:一打开就在出图那页', (t) async {
    await open(
      t,
      pick: '$kImageKeyPrefix${customModelKey('gg', 'gemini-3.7-flash-image')}',
    );
    expect(find.text('gemini-3.7-flash-image'), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
  });

  testWidgets('一个出图模型都没有:不分页', (t) async {
    await open(t, endpoints: [_router]);
    expect(find.text('出图'), findsNothing);
    expect(find.textContaining('gpt-5.6', findRichText: true), findsOneWidget);
  });

  testWidgets('选中那行打勾;点别的就选它并收起', (t) async {
    await open(t, pick: customModelKey('or', 'openai/gpt-5.6'));
    final row = find.ancestor(
      of: find.textContaining('gpt-5.6', findRichText: true),
      matching: find.byType(InkWell),
    );
    expect(
      find.descendant(
        of: row.first,
        matching: find.byIcon(Icons.check_rounded),
      ),
      findsOneWidget,
    );
    await t.ensureVisible(find.text('gemini-3.7-flash'));
    await t.pumpAndSettle();
    await t.tap(find.text('gemini-3.7-flash'));
    await t.pumpAndSettle();
    expect(pref.picked, [customModelKey('gg', 'gemini-3.7-flash')]);
    expect(find.text('选择模型'), findsNothing);
  });

  testWidgets('一页能选的超过 8 个才有搜索框;搜型号、搜接口名都行', (t) async {
    await open(t);
    // 后端 3 + OpenRouter 5 + Gemini 1 = 9
    expect(find.byType(TextField), findsOneWidget);

    await t.enterText(find.byType(TextField), 'kimi');
    await t.pumpAndSettle();
    expect(find.textContaining('kimi-k3', findRichText: true), findsOneWidget);
    expect(find.textContaining('gpt-5.6', findRichText: true), findsNothing);

    // 搜接口名 = 那一组全要
    await t.enterText(find.byType(TextField), 'openrouter');
    await t.pumpAndSettle();
    expect(find.textContaining('gpt-5.6', findRichText: true), findsOneWidget);
    expect(find.textContaining('kimi-k3', findRichText: true), findsOneWidget);

    await t.enterText(find.byType(TextField), 'zzz');
    await t.pumpAndSettle();
    expect(find.text('没有匹配的模型'), findsOneWidget);

    // 搜索框不在出图那页,那页不被滤空
    await t.tap(find.text('出图'));
    await t.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.text('gemini-3.7-flash-image'), findsOneWidget);
  });

  testWidgets('模型少:没有搜索框', (t) async {
    await open(t, endpoints: [_gemini]);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('没有接口时只提供配置入口', (t) async {
    await open(t, endpoints: const []);
    expect(find.text('添加或选择自己的接口后，就可以使用 AI 助手。'), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsNothing);
    expect(pref.picked, isEmpty);
  });
}
