import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/store/storage_stats.dart' show fmtBytes;
import '../../../core/theme/app_fonts.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/font_store.dart';
import '../../../core/util/haptics.dart';
import '../../../l10n/l10n.dart';

/// 收起时和菜单里使用同一句样文,便于直接对照笔画和字距。
class FontPicker extends ConsumerStatefulWidget {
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
  ConsumerState<FontPicker> createState() => _FontPickerState();
}

class _FontPickerState extends ConsumerState<FontPicker> {
  AppFont? _pending;
  int _percent = 0;

  Future<void> _select(AppFont font) async {
    if (font == _pending || (_pending == null && font == widget.value)) return;
    Haptics.selection();
    setState(() {
      _pending = font;
      _percent = 0;
    });
    try {
      await ref
          .read(fontStoreProvider)
          .ensure(
            font,
            progress: (fraction) {
              final percent = (fraction * 100).floor();
              if (mounted && _pending == font && percent != _percent) {
                setState(() => _percent = percent);
              }
            },
          );
    } catch (_) {
      if (!mounted || _pending != font) return;
      setState(() => _pending = null);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.l10n.fontDownloadFailed)));
      return;
    }
    // 等待期间可能已离开页面、改选其他字体或切回系统。
    if (!mounted || _pending != font) return;
    setState(() => _pending = null);
    if (font != widget.value) widget.onChanged(font);
  }

  @override
  Widget build(BuildContext context) {
    final store = ref.watch(fontStoreProvider);
    final pending = _pending;
    final scheme = context.scheme;
    final systemStyle = Theme.of(context).typography.black.bodyLarge!;
    Widget preview(AppFont font, {bool inMenu = false}) {
      final name = font.label ?? context.l10n.followSystem;
      final selected = inMenu && font == widget.value;
      return Padding(
        padding: EdgeInsets.symmetric(vertical: inMenu ? 8 : 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    inMenu
                        ? name
                        : pending == null
                        ? '${widget.title} · $name'
                        : '${pending.label} · ${context.l10n.fontDownloading} $_percent%',
                    style: context.texts.labelMedium!.copyWith(
                      color: selected
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    widget.sample,
                    // 系统选项也要隔离掉当前主题的字体和中文回退。
                    style: TextStyle(
                      inherit: false,
                      fontFamily: font.previewFamily ?? systemStyle.fontFamily,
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
            if (!inMenu && pending != null)
              SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  value: _percent == 0 ? null : _percent / 100,
                ),
              )
            else if (!inMenu)
              Icon(Icons.expand_more, size: 20, color: scheme.onSurfaceVariant)
            else if (selected)
              Icon(Icons.check, size: 20, color: scheme.primary)
            else if (font != AppFont.system)
              FutureBuilder<bool>(
                future: store.available(font),
                builder: (context, state) => state.data == true
                    ? const SizedBox(width: 20)
                    : Column(
                        children: [
                          Icon(
                            Icons.download_outlined,
                            size: 18,
                            color: scheme.onSurfaceVariant,
                          ),
                          Text(
                            fmtBytes(font.bytes),
                            style: context.texts.labelSmall,
                          ),
                        ],
                      ),
              ),
          ],
        ),
      );
    }

    return PopupMenuButton<AppFont>(
      tooltip: widget.title,
      position: PopupMenuPosition.under,
      constraints: const BoxConstraints(minWidth: 280, maxWidth: 340),
      onSelected: _select,
      itemBuilder: (_) => [
        for (final font in widget.options)
          PopupMenuItem(
            value: font,
            child: Semantics(
              selected: font == widget.value,
              child: preview(font, inMenu: true),
            ),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: preview(pending ?? widget.value),
      ),
    );
  }
}
