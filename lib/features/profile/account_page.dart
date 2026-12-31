import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/auth/nai_keys.dart';
import '../../core/net/nai_client.dart';
import '../../core/net/nai_key_status.dart';
import '../../core/net/nai_proxy.dart';
import '../../core/theme/app_skin.dart';
import '../../core/theme/app_theme.dart';
import '../generate/widgets/common.dart' show sharedAxisRoute;
import '../stats/stats_providers.dart' show fmtInt;
import 'token_manage_page.dart';
import '../../core/util/haptics.dart';
import '../../l10n/l10n.dart';

/// 管理参与生成的账号、主账号和官方接口代理。
class AccountPage extends ConsumerStatefulWidget {
  const AccountPage({super.key});

  @override
  ConsumerState<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends ConsumerState<AccountPage> {
  void _openTokens() =>
      Navigator.of(context).push(sharedAxisRoute(const TokenManagePage()));

  Future<void> _makePrimary(String id) async {
    await ref.read(naiKeysStoreProvider.notifier).makePrimary(id);
    if (mounted) Haptics.selection();
  }

  @override
  Widget build(BuildContext context) {
    final keys = ref.watch(naiKeysStoreProvider).value ?? const <NaiKey>[];
    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.accountAccess)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
        children: [
          _TokenCard(
            keys: keys,
            onPrimary: _makePrimary,
            onManage: _openTokens,
          ),
          const SizedBox(height: 12),
          _ProxyCard(
            on: ref.watch(naiProxyProvider),
            onChanged: (v) => ref.read(naiProxyProvider.notifier).set(v),
          ),
        ],
      ),
    );
  }
}

/// 「账号与接入」里的 Token 卡:参与生成的令牌一块一块摆出来(一行两块,
/// 点哪块哪块就是主账号)、左下角是这几个号加起来的点数与额度、
/// 右下角进[TokenManagePage]。
///
/// 这里**没有接口地址**:地址跟着每把令牌走(见 [NaiKey.endpoint]),在
/// [TokenManagePage] 的「添加令牌 → 第三方」里和 key 一起填。
///
/// 只摆**真会被用到**的:这一块回答的是「现在直连拿哪几个号在跑」,没勾并发
/// 生成的属于管理范畴,归二级页。细节(完整读数、单项开关、增删)也全在二级页。
///
/// 最多摆 [_kQuickSwitchMax] 块:这张卡是「随手换个号」,不是号池的全景。
class _TokenCard extends StatelessWidget {
  const _TokenCard({
    required this.keys,
    required this.onPrimary,
    required this.onManage,
  });

  /// 已存的全部 Key(含没参与生成的;下面只摆参与的那几块)。
  final List<NaiKey> keys;

  /// 换主账号(圆钮选中了谁)。
  final ValueChanged<String> onPrimary;
  final VoidCallback onManage;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    // 摆出来的就是**真会被用到**的:主账号恒在,副账号勾了任一个参与条件才算。
    final on = [
      for (final k in keys)
        if (k.joins) k,
    ];
    final shown = _quickSwitchSlice(on);

