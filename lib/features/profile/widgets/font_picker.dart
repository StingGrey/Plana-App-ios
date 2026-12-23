import 'package:flutter/material.dart';

import '../../../core/theme/app_fonts.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/util/haptics.dart';
import '../../../l10n/l10n.dart';

/// 收起时和菜单里使用同一句样文,便于直接对照笔画和字距。
class FontPicker extends StatelessWidget {
  const FontPicker({
    super.key,
    required this.title,
    required this.sample,
    required this.options,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String sample;
  final List<AppFont> options;
  final AppFont value;
  final ValueChanged<AppFont> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final systemStyle = Theme.of(context).typography.black.bodyLarge!;
    Widget preview(AppFont font, {bool inMenu = false}) {
      final name = font.label ?? context.l10n.followSystem;
      final selected = inMenu && font == value;
      return Padding(
        padding: EdgeInsets.symmetric(vertical: inMenu ? 8 : 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    inMenu ? name : '$title · $name',
                    style: context.texts.labelMedium!.copyWith(
                      color: selected
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    sample,
                    // 系统选项也要隔离掉当前主题的字体和中文回退。
                    style: TextStyle(
                      inherit: false,
                      fontFamily: font.family ?? systemStyle.fontFamily,
                      fontFamilyFallback: systemStyle.fontFamilyFallback,
                      fontSize: 18,
                      height: 1.4,
                      color: scheme.onSurface,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (!inMenu)
              Icon(Icons.expand_more, size: 20, color: scheme.onSurfaceVariant)
            else if (selected)
              Icon(Icons.check, size: 20, color: scheme.primary)
            else
              const SizedBox(width: 20),
          ],
        ),
      );
    }

    return PopupMenuButton<AppFont>(
      tooltip: title,
      position: PopupMenuPosition.under,
      constraints: const BoxConstraints(minWidth: 280, maxWidth: 340),
      onSelected: (font) {
        if (value == font) return;
        Haptics.selection();
        onChanged(font);
      },
      itemBuilder: (_) => [
        for (final font in options)
          PopupMenuItem(
            value: font,
            child: Semantics(
              selected: font == value,
              child: preview(font, inMenu: true),
            ),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: preview(value),
      ),
    );
  }
}
