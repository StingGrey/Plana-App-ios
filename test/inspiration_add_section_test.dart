// 灵感页与法典页「加入提示词」:未分区时也直接新建分区,不折叠进主提示词。
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plana_app/core/auth/bot_session_store.dart';
import 'package:plana_app/core/store/app_stores.dart';
import 'package:plana_app/core/store/gen_settings.dart';
import 'package:plana_app/core/store/ui_prefs.dart';
import 'package:plana_app/core/theme/app_theme.dart';
import 'package:plana_app/features/generate/canvas_state.dart';
import 'package:plana_app/features/generate/generate_state.dart';
import 'package:plana_app/features/generate/models.dart';
import 'package:plana_app/features/inspiration/codex/codex_community.dart';
import 'package:plana_app/features/inspiration/codex/codex_models.dart';
import 'package:plana_app/features/inspiration/codex/codex_sheets.dart';
import 'package:plana_app/features/inspiration/inspiration_page.dart';
import 'package:plana_app/features/inspiration/public_tags.dart';
import 'package:plana_app/features/inspiration/tag_library.dart';
import 'package:plana_app/features/inspiration/tag_models.dart';
import 'package:plana_app/features/profile/gen_settings_page.dart';
import 'package:plana_app/l10n/l10n.dart';

class _Library extends TagLibrary {
  _Library(this._initial);

  final TagLibraryState _initial;

  @override
  Future<TagLibraryState> build() async => _initial;

  @override
  Future<void> markUsed(TagCategory category, List<String> ids) async {}
}

class _Session extends BotSessionNotifier {
  @override
  Future<BotSession?> build() async => null;
}

class _GenSettings extends GenSettingsNotifier {
  @override
  Future<GenSettings> build() async => const GenSettings(notifyPrimed: true);
}

const _styleA12 = TagEntry(
  id: 'style_a12',
  category: TagCategory.artist,
  name: 'A12',
  positive: 'artist:wlop, artist:ask',
  negative: 'lowres, blurry',
);

