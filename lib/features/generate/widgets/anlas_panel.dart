import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ui/app_modals.dart';
import '../../../core/net/anlas_provider.dart';
import '../../../core/net/nai_client.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/util/haptics.dart';
import '../../stats/stats_providers.dart' show fmtInt;
import '../generate_state.dart';
import '../models.dart' as m;
import 'top_bar_status.dart';
import '../../../l10n/l10n.dart';

/// 创作页顶栏的余额入口,以及它点开的「点数与额度」弹层。
///
/// NAI 5 免费额度用尽后会改扣 Anlas，因此同时显示两项余额。
class AnlasChip extends ConsumerWidget {
  const AnlasChip({super.key, this.budget});

  /// 顶栏给这枚读数留的宽度:「读数 │ 百分比」放得下就这么写,放不下额度
  /// 改画成读数底下的进度条。null = 不限,总是写百分比。
  final double? budget;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = context.scheme;
    final anlas = ref.watch(anlasProvider);
    final sub = anlas.asData?.value;
    final model = ref.watch(generateProvider.select((s) => s.params.model));
    final usage = m.isNai5Model(model) ? sub?.usage : null;
    final value = sub == null ? null : fmtInt(sub.anlas);
    final loading = anlas.isLoading;
    final meter = switch (usage) {
      final NaiUsage u => (
        fraction: u.totalPct / max(u.fullPct, u.totalPct),
        color: usageColor(context, u),
        label: '${u.totalPct.round()}%',
      ),
      _ => null,
    };

    // 「读数 │ 百分比」超出 [budget] 就把额度画成读数底下的进度条
    // (百分比只给读屏),省出来的地方留给画布名和模型名
    final style = mono(context, size: 15, weight: FontWeight.w700);
    final percent =
        meter != null &&
        (budget == null ||
            18 +
                    4 +
                    topBarTextWidth(context, value ?? '0', style) +
                    13 +
                    topBarTextWidth(context, meter.label, style) <=
                budget!);
    final bar = meter != null && !percent;

    return TopBarStatus(
      tooltip: context.l10n.anlasAndQuota,
      // 顶栏只报**合计**:常驻在那儿,一眼要的是「还剩多少」。
      // 「订阅额+已购额」的拆分留给弹层里的 Anlas 那行 —— 想分清
      // 哪截月底会重置的人,本来就会点进去看。
      value: value,
      // 带百分比时按内容宽,不定宽
      valueSample: percent ? null : _kAnlasSample,
      // 还没数时数值位是一枚刷新图标:首次加载、切换主账号、
      // 弹层里点刷新,正在拉的时候它就转。
      loading: loading,
      detail: percent ? meter.label : null,
      detailColor: percent ? meter.color : null,
      icon: Icons.toll,
      meter: bar ? meter : null,
      valueColor: scheme.primary,
      onTap: () => showAnlasSheet(context),
    );
  }
}

/// 顶栏读数位按五位数定宽:点数、余额多少,这块都一样宽。
const _kAnlasSample = '00,000';

/// 点数读数(**弹层内**用):手里有已购额时摊开成「订阅额+已购额」,订阅额在前;
/// 没有就一个数。
///
/// 两笔钱花起来一样,但一笔月底重置、一笔是买断的 —— 合成一个数看着宽裕,
/// 月底才发现能留下的只有后面那截。摊开一眼就分得清。
///
/// 顶栏胶囊**不**用它,只报合计 [NaiSubscription.anlas]:那个位置要的是一眼
/// 看个余额,摊开的两截数字在窄胶囊里反而要人分辨中间那个加号。
String fmtAnlas(NaiSubscription s) => s.purchasedAnlas > 0
    ? '${fmtInt(s.fixedAnlas)}+${fmtInt(s.purchasedAnlas)}'
    : fmtInt(s.anlas);

/// 额度配色:满/够用走主题主色,低电量转橙,耗尽转错误色。
///
/// 只染这一处 —— 胶囊常驻顶栏,底色一染就成了长期挂着的装饰色块;
/// 一条彩色的电池条足够说明「还剩多少」了。
Color usageColor(BuildContext context, NaiUsage u) => u.isNegative
    ? context.scheme.error
    : (u.isLowOrEmpty ? FixedSemantic.warn : context.scheme.primary);

/// 额度电池条。实心段 = 现在,后面那截半透明 = **24 小时后回充到的位置**
/// (这就是「回充速率」那个数看得见的样子)。
///
/// 已耗尽时不画后面那截:接口只说「跌破 0」,没说跌了多深,一天回 1.4%
/// 未必能爬回正数,画出来就是在许一个算不出的诺。
///
/// 加购额度可能使读数超过 100%，按每圈 100% 绘制。
///
/// 有加购额度时改成官网那种画法:加购段换强调色接在常规段后面,整条按
/// max(满值, 合计) 缩放,不画预测段。
class UsageBar extends StatelessWidget {
  const UsageBar({super.key, required this.usage, this.height = 10});

  final NaiUsage usage;
  final double height;

