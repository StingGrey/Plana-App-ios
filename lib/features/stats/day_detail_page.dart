import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/store/app_stores.dart';
import '../../core/theme/app_skin.dart';
import '../../core/theme/app_theme.dart';
import '../generate/models.dart' show modelName;
import 'key_ledger.dart';
import 'stats_providers.dart';
import 'stats_widgets.dart';
import '../../l10n/l10n.dart';

enum DayDetailMode {
  points,
  gens;

  String get title => switch (this) {
    points => l10nNow.pointsDetails,
    gens => l10nNow.genDetails,
  };
}

class DayDetailPage extends ConsumerWidget {
  const DayDetailPage({
    super.key,
    required this.day,
    required this.label,
    required this.mode,
  });

  /// 当天 00:00。
  final DateTime day;

  /// 标题里的日期文案(今天 / 07-24)。
  final String label;
  final DayDetailMode mode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final slivers = _keySlivers(context, ref);
    return Scaffold(
      appBar: AppBar(title: Text('$label · ${mode.title}')),
      body: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
            sliver: SliverMainAxisGroup(slivers: slivers),
          ),
        ],
      ),
    );
  }

  /// 带卡片底色与浮卡发丝边的懒加载 Sliver 卡片，外观与 [StatsCard] 对齐。
  Widget _sliverCard(
    BuildContext context, {
    required String title,
    int itemCount = 0,
    NullableIndexedWidgetBuilder? itemBuilder,
    Widget? placeholder,
    Widget? footer,
  }) {
    final edge = context.skin.edge;
    final inner = SliverPadding(
      padding: const EdgeInsets.all(14),
      sliver: SliverMainAxisGroup(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Text(
                title,
                style: context.texts.bodyMedium!.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          if (placeholder != null)
            SliverToBoxAdapter(child: placeholder)
          else if (itemBuilder != null)
            SliverList.builder(itemCount: itemCount, itemBuilder: itemBuilder),
          if (footer != null) SliverToBoxAdapter(child: footer),
        ],
      ),
    );
    Widget card = DecoratedSliver(
      decoration: BoxDecoration(
        color: context.scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
      ),
      sliver: inner,
    );
    if (edge != null) {
      card = DecoratedSliver(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: edge),
        ),
        sliver: card,
      );
    }
    return card;
  }

  List<Widget> _keySlivers(BuildContext context, WidgetRef ref) {
    final scheme = context.scheme;
    final ledger = ref.watch(appStoresProvider).ledger;
    final key = KeyLedgerStore.dayKey(day);
    final agg = ledger.days[key];
    final gens = ledger.gensForDay(key);
    final ops = ledger.opsForDay(key);

    final List<({int ts, KeyGen? gen, KeyOp? op})>? merged;
    if (mode == DayDetailMode.points) {
      // 点数详情:计费生成 + 单笔操作,按时间倒序合并
      merged = [
        for (final g in gens)
          if (g.pts > 0) (ts: g.ts, gen: g, op: null),
        for (final o in ops) (ts: o.ts, gen: null, op: o),
      ]..sort((a, b) => b.ts.compareTo(a.ts));
    } else {
      merged = null;
    }

    final itemCount = mode == DayDetailMode.gens ? gens.length : merged!.length;
    final opsPts = ops.fold(0, (s, o) => s + o.pts);
    // 明细窗口只保留最近若干条,老日子可能只剩聚合数
    final rolled = (agg?.images ?? 0) > 0 && gens.isEmpty;

    return [
      SliverToBoxAdapter(
        child: StatsCard(
          child: Row(
            children: [
              Expanded(
                child: StatTile(
                  icon: Icons.image_outlined,
                  label: context.l10n.dayGens,
                  value: fmtInt(agg?.images ?? 0),
                  suffix: (agg?.free ?? 0) > 0
                      ? context.l10n.freeN(agg!.free)
                      : null,
                ),
              ),
              Expanded(
                child: StatTile(
                  icon: Icons.toll_outlined,
                  label: context.l10n.estimatedSpend,
                  value: fmtInt((agg?.pts ?? 0) + opsPts),
                ),
              ),
            ],
          ),
        ),
      ),
      const SliverToBoxAdapter(child: SizedBox(height: 10)),
      _sliverCard(
        context,
        title: mode == DayDetailMode.points
            ? context.l10n.perItemSpend
            : context.l10n.perItemGens,
        placeholder: itemCount == 0
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  rolled
                      ? context.l10n.detailsRolledOff
                      : context.l10n.noRecordsDay,
                  style: context.texts.bodySmall!.copyWith(
                    color: scheme.outline,
                  ),
                ),
              )
            : null,
        itemCount: itemCount,
        itemBuilder: (ctx, i) {
          if (mode == DayDetailMode.gens) {
            final g = gens[i];
            return LedgerRow(
              icon: g.inpaint ? Icons.brush_outlined : Icons.image_outlined,
              title:
                  '${g.width}×${g.height}'
                  '${g.steps > 0 ? ' · ${ctx.l10n.stepsN(g.steps)}' : ''}'
                  '${g.inpaint ? ' · ${ctx.l10n.inpaint}' : ''}',
              sub:
                  '${_hhmm(DateTime.fromMillisecondsSinceEpoch(g.ts))}'
                  '${g.model.isEmpty ? '' : ' · ${modelName(g.model)}'}',
              trailing: g.pts > 0
                  ? ctx.l10n.minusPts(fmtInt(g.pts))
                  : ctx.l10n.free,
              trailingColor: g.pts > 0 ? scheme.primary : scheme.tertiary,
            );
          }
          final item = merged![i];
          if (item.gen case final g?) {
            return LedgerRow(
              icon: g.inpaint ? Icons.brush_outlined : Icons.image_outlined,
              title:
                  '${ctx.l10n.genSize(g.width, g.height)}'
                  '${g.steps > 0 ? ' · ${ctx.l10n.stepsN(g.steps)}' : ''}',
              sub: _hhmm(DateTime.fromMillisecondsSinceEpoch(g.ts)),
              trailing: ctx.l10n.minusPts(fmtInt(g.pts)),
            );
          }
          final o = item.op!;
          return LedgerRow(
            icon: o.type == 'upscale' ? Icons.zoom_in : Icons.palette_outlined,
            title: o.type == 'upscale'
                ? ctx.l10n.upscale4x
                : ctx.l10n.vibeEncoding,
            sub: _hhmm(DateTime.fromMillisecondsSinceEpoch(o.ts)),
            trailing: ctx.l10n.minusPts(fmtInt(o.pts)),
          );
        },
      ),
    ];
  }
}

String _hhmm(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
