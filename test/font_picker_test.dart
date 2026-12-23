import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:plana_app/core/store/app_stores.dart';
import 'package:plana_app/core/theme/app_fonts.dart';
import 'package:plana_app/core/theme/app_theme.dart';
import 'package:plana_app/core/theme/theme_settings.dart';
import 'package:plana_app/features/profile/appearance_page.dart';
import 'package:plana_app/features/profile/widgets/font_picker.dart';

void main() {
  test('中英文分别存取，旧存档、未知字体和错放的字体各自回退', () {
    const base = ThemeSettings();
    for (final chinese in AppFont.chinese) {
      for (final english in AppFont.english) {
        final next = base.copyWith(chineseFont: chinese, englishFont: english);
        expect(ThemeSettings.fromJson(next.toJson()), next);
      }
    }
    expect(ThemeSettings.fromJson({}).fonts, systemFonts);
    expect(
      ThemeSettings.fromJson({'chineseFont': 'Itim', 'englishFont': 123}).fonts,
      systemFonts,
    );
    expect(
      ThemeSettings.fromJson({'chineseFont': 'retired', 'englishFont': 'Itim'})
          .fonts,
      (chinese: AppFont.system, english: AppFont.itim),
    );
  });

  test('浅深色和浮卡先用英文字体，汉字再回退到中文；仅选中文不替换西文', () {
    const fonts = (chinese: AppFont.maiyuan, english: AppFont.openDyslexic);
    const variant = DynamicSchemeVariant.tonalSpot;
    for (final t in [
      AppTheme.light(null, variant, fonts),
      AppTheme.dark(null, variant, fonts),
      for (final b in Brightness.values) AppTheme.float(b, kFloatBlue, fonts),
    ]) {
      for (final text in [
        t.textTheme.bodyLarge!,
        t.primaryTextTheme.labelMedium!,
      ]) {
        expect(text.fontFamily, 'OpenDyslexic');
        expect(text.fontFamilyFallback, ['KNMaiyuan']);
      }
    }
    final cn = const ThemeSettings().copyWith(chineseFont: AppFont.kuaiLe);
    final style = AppTheme.light(null, variant, cn.fonts).textTheme.bodyLarge!;
    expect(style.fontFamily, AppTheme.light().textTheme.bodyLarge!.fontFamily);
    expect(style.fontFamilyFallback, ['ZCOOLKuaiLe']);
  });

  testWidgets('菜单逐项预览，收起后保留样字，单独恢复系统字体不影响另一项', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final stores = AppStores.ephemeral();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appStoresProvider.overrideWithValue(stores)],
        child: Consumer(
          builder: (_, ref, _) {
            final fonts = ref.watch(themeSettingsProvider).fonts;
            return MaterialApp(
              theme: AppTheme.float(Brightness.light, kFloatBlue, fonts),
              home: const AppearancePage(),
            );
          },
        ),
      ),
    );
    final picks = find.byType(FontPicker);
    expect(picks, findsNWidgets(2));
    final systemFamily = Theme.of(tester.element(picks.first))
        .typography
        .black
        .bodyLarge!
        .fontFamily;
    Future<void> choose(int index, AppFont choice) async {
      final picker = tester.widget<FontPicker>(picks.at(index));
      await tester.tap(picks.at(index));
      await tester.pumpAndSettle();
      final items = find.byType(PopupMenuItem<AppFont>);
      expect(items, findsNWidgets(picker.options.length));
      for (final item in tester.widgetList<PopupMenuItem<AppFont>>(items)) {
        final sample = tester.widget<Text>(
          find.descendant(
            of: find.byWidget(item),
            matching: find.text(picker.sample),
          ),
        );
        expect(sample.style!.fontFamily, item.value!.family ?? systemFamily);
        expect(sample.style!.inherit, isFalse);
      }
      await tester.tap(items.at(picker.options.indexOf(choice)));
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(find.text(picker.sample)).style!.fontFamily,
        choice.family ?? systemFamily,
      );
    }

    await choose(0, AppFont.maiyuan);
    await choose(1, AppFont.openDyslexic);
    expect(loadThemeSettings(stores.prefs).fonts, (
      chinese: AppFont.maiyuan,
      english: AppFont.openDyslexic,
    ));
    await choose(0, AppFont.system);
    expect(loadThemeSettings(stores.prefs).fonts, (
      chinese: AppFont.system,
      english: AppFont.openDyslexic,
    ));
    await choose(1, AppFont.system);
    expect(loadThemeSettings(stores.prefs).fonts, systemFonts);
  });
}