  /// 一圈 100%:把合计读数切成每圈的宽度(%),末圈是余数。
  /// 上限兜底 8 圈 —— 圈数本来就等于号数,到不了,纯粹防死循环。
  static List<double> _laps(double value) {
    final out = <double>[];
    for (var left = value; left > 0 && out.length < 8; left -= 100) {
      out.add(min(100.0, left));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final color = usageColor(context, usage);
    final pct = usage.batteryPct;
    if (usage.extraPct > 0) {
      final scale = max(usage.fullPct, usage.totalPct);
      return _Bar(
        height: height,
        fills: [
          (usage.totalPct / scale, scheme.tertiary),
          (pct / scale, color),
        ],
      );
    }
    final ghost = usage.isNegative
        ? pct
        : (pct + usage.refillPctPerDay).clamp(0.0, usage.fullPct);
    final solid = _laps(pct);
    final faint = _laps(ghost);

    // 第 2 圈起换色,从主题里挑跟电量色(主色/橙/错误色)拉得开的两个轮着来。
    // 号数再多也只是循环,而相邻两圈永远不同色 —— 分得清就够了。
    Color tone(int i) =>
        i == 0 ? color : [scheme.tertiary, scheme.secondary][(i - 1) % 2];

    return _Bar(
      height: height,
      // 按圈交替铺:同一圈内先淡后实,圈序即层序 —— 淡的那截(24 小时后的预测)
      // 才不会被上面那圈的实心条盖掉。
      fills: [
        for (var i = 0; i < faint.length; i++) ...[
          // 第 2 圈起的预测段压在下面那圈的**实心**条上,.32 会被底色吃掉看不见,
          // 所以只有第一圈用 .32(它压的是空槽)。
          (faint[i] / 100, tone(i).withValues(alpha: i == 0 ? .32 : .5)),
          if (i < solid.length && solid[i] > 0) (solid[i] / 100, tone(i)),
        ],
      ],
    );
  }
}

/// 一根条:底槽 + 若干层靠左填充(按传入顺序叠,后面的画在上面)。
/// 电池条和额度条共用同一个形状 —— 各画一根的话,圆角和高度迟早只改对一处。
class _Bar extends StatelessWidget {
  const _Bar({required this.fills, this.height = 10});

  /// (占比 0~1, 颜色)。
  final List<(double, Color)> fills;
  final double height;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(height / 2),
      child: Stack(
        children: [
          Positioned.fill(
            child: ColoredBox(
              color: context.scheme.outlineVariant.withValues(alpha: .55),
            ),
          ),
          for (final (factor, color) in fills)
            Positioned.fill(
              child: FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: factor.clamp(0.0, 1.0),
                child: ColoredBox(color: color),
              ),
            ),
        ],
      ),
    ),
  );
}

/// 点数与额度弹层。顶栏那枚胶囊点的就是它 —— 订阅档位、Anlas 余额、
/// NAI 5 额度电池与回充节奏都在这一处,不在两个地方各摆一半。
Future<void> showAnlasSheet(BuildContext context) => showAppSheet<void>(
  context: context,
  useSafeArea: true,
  isScrollControlled: true,
  builder: (ctx) => const _AnlasSheet(),
);

class _AnlasSheet extends ConsumerStatefulWidget {
  const _AnlasSheet();

  @override
  ConsumerState<_AnlasSheet> createState() => _AnlasSheetState();
}