void main() {
  Future<ProviderContainer> pumpInspiration(
    WidgetTester tester,
    List<TagEntry> entries,
  ) async {
    final container = ProviderContainer(
      overrides: [
        appStoresProvider.overrideWithValue(AppStores.ephemeral()),
        tagLibraryProvider.overrideWith(
          () => _Library(TagLibraryState(entries: entries)),
        ),
        botSessionProvider.overrideWith(_Session.new),
        genSettingsProvider.overrideWith(_GenSettings.new),
        publicTagsProvider(
          TagCategory.character,
        ).overrideWith((_) async => const []),
        publicTagsProvider(
          TagCategory.artist,
        ).overrideWith((_) async => const []),
        tagAuthorNamesProvider.overrideWith((_) async => const {}),
      ],
    );
    addTearDown(container.dispose);

    container.read(generateProvider.notifier).setPrompts(positive: '1girl');
    expect(container.read(generateProvider).sections, isEmpty);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.light(),
          home: const InspirationPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    return container;
  }

  testWidgets('灵感页同时添加两个角色:仅停用原有角色,保留旧卡内容', (tester) async {
    final container = await pumpInspiration(tester, const [
      TagEntry(
        id: 'c1',
        category: TagCategory.character,
        name: '甲',
        positive: 'red hair',
      ),
      TagEntry(
        id: 'c2',
        category: TagCategory.character,
        name: '乙',
        positive: 'blue hair',
        negative: 'hat',
      ),
    ]);
    final gen = container.read(generateProvider.notifier);
    gen.replaceCharacters(const [
      CharacterPrompt(
        id: 'a',
        name: '旧角色',
        positive: 'green hair',
        position: 'B2',
        source: 'original',
      ),
      CharacterPrompt(id: 'b', name: '已停用', enabled: false),
    ]);
    await tester.pumpAndSettle();
    for (final id in ['c1', 'c2']) {
      await tester.tap(find.byKey(ValueKey(id)));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('添加 (2)'));
    await tester.pumpAndSettle();
    final chars = gen.state.characters;
    expect(chars.map((c) => c.enabled), [false, false, true, true]);
    expect(chars.first.id, 'a');
    expect(chars.first.positive, 'green hair');
    expect(chars.first.position, 'B2');
    expect(chars.map((c) => c.source), ['original', null, 'c1', 'c2']);
    expect(chars.last.negative, 'hat');
    expect(gen.state.prompt, '1girl');
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('生成设置默认自动停用，关闭后重读偏好再添加角色也保留旧卡', (tester) async {
    final container = await pumpInspiration(tester, const [
      TagEntry(
        id: 'c1',
        category: TagCategory.character,
        name: '甲',
        positive: 'red hair',
      ),
    ]);
    final gen = container.read(generateProvider.notifier);
    gen.addCharacter();
    final nav = tester.state<NavigatorState>(find.byType(Navigator));
    nav.push(MaterialPageRoute<void>(builder: (_) => const GenSettingsPage()));
    await tester.pumpAndSettle();
    final label = find.text('自动停用旧角色');
    await tester.scrollUntilVisible(
      label,
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    final tile = find.ancestor(
      of: label,
      matching: find.byType(SwitchListTile),
    );
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
    await tester.tap(label);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    nav.pop();
    await tester.pumpAndSettle();
    container.invalidate(uiPrefsProvider);
    expect(
      container.read(uiPrefsProvider).inspirationDisableCharacters,
      isFalse,
    );
    expect(container.read(uiPrefsProvider).inspirationReplace, isFalse);

    await tester.tap(find.byKey(const ValueKey('c1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加 (1)'));
    await tester.pumpAndSettle();
    expect(gen.state.characters.map((c) => c.enabled), [true, true]);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('灵感页未分区时添加画风:直接新建画风分区,主提示词不折叠', (tester) async {
    final container = await pumpInspiration(tester, [_styleA12]);
    container.read(generateProvider.notifier).addCharacter();
    // 切到画风页签并勾选画风
    await tester.tap(find.text('画风'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('style_a12')));
    await tester.pumpAndSettle();

    // 点击底栏「添加 (1)」
    await tester.tap(find.text('添加 (1)'));
    await tester.pumpAndSettle();

    final gen = container.read(generateProvider);
    expect(gen.prompt, '1girl');
    expect(gen.promptRaw, isEmpty);
    expect([for (final s in gen.sections) s.name], ['主体', 'A12']);
    expect(gen.sections[1].artist, isTrue);
    expect(gen.sections[1].positive, 'artist:wlop, artist:ask');
    expect(gen.sections[1].positiveRaw, isEmpty);
    expect(gen.sections[1].negative, 'lowres, blurry');
    expect(gen.sections[1].sources, ['style_a12']);
    expect(gen.characters.single.enabled, isTrue);

    await tester.pump(const Duration(seconds: 5));
  });

  Future<WidgetRef> pumpCodex(WidgetTester tester) async {
    final container = ProviderContainer(
      overrides: [appStoresProvider.overrideWithValue(AppStores.ephemeral())],
    );
    addTearDown(container.dispose);

    late WidgetRef ref;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Consumer(
            builder: (context, r, _) {
              ref = r;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    return ref;
  }

  testWidgets('法典只有主提示词时也停用旧卡，满卡不影响，撤销时恢复原状', (tester) async {
    final ref = await pumpCodex(tester);
    final gen = ref.read(generateProvider.notifier);
    gen.setPrompts(positive: '1girl');
    gen.replaceCharacters([
      for (var i = 0; i < kMaxCharacters; i++)
        CharacterPrompt(
          id: 'c$i',
          name: '旧角色',
          positive: 'hat',
          enabled: i != 0,
        ),
    ]);
    final before = gen.state.characters;
    final undo = ref
        .read(canvasWorkspaceProvider.notifier)
        .clearPositiveWithUndo();
    final result = codexAddToPrompt(
      ref,
      const CodexEntry(id: 'plain', title: '风景', tags: 'lake'),
    );
    expect(result, (added: 0, dropped: 0));
    expect(gen.state.sections.last.positive, 'lake');
    expect(gen.state.characters, hasLength(kMaxCharacters));
    expect(gen.state.characters.every((c) => !c.enabled), isTrue);
    expect(gen.state.characters.first, same(before.first));
    expect(gen.state.characters.last.positive, 'hat');
    undo();
    expect(gen.state.prompt, '1girl');
    expect(gen.state.characters, before);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('法典关闭自动停用或从创作页追加时，有无角色段都保留旧卡', (tester) async {
    final ref = await pumpCodex(tester);
    final gen = ref.read(generateProvider.notifier);
    gen.addCharacter();
    const plain = CodexEntry(id: 'base', title: '风景', tags: 'lake');
    const person = CodexEntry(id: 'char', title: '人物', tags: 'char1:hat');
    codexAddToPrompt(ref, plain, disableExistingCharacters: false);
    codexAddToPrompt(ref, person, disableExistingCharacters: false);
    expect(gen.state.characters.map((c) => c.enabled), [true, true]);
    ref
        .read(uiPrefsProvider.notifier)
        .patch((p) => p.copyWith(inspirationDisableCharacters: false));
    gen.clearPositive();
    codexAddToPrompt(ref, plain);
    codexAddToPrompt(ref, person);
    expect(gen.state.characters.map((c) => c.enabled), [true, true, true]);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('空词条、单独添加素材和非 NAI 不停用旧卡', (tester) async {
    final ref = await pumpCodex(tester);
    final gen = ref.read(generateProvider.notifier);
    gen.addCharacter();
    codexAddToPrompt(ref, const CodexEntry(id: 'empty', title: '', tags: ' '));
    codexAddToPrompt(
      ref,
      const CodexEntry(id: 'blank', title: '', tags: 'char1: '),
    );
    for (final type in [
      CodexType.string,
      CodexType.composition,
      CodexType.unknown,
    ]) {
      codexAddToPrompt(
        ref,
        CodexEntry(id: type.name, title: type.name, tags: type.name),
        type: type,
      );
      expect(gen.state.characters.single.enabled, isTrue, reason: type.name);
    }
    codexAddToPrompt(
      ref,
      const CodexEntry(
        id: 'style',
        title: '水墨',
        tags: 'ink',
        path: ['画风'],
        community: CommunityInfo(),
      ),
      type: CodexType.pack,
    );
    expect(gen.state.characters.single.enabled, isTrue);
    gen.setModel(animaModels.first);
    codexAddToPrompt(
      ref,
      const CodexEntry(id: 'scene', title: '风景', tags: 'lake'),
    );
    expect(gen.state.characters.single.enabled, isTrue);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('法典空白角色字段、内联写法和角色范围都停用旧卡，满额添加失败时保留', (tester) async {
    final ref = await pumpCodex(tester);
    final notifier = ref.read(generateProvider.notifier);
    notifier.addCharacter();
    codexAddToPrompt(
      ref,
      const CodexEntry(
        id: 'empty',
        title: '场景',
        tags: 'garden',
        characters: [CodexCharacter('char1', '  ')],
      ),
    );
    expect(notifier.state.characters.single.enabled, isFalse);
    notifier.updateCharacter(
      notifier.state.characters.single.id,
      enabled: true,
    );
    codexAddToPrompt(
      ref,
      const CodexEntry(
        id: 'inline',
        title: '两人',
        tags: 'dawn,char1:hat,char2:glasses',
      ),
    );
    expect(notifier.state.characters.map((c) => c.enabled), [
      false,
      true,
      true,
    ]);
    codexAddToPrompt(
      ref,
      const CodexEntry(
        id: 'range',
        title: '多人',
        tags: 'dusk',
        characters: [CodexCharacter('char1-3', 'uniform')],
      ),
    );
    expect(notifier.state.characters.map((c) => c.enabled), [
      false,
      false,
      false,
      true,
      true,
      true,
    ]);
    final full = notifier.state.characters;
    expect(
      codexAddToPrompt(
        ref,
        const CodexEntry(id: 'full', title: '已满', tags: 'char1:cap'),
      ),
      (added: 0, dropped: 1),
    );
    expect(notifier.state.characters, same(full));

    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('法典页未分区时加入提示词:普通法典/画师串词典/角色段与非NAI均直接建分区', (tester) async {
    final ref = await pumpCodex(tester);
    final notifier = ref.read(generateProvider.notifier);
    notifier.setPrompts(positive: '1girl');
    expect(ref.read(generateProvider).sections, isEmpty);

    // 1. 普通法典(含角色段):公共部分新建分区,角色拆成角色卡,主提示词不折叠
    final r1 = codexAddToPrompt(
      ref,
      const CodexEntry(
        id: 'e1',
        title: '双人构图',
        tags: 'rain, night',
        characters: [CodexCharacter('char1', 'girl, smile')],
      ),
    );
    expect(r1, (added: 1, dropped: 0));
    var gen = ref.read(generateProvider);
    expect(gen.prompt, '1girl');
    expect(gen.promptRaw, isEmpty);
    expect([for (final s in gen.sections) s.name], ['主体', '双人构图']);
    expect(gen.sections[1].artist, isFalse);
    expect(gen.sections[1].positive, 'rain, night');
    expect(gen.characters, hasLength(1));
    expect(gen.characters.single.positive, 'girl, smile');

    // 2. 画师串词典:新建画风分区
    notifier.clearPositive();
    notifier.clearCharacters();
    notifier.setPrompts(positive: '1girl');
    codexAddToPrompt(
      ref,
      const CodexEntry(id: 'e2', title: '厚涂串', tags: 'wlop, impasto'),
      type: CodexType.string,
    );
    gen = ref.read(generateProvider);
    expect([for (final s in gen.sections) s.name], ['主体', '厚涂串']);
    expect(gen.sections[1].artist, isTrue);

    // 3. 公共部分为空、只有角色段:不建空分区,只加角色卡
    notifier.clearPositive();
    notifier.clearCharacters();
    notifier.setPrompts(positive: '1girl');
    final r3 = codexAddToPrompt(
      ref,
      const CodexEntry(
        id: 'e3',
        title: '纯角色',
        tags: '',
        characters: [CodexCharacter('char1', 'boy, glasses')],
      ),
    );
    expect(r3, (added: 1, dropped: 0));
    gen = ref.read(generateProvider);
    expect(gen.sections, isEmpty);
    expect(gen.characters, hasLength(1));

    // 4. 非 NAI 模型:整段(含角色段)新建一个分区,不拆角色卡
    notifier.clearPositive();
    notifier.clearCharacters();
    notifier.setModel(animaModels.first);
    notifier.setPrompts(positive: '1girl');
    final r4 = codexAddToPrompt(
      ref,
      const CodexEntry(
        id: 'e4',
        title: 'Anima词条',
        tags: 'sunset',
        characters: [CodexCharacter('char1', 'girl, hat')],
      ),
    );
    expect(r4, (added: 0, dropped: 0));
    gen = ref.read(generateProvider);
    expect(gen.prompt, '1girl');
    expect(gen.promptRaw, isEmpty);
    expect([for (final s in gen.sections) s.name], ['主体', 'Anima词条']);
    expect(gen.sections[1].positive, contains('sunset'));
    expect(gen.sections[1].positive, contains('girl, hat'));
    expect(gen.characters, isEmpty);

    await tester.pump(const Duration(seconds: 5));
  });
}