    return Lifted(
      radius: BorderRadius.circular(16),
      child: Material(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 15, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    'NovelAI Token',
                    style: context.texts.labelMedium!.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  _StatusChip(
                    saved: on.isNotEmpty,
                    onLabel: context.l10n.accountsCount(on.length),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (on.isEmpty)
                Text(
                  keys.isEmpty
                      ? context.l10n.tokenNeededHint
                      : context.l10n.tokensNoneJoined(keys.length),
                  style: context.texts.labelSmall!.copyWith(
                    color: keys.isEmpty ? scheme.outline : scheme.error,
                  ),
                )
              else
                // 圆钮在这儿也能换主账号 —— 不必为了换个号专门进二级页。
                // 分组套在整片外面,每块只报自己的 id(同令牌管理页)。
                RadioGroup<String>(
                  groupValue: naiPrimaryKey(keys)?.id,
                  onChanged: (id) {
                    if (id != null) onPrimary(id);
                  },
                  child: Column(
                    children: [
                      // 一行两块:一块只写名字(或尾号)+ 档位,认得出是谁就够了。
                      // 更细的读数在二级页,这里挤三块就只剩省略号了。
                      for (var i = 0; i < shown.length; i += 2)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: _KeyChipTile(
                                  k: shown[i],
                                  onTap: () => onPrimary(shown[i].id),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: i + 1 < shown.length
                                    ? _KeyChipTile(
                                        k: shown[i + 1],
                                        onTap: () => onPrimary(shown[i + 1].id),
                                      )
                                    // 奇数个时留空占位,免得最后那块拉成整行宽
                                    : const SizedBox.shrink(),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              Row(
                children: [
                  // 左下角是这几个号**加起来**的家底:单个号的读数在二级页,
                  // 这里要回答的是「直连这条路现在总共还剩多少」。
                  Expanded(child: _TotalsLine(keys: on)),
                  const SizedBox(width: 10),
                  OutlinedButton.icon(
                    onPressed: onManage,
                    icon: const Icon(Icons.tune, size: 17),
                    label: Text(context.l10n.manageTokens),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 40),
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 代理开关:官方那几把改经 Plana 的 Worker 转发(见 `kNaiProxyBase`),
/// 手机够不着 NovelAI 时开。第三方的 key 不受影响。
///
/// 单独一张而不塞进上面的 Token 卡:那张只摆号不摆地址,这个开关也不属于
/// 哪一把 Key。
class _ProxyCard extends StatelessWidget {
  const _ProxyCard({required this.on, required this.onChanged});

  final bool on;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Lifted(
      radius: BorderRadius.circular(16),
      child: Material(
        color: context.scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: SwitchListTile(
          value: on,
          onChanged: onChanged,
          title: Text(
            context.l10n.naiProxy,
            style: context.texts.bodyMedium!.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Text(
            kNaiProxyHint,
            style: context.texts.labelSmall!.copyWith(
              color: context.scheme.outline,
            ),
          ),
          contentPadding: const EdgeInsets.fromLTRB(16, 2, 10, 2),
        ),
      ),
    );
  }
}

/// 账号页这张卡最多摆几块。存得下十几把,但这里是「随手换个号」的地方:
/// 超过显示上限时，在令牌管理页查看全部账号。
/// 调顺序的、增删的都在[TokenManagePage]。
const _kQuickSwitchMax = 6;

/// 摆哪几块:按令牌管理页里的顺序取前 [_kQuickSwitchMax] 个 —— 常用的自己拖到
/// 前面去。**主账号一定在里面**:它排在第七往后时顶掉末位那块,不然这片圆钮
/// 一个都不亮,看着就是「没选中任何账号」。
List<NaiKey> _quickSwitchSlice(List<NaiKey> on) {
  if (on.length <= _kQuickSwitchMax) return on;
  final head = on.take(_kQuickSwitchMax).toList();
  final at = on.indexWhere((k) => k.primary);
  // at < 0 也走这支:一把都没认领主账号时本来就没有圆钮该亮,不必顶谁。
  if (at < _kQuickSwitchMax) return head;
  return [...head.take(_kQuickSwitchMax - 1), on[at]];
}

/// 参与生成的这几个号**加起来**的点数与额度 —— 只算 app 真会动用的那部分:
/// 点数只加勾了「参与点数生成」的号,额度只加勾了「参与免费生成」的号。只参与
/// 免费生成的号,它的点数一分都不会被花,算进来就是虚数。
///
/// 额度按**相加**算(两个号各 87% / 50% → 137%),不是取平均:平均水位看着像
/// 单号的电量,跟「一共还能出多少张」对不上 —— 这套口径与 [NaiUsageX.totalPct]
/// 一致，加购额度也算在内。
///
/// 还没查到的号不计入,所以查询过程中数字是**往上长**的,不会先给个偏小的定值。
class _TotalsLine extends ConsumerWidget {
  const _TotalsLine({required this.keys});

  final List<NaiKey> keys;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = context.scheme;
    final small = context.texts.labelSmall!;
    if (keys.isEmpty) return const SizedBox.shrink();

    var anlas = 0;
    var pct = 0.0;
    var got = 0;
    var hasUsage = false;
    for (final k in keys) {
      final sub = ref.watch(naiKeyStatusProvider(naiTargetOf(k))).value;
      if (sub == null) continue;
      got++;
      if (k.joinPaid) anlas += sub.anlas;
      final u = sub.usage;
      if (u != null && k.joinFree) {
        hasUsage = true;
        pct += u.totalPct;
      }
    }
    if (got == 0) {
      return Text(
        context.l10n.queryingAccount,
        style: small.copyWith(color: scheme.outline),
      );
    }
    return Text(
      [
        'Anlas ${fmtInt(anlas)}',
        // 额度只有拿得到才写:官方没承诺过这块字段,读不到就干脆不提。
        if (hasUsage) context.l10n.quotaPct(pct.round()),
      ].join(' · '),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: small.copyWith(
        color: scheme.onSurfaceVariant,
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

/// 一块令牌缩略:圆钮 + 名字/尾号 + 档位。**整块可点**,点了就换主账号 ——
/// 圆钮本身只有二十来像素,单指点它容易落空。
class _KeyChipTile extends ConsumerWidget {
  const _KeyChipTile({required this.k, required this.onTap});

  final NaiKey k;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = context.scheme;
    final named = k.label.trim().isNotEmpty;
    final tier = ref.watch(naiKeyStatusProvider(naiTargetOf(k))).value;
    final onSel = context.onSolidFill(scheme.onPrimaryContainer);
    return AnimatedContainer(
      duration: Motion.fast,
      curve: Motion.standard,
      decoration: BoxDecoration(
        color: k.primary
            ? context.solidFill(scheme.primaryContainer)
            : scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(11),
        // 描边两态同宽,只变色 —— 变宽度会让两列跟着抖。
        border: Border.all(
          color: k.primary ? scheme.primary : Colors.transparent,
        ),
      ),
      // 内边距在 InkWell **里面**:搁在外层 AnimatedContainer 上的话,水波只
      // 铺到内容区,右边那截 padding 落在水波之外 —— 看着就是「按下去比色块小
      // 一圈」。圆角也跟外层对齐(11),不然水波的角会切在色块角里面。
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(11),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: k.primary ? null : onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(2, 3, 10, 3),
            child: Row(
              children: [
                // 圆钮不接手势:点在它上面时只出一小圈水波,和点别处不是一个反馈。
                IgnorePointer(
                  child: Radio<String>(
                    value: k.id,
                    fillColor: k.primary && context.skin.float
                        ? WidgetStatePropertyAll(onSel)
                        : null,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                  ),
                ),
                const SizedBox(width: 2),
                Expanded(
                  child: Text(
                    naiKeyTitle(k),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: named
                        ? context.texts.labelMedium!.copyWith(
                            fontWeight: FontWeight.w600,
                            color: k.primary ? onSel : null,
                          )
                        : mono(
                            context,
                            size: 11.5,
                          ).copyWith(color: k.primary ? onSel : null),
                  ),
                ),
                // 档位查到了才写:查询中/失败时这块留空,不占位、不闪动。
                if (tier != null) ...[
                  const SizedBox(width: 6),
                  Text(
                    naiTierName(tier.tier),
                    style: context.texts.labelSmall!.copyWith(
                      color: k.primary
                          ? onSel.withValues(alpha: .8)
                          : scheme.outline,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.saved, this.onLabel});

  final bool saved;
  final String? onLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final Color bg = saved
        ? context.solidFill(scheme.primaryContainer)
        : scheme.surfaceContainerHighest;
    final Color fg = saved
        ? context.onSolidFill(scheme.onPrimaryContainer)
        : scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            saved ? Icons.check_circle : Icons.error_outline,
            size: 14,
            color: fg,
          ),
          const SizedBox(width: 5),
          Text(
            saved ? onLabel ?? context.l10n.statusSaved : context.l10n.notSet,
            style: context.texts.labelMedium!.copyWith(
              color: fg,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