class _AnlasSheetState extends ConsumerState<_AnlasSheet> {
  double _turns = 0;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // 开就拉一次:额度是按秒回充的,弹层里这几个读数搁旧一分钟就不准了。
    // refresh 本身是静默的(不置 loading),拉失败保留旧值,不会闪空。
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  Future<void> _refresh() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _turns += 1;
    });
    await ref.read(anlasProvider.notifier).refresh();
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final sub = ref.watch(anlasProvider).asData?.value;
    final usage = sub?.usage;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 0, 6),
              child: Row(
                children: [
                  Text(
                    context.l10n.anlasAndQuota,
                    style: context.texts.titleMedium!.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    onPressed: () {
                      Haptics.selection();
                      _refresh();
                    },
                    visualDensity: VisualDensity.compact,
                    tooltip: context.l10n.refresh,
                    icon: AnimatedRotation(
                      turns: _turns,
                      duration: Motion.slow,
                      curve: Motion.standard,
                      child: Icon(
                        Icons.refresh,
                        size: 20,
                        color: scheme.outline,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (usage != null) UsageCard(usage: usage),
            _row(
              context,
              context.l10n.subscriptionTier,
              sub == null ? '—' : naiTierName(sub.tier),
            ),
            _divider(context),
            _row(
              context,
              context.l10n.anlasPoints,
              sub == null ? '—' : fmtAnlas(sub),
            ),
            if (usage != null) ...[
              // 按小时报:一天回多少是个抽象的数,一小时回几张才对得上「等一会儿
              // 再画」这个念头。百分比与张数同一行 —— 小时量级的数都短,放得下。
              _divider(context),
              _row(
                context,
                context.l10n.refillRate,
                usage.refillPctPerHour <= 0
                    ? '—'
                    : '${_fmtRate(usage.refillPctPerHour)}% / '
                          '${context.l10n.imagesPerHour(fmtInt(usage.imagesPerHour))}',
              ),
              _divider(context),
              _row(context, context.l10n.timeToFull, _fmtDaysToFull(usage)),
            ] else ...[
              // 电池缺席时**说明白为什么**,不要静默少一块。两种缺席原因对用户的
              // 意思完全不同:非 Opus 是没这项权益、Opus 却拿不到则说明接口那三个
              // 字段名对不上了(它们是从官方前端扒的,官方没承诺过)—— 后一条
              // 得让人看见。
              _divider(context),
              _row(
                context,
                context.l10n.nai5Quota,
                sub == null
                    ? '—'
                    : (sub.tier == 3
                          ? context.l10n.notProvided
                          : context.l10n.opusOnly),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 额度卡:大号百分比 + 电池条 + 折算张数。弹层里唯一带底色的一块 ——
/// 它是这张表的主角,其余都是配它的读数。
class UsageCard extends StatelessWidget {
  const UsageCard({super.key, required this.usage});

  final NaiUsage usage;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final color = usageColor(context, usage);
    final tomorrow = (usage.batteryPct + usage.refillPctPerDay).clamp(
      0.0,
      usage.fullPct,
    );
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 13),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                context.l10n.nai5Quota,
                style: context.texts.bodyMedium!.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              Text(
                _fmtPct(usage.batteryPct),
                style: mono(
                  context,
                  size: 26,
                  weight: FontWeight.w700,
                ).copyWith(color: color, height: 1),
              ),
              // 加购额度跟在后面,颜色同电池条上的加购段
              if (usage.extraPct > 0)
                Text(
                  '+${_fmtPct(usage.extraPct)}',
                  style: mono(
                    context,
                    size: 26,
                    weight: FontWeight.w700,
                  ).copyWith(color: scheme.tertiary, height: 1),
                ),
              Text(
                '%',
                style: mono(
                  context,
                  size: 15,
                  weight: FontWeight.w700,
                ).copyWith(color: color),
              ),
            ],
          ),
          const SizedBox(height: 10),
          UsageBar(usage: usage, height: 10),
          const SizedBox(height: 9),
          Row(
            children: [
              Text(
                context.l10n.aboutImages(fmtInt(usage.imagesRemaining)),
                style: context.texts.bodySmall!.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 12),
              // 英文的「已用尽」那句长,放不下时截断
              Expanded(
                child: Text(
                  // 已耗尽时不报「明天到几成」:只知道跌破了 0,不知道跌了多深。
                  usage.isNegative
                      ? context.l10n.quotaExhausted
                      : (usage.refillPctPerDay <= 0
                            ? context.l10n.quotaFull
                            : context.l10n.quotaIn24h(_fmtPct(tomorrow))),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: context.texts.bodySmall!.copyWith(
                    color: usage.isNegative ? color : scheme.outline,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

Widget _row(BuildContext context, String label, String value) {
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 11),
    child: Row(
      children: [
        Text(
          label,
          style: context.texts.bodyMedium!.copyWith(
            color: context.scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(width: 12),
        // 值这边**不能**再摆 Spacer:它跟 Flexible 一样是弹性子项,两者会把余量
        // 对半分,值只拿到一半宽度 —— 明明放得下也提前打省略号。让 Flexible 独占
        // 余量、文字自己右对齐就行。
        Expanded(
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.right,
            style: context.texts.bodyMedium!.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    ),
  );
}

Widget _divider(BuildContext context) => Divider(
  height: 1,
  thickness: 1,
  indent: 4,
  endIndent: 4,
  color: context.scheme.outlineVariant.withValues(alpha: .4),
);

/// 百分比:按位数取整后**抹掉尾随的零**,免得一列读数里只有它拖着个空转的小数位。
String _fmtPct(double v, {int digits = 1}) {
  var s = v.toStringAsFixed(digits);
  if (s.contains('.')) {
    s = s.replaceFirst(RegExp(r'0+$'), '');
    if (s.endsWith('.')) s = s.substring(0, s.length - 1);
  }
  return s;
}

/// 回充速率专用:小时量级的数常在 0.6 这一档,一位小数不够用(0.04 会显示成 0),
/// 所以小于 1 时给两位。大于 1 照常一位。
String _fmtRate(double v) => _fmtPct(v, digits: v >= 1 ? 1 : 2);

/// 距充满:满电直说满电,不到一天报小时,否则报天。
String _fmtDaysToFull(NaiUsage u) {
  if (u.batteryPct >= u.fullPct) return l10nNow.quotaFull;
  final d = u.daysToFull;
  if (d == null) return '—';
  if (d < 1) return l10nNow.aboutHours((d * 24).round());
  return l10nNow.aboutDays(_fmtPct(d));
}
