import 'package:flutter/material.dart';

import '../../core/theme/app_skin.dart';
import '../../core/theme/app_theme.dart';

/// 统计三页共用的小件:范围 chips、指标格、卡容器、流水行、热力图卡。

class StatsCard extends StatelessWidget {
  const StatsCard({super.key, required this.child, this.padding});

  final Widget child;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) => Lifted(
    radius: BorderRadius.circular(16),
    child: Container(
      padding: padding ?? const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
      ),
      child: child,
    ),
  );
}

/// 指标格:小图标 + 标签一行,数值一行。
/// [loading] 期间数值位是占位块;拉完仍为 null 才显示「—」。
class StatTile extends StatelessWidget {
  const StatTile({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    this.suffix,
    this.loading = false,
  });

  final IconData icon;
  final String label;
  final String? value;
  final String? suffix;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 14, color: scheme.onSurfaceVariant),
            const SizedBox(width: 5),
            Text(
              label,
              style: context.texts.labelSmall!.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        if (loading && value == null)
          SkeletonText(
            sample: '0,000',
            style: mono(context, size: 17),
            width: 52,
          )
        else
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(value ?? '—', style: mono(context, size: 17)),
              if (suffix != null) ...[
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    suffix!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.texts.labelSmall!.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ],
          ),
      ],
    );
  }
}

class _Pulse extends StatefulWidget {
  const _Pulse({required this.child});

  final Widget child;

  @override
  State<_Pulse> createState() => _PulseState();
}

class _PulseState extends State<_Pulse> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 减弱动态效果时停在半亮,不呼吸
    _c.loopUnlessReduced(context, reverse: true);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: Tween<double>(
      begin: .45,
      end: 1,
    ).animate(CurvedAnimation(parent: _c, curve: Curves.easeInOut)),
    child: widget.child,
  );
}

/// 定尺寸加载占位块(图表区等自身高度确定的场合)。
class SkeletonBox extends StatelessWidget {
  const SkeletonBox({
    super.key,
    required this.width,
    required this.height,
    this.radius = 6,
  });

  final double width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) => _Pulse(
    child: Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: context.scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(radius),
      ),
    ),
  );
}

/// 文字位加载占位:用一段透明的 [sample] 文字按同一 [style] 撑出行高,
/// 骨架条画在其中。**这是防高度跳变的关键**——加载态与最终文本占位
/// 完全一致,数字到位时不会把下面的内容顶动。
class SkeletonText extends StatelessWidget {
  const SkeletonText({
    super.key,
    required this.sample,
    required this.style,
    this.width,
  });

  /// 撑高度用的样本(取该位最可能的最长值,如 '0,000')。
  final String sample;
  final TextStyle style;

  /// 骨架条宽度;null = 与样本同宽。
  final double? width;

  @override
  Widget build(BuildContext context) {
    final bar = _Pulse(
      child: Container(
        width: width,
        height: (style.fontSize ?? 14) * .74,
        decoration: BoxDecoration(
          color: context.scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(5),
        ),
      ),
    );
    return Stack(
      alignment: Alignment.centerLeft,
      children: [
        Opacity(opacity: 0, child: Text(sample, style: style, maxLines: 1)),
        width == null ? Positioned.fill(child: bar) : bar,
      ],
    );
  }
}

/// 流水行:圆角图标块 + 标题/副行 + 尾注。
class LedgerRow extends StatelessWidget {
  const LedgerRow({
    super.key,
    required this.icon,
    required this.title,
    this.sub,
    this.trailing,
    this.trailingColor,
    this.iconColor,
  });

  final IconData icon;
  final String title;
  final String? sub;
  final String? trailing;
  final Color? trailingColor;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(
              icon,
              size: 16,
              color: iconColor ?? scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: context.texts.bodyMedium),
                if (sub != null)
                  Text(
                    sub!,
                    style: context.texts.labelSmall!.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          if (trailing != null)
            Text(
              trailing!,
              style: mono(
                context,
                size: 12,
                color: trailingColor ?? scheme.primary,
              ),
            ),
        ],
      ),
    );
  }
}

/// 卡内分隔线。
class CardDivider extends StatelessWidget {
  const CardDivider({super.key});

  @override
  Widget build(BuildContext context) =>
      Divider(height: 16, thickness: .5, color: context.scheme.outlineVariant);
}
