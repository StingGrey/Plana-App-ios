import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ui/app_modals.dart';

import '../../../core/theme/app_theme.dart';

import '../canvas_state.dart';
import '../generate_state.dart';
import '../models.dart' as m;
import 'anlas_panel.dart';
import 'canvas_picker.dart';

import 'top_bar_status.dart' show topBarTextWidth;
import '../../../l10n/l10n.dart';
import '../display_names.dart';

/// 单行顶栏：画布、模型和资源均裸显示。
class GenerateTopBar extends ConsumerWidget {
  const GenerateTopBar({super.key});

  Future<void> _pickModel(BuildContext context, WidgetRef ref) async {
    final current = ref.read(generateProvider).params.model;
    final picked = await showAppSheet<String>(
      context: context,
      // 定高七成屏(与高级设置那张 .86 同一路数)。不按内容高:各类条目数不同,
      // 贴内容会让弹层随分类横滑抽动;而默认的 9/16 封顶在矮屏/大字号机型上
      // 又会从底部静默裁掉选项(实机反馈:部分机型最后一个模型被挡)。
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => FractionallySizedBox(
        heightFactor: .7,
        child: _ModelSheet(current: current),
      ),
    );
    if (picked != null) ref.read(generateProvider.notifier).setModel(picked);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final model = ref.watch(generateProvider.select((s) => s.params.model));
    final canvasName = canvasDisplayName(
      context.l10n,
      ref.watch(canvasWorkspaceProvider.select((w) => w.active.name)),
    );
    final scheme = context.scheme;
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final extra = (textScale - 1).clamp(0.0, double.infinity);
    final rowHeight = 44.0 + extra * 20;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
      child: LayoutBuilder(
        // 三段各占固定的格:画布靠左、模型在中间那格居中、读数靠右(读数自己
        // 定宽)。名字长短变了只在各自格里截断,不推着别的段挪位
        builder: (context, constraints) => Row(
          children: [
            Expanded(
              flex: 4,
              child: Align(
                alignment: Alignment.centerLeft,
                child: SizedBox(height: rowHeight, child: const CanvasPicker()),
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              flex: 5,
              child: Center(
                child: Tooltip(
                  message: context.l10n.switchModelTooltip(model),
                  child: Semantics(
                    button: true,
                    label: context.l10n.switchModelSemantics(model),
                    child: Material(
                      color: Colors.transparent,
                      borderRadius: BorderRadius.circular(12),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => _pickModel(context, ref),
                        child: Padding(
                          padding: const EdgeInsets.only(left: 2),
                          child: SizedBox(
                            height: rowHeight,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    m.shortModelName(model),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: context.texts.bodyMedium!.copyWith(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                      color: scheme.onSurface,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 3),
                                Icon(
                                  Icons.expand_more,
                                  size: 20,
                                  color: scheme.outline,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * .38),
              child: SizedBox(
                height: rowHeight,
                child: AnlasChip(
                  budget: _readoutBudget(
                    context,
                    constraints.maxWidth,
                    canvasName,
                    model,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 读数最多能占多宽,画布名和模型名才都不被截(两格按 4 : 5 分读数以外的
/// 宽度):画布格是图标 + 名字 + 箭头,模型格是名字 + 箭头。
double _readoutBudget(
  BuildContext context,
  double width,
  String canvasName,
  String model,
) {
  final style = context.texts.bodyMedium!.copyWith(
    fontSize: 15,
    fontWeight: FontWeight.w600,
  );
  final canvasNeed = 47 + topBarTextWidth(context, canvasName, style);
  final modelNeed =
      25 + topBarTextWidth(context, m.shortModelName(model), style);
  return width - 8 - max(canvasNeed * 9 / 4, modelNeed * 9 / 5);
}

class _ModelSheet extends StatelessWidget {
  const _ModelSheet({required this.current});
  final String current;
  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 12, 4),
            child: Text(
              context.l10n.model,
              style: context.texts.titleMedium!.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.only(top: 4, bottom: 8),
              children: [
                for (final model in [...m.nai5Models, ...m.models])
                  _modelTile(context, model),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _modelTile(BuildContext context, String model) {
    final desc = _modelDescription(context.l10n, model);
    return ListTile(
      onTap: () => Navigator.pop(context, model),
      title: Text(m.modelName(model), style: context.texts.bodyMedium),
      // 副标题恒单行:文案本身已按一行裁,但系统字号调大/窄屏仍会折行 ——
      // 折了这张表就一页两套行高,ellipsis 兜住。
      subtitle: desc == null
          ? null
          : Text(
              desc,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.texts.bodySmall!.copyWith(
                color: context.scheme.onSurfaceVariant,
              ),
            ),
      trailing: model == current
          ? Icon(Icons.check, size: 18, color: context.scheme.primary)
          : null,
      dense: true,
    );
  }
}

/// 模型选择弹层的副标题:NAI 各档按界面语言取,其余见 [m.modelDescriptions]。
String? _modelDescription(AppLocalizations l, String model) => switch (model) {
  'NAI 5.0 Full' => l.descNai5Full,
  'NAI 5.0 Full Medium' => l.descNai5Medium,
  'NAI 5.0 Curated' => l.descNai5Curated,
  'NAI 4.5 Full' => l.descNai45Full,
  'NAI 4.5 Curated' => l.descNai45Curated,
  'NAI 4.0 Full' => l.descNai4Full,
  'NAI 4.0 Curated' => l.descNai4Curated,
  _ => null,
};
