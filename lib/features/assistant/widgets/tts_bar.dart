/// 对话底下的朗读控制条:读着哪条,就在输入框上面浮出来;读完、点叉就收起。
///
///     ╭───────────────────────────────────────────────────────╮
///     │ ⏮  ⏸  ⏭   这一句正在念的文字……              3/12  1.25× ✕ │
///     │            ∿∿∿∿∿∿∿∿∿∿∿∿──────────────────────────●      │
///     ╰───────────────────────────────────────────────────────╯
///
/// 进度按整条回复的字数折算,可以点、可以拖:拖的时候上面那行换成手指底下那一句,
/// 松手从那儿读(合成过的段走缓存,不重复花钱)。读着时波浪缓缓流动,暂停时压平。
/// 播放键读着是圆角方块、停着是圆(M3 Expressive 的形变)。没读出来的那段停住,
/// 文字换成提示,播放键变成重试。语速点一下换一档,存进设置。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_skin.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/ui/expressive/wavy_progress.dart';
import '../../../core/ui/fade_rise.dart';
import '../../../core/util/haptics.dart';
import '../../../l10n/l10n.dart';
import '../tts/tts_config.dart';
import '../tts/tts_player.dart';

/// 语速档位:点一下换下一档,最后一档回到第一档。
const kTtsSpeeds = [0.75, 1.0, 1.25, 1.5, 2.0];

/// [rate] 的下一档。
double nextTtsSpeed(double rate) =>
    kTtsSpeeds.firstWhere((s) => s > rate + .01, orElse: () => kTtsSpeeds[0]);

String _speedLabel(double r) {
  final s = r.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '');
  return '${s.endsWith('.0') ? s.substring(0, s.length - 2) : s}×';
}

class TtsBar extends ConsumerWidget {
  const TtsBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final show = ref.watch(
      ttsPlayerProvider.select((p) => p.active && p.key != kTtsPreviewKey),
    );
    return AnimatedSize(
      duration: Motion.medium,
      curve: Motion.emphasized,
      alignment: Alignment.bottomCenter,
      child: AnimatedSwitcher(
        duration: Motion.medium,
        switchInCurve: Motion.emphasized,
        switchOutCurve: Motion.standard,
        transitionBuilder: FadeRise.transition(dy: .25),
        child: show
            ? const _Panel(key: ValueKey('tts-bar'))
            : const SizedBox(width: double.infinity),
      ),
    );
  }
}

class _Panel extends ConsumerStatefulWidget {
  const _Panel({super.key});

  @override
  ConsumerState<_Panel> createState() => _PanelState();
}

class _PanelState extends ConsumerState<_Panel> {
  /// 正在拖的位置(整条的 0–1);没在拖为 null。
  double? _drag;

  TtsPlayer get _player => ref.read(ttsPlayerProvider.notifier);

  @override
  Widget build(BuildContext context) {
    final p = ref.watch(ttsPlayerProvider);
    final rate = ref.watch(
      ttsConfigProvider.select((c) => c.value?.rate ?? 1.0),
    );
    final scheme = context.scheme;
    final l = context.l10n;
    final radius = BorderRadius.circular(20);
    // 拖着时预览手指底下那一句
    final shown = switch (_drag) {
      final d? => p.locate(d).$1,
      null => p.index,
    };
    final line = shown < p.total ? p.parts[shown] : '';
    final failed = p.failed && _drag == null;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Lifted(
        radius: radius,
        child: Material(
          color: context.raisedFill(scheme.surfaceContainerHigh),
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 6, 6),
            child: Row(
              children: [
                IconButton(
                  tooltip: l.ttsPrevious,
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    Haptics.selection();
                    _player.previous();
                  },
                  icon: const Icon(Icons.skip_previous_rounded),
                ),
                _PlayButton(phase: p.phase, failed: p.failed),
                IconButton(
                  tooltip: l.ttsNext,
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    Haptics.selection();
                    _player.next();
                  },
                  icon: const Icon(Icons.skip_next_rounded),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: AnimatedSwitcher(
                              duration: Motion.fast,
                              switchInCurve: Motion.standard,
                              switchOutCurve: Motion.standard,
                              layoutBuilder: (cur, prev) => Stack(
                                alignment: Alignment.centerLeft,
                                children: [...prev, ?cur],
                              ),
                              child: Text(
                                failed ? l.ttsRetry : line,
                                key: ValueKey(failed ? -1 : shown),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: context.texts.labelMedium!.copyWith(
                                  color: failed
                                      ? scheme.error
                                      : scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '${shown + 1}/${p.total}',
                            style: mono(
                              context,
                              size: 10.5,
                              weight: FontWeight.w500,
                              color: scheme.outline,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      _SeekBar(
                        value: _drag ?? p.overall,
                        dragging: _drag != null,
                        flowing: p.phase == TtsPhase.playing && _drag == null,
                        color: failed ? scheme.error : scheme.primary,
                        onDrag: (v) => setState(() => _drag = v),
                        onSeek: (v) {
                          setState(() => _drag = null);
                          Haptics.selection();
                          _player.seekTo(v);
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 4),
                _SpeedChip(
                  label: _speedLabel(rate),
                  semantics: l.ttsSpeed(_speedLabel(rate)),
                  onTap: () {
                    Haptics.selection();
                    _player.setRate(nextTtsSpeed(rate));
                  },
                ),
                IconButton(
                  tooltip: l.ttsStop,
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    Haptics.selection();
                    _player.stop();
                  },
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 播放 / 暂停 / 重试。读着是圆角方块,停着是圆:形状一变就知道状态变了。
class _PlayButton extends ConsumerWidget {
  const _PlayButton({required this.phase, required this.failed});

  final TtsPhase phase;
  final bool failed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = context.scheme;
    final l = context.l10n;
    final reduced = Motion.reduced(context);
    final busy = phase == TtsPhase.loading || phase == TtsPhase.playing;
    final bg = failed ? scheme.errorContainer : scheme.primaryContainer;
    final fg = failed ? scheme.onErrorContainer : scheme.onPrimaryContainer;
    final Widget glyph = switch (phase) {
      TtsPhase.loading => SizedBox.square(
        key: const ValueKey('loading'),
        dimension: 18,
        child: CircularProgressIndicator(strokeWidth: 2.2, color: fg),
      ),
      TtsPhase.playing => Icon(
        Icons.pause_rounded,
        key: const ValueKey('pause'),
        color: fg,
      ),
      _ when failed => Icon(
        Icons.replay_rounded,
        key: const ValueKey('retry'),
        color: fg,
      ),
      _ => Icon(
        Icons.play_arrow_rounded,
        key: const ValueKey('play'),
        color: fg,
      ),
    };
    final tip = failed
        ? l.ttsRetryShort
        : busy
        ? l.ttsPause
        : l.ttsResume;
    return Tooltip(
      message: tip,
      child: Semantics(
        button: true,
        label: tip,
        child: AnimatedContainer(
          duration: reduced ? Duration.zero : Motion.medium,
          curve: Motion.spatialFast,
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(busy ? 13 : 21),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              customBorder: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(busy ? 13 : 21),
              ),
              onTap: () {
                Haptics.selection();
                final n = ref.read(ttsPlayerProvider.notifier);
                busy ? n.pause() : n.resume();
              },
              child: Center(
                child: AnimatedSwitcher(
                  duration: Motion.fast,
                  switchInCurve: Motion.standard,
                  switchOutCurve: Motion.standard,
                  transitionBuilder: (child, a) => FadeTransition(
                    opacity: a,
                    child: reduced
                        ? child
                        : ScaleTransition(
                            scale: Tween(begin: .6, end: 1.0).animate(
                              CurvedAnimation(
                                parent: a,
                                curve: Motion.spatialFast,
                              ),
                            ),
                            child: child,
                          ),
                  ),
                  child: glyph,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 可点可拖的波浪进度条。拖的时候冒出一颗圆点跟着手指。
class _SeekBar extends StatelessWidget {
  const _SeekBar({
    required this.value,
    required this.dragging,
    required this.flowing,
    required this.color,
    required this.onDrag,
    required this.onSeek,
  });

  final double value;
  final bool dragging;

  /// 读着:波浪起伏流动;停着、拖着压平。
  final bool flowing;
  final Color color;
  final ValueChanged<double> onDrag;
  final ValueChanged<double> onSeek;

  static const _stroke = 3.5;
  static const _amp = 2.4;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth;
        double at(double dx) => w <= 0 ? 0 : (dx / w).clamp(0.0, 1.0);
        return Semantics(
          slider: true,
          label: context.l10n.ttsProgress,
          value: '${(value * 100).round()}%',
          increasedValue: '${((value + .05).clamp(0, 1) * 100).round()}%',
          decreasedValue: '${((value - .05).clamp(0, 1) * 100).round()}%',
          onIncrease: () => onSeek((value + .05).clamp(0.0, 1.0)),
          onDecrease: () => onSeek((value - .05).clamp(0.0, 1.0)),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) => onSeek(at(d.localPosition.dx)),
            onHorizontalDragStart: (d) => onDrag(at(d.localPosition.dx)),
            onHorizontalDragUpdate: (d) => onDrag(at(d.localPosition.dx)),
            onHorizontalDragEnd: (_) {
              if (dragging) onSeek(value);
            },
            onHorizontalDragCancel: () {
              if (dragging) onSeek(value);
            },
            child: SizedBox(
              height: 20,
              child: Stack(
                alignment: Alignment.centerLeft,
                clipBehavior: Clip.none,
                children: [
                  // 波浪起伏的高度跟着读 / 停慢慢变,不一下子压平
                  TweenAnimationBuilder<double>(
                    tween: Tween(end: flowing ? _amp : 0),
                    duration: Motion.medium,
                    curve: Motion.standard,
                    builder: (_, amp, _) => SizedBox(
                      height: _stroke + _amp * 2,
                      child: Center(
                        child: WavyLinearProgressIndicator(
                          value: value,
                          smooth: !dragging,
                          color: color,
                          trackColor: scheme.secondaryContainer,
                          strokeWidth: _stroke,
                          amplitude: amp,
                          wavelength: 26,
                          gap: 3,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    left: (w * value - 7).clamp(-7.0, w - 7),
                    child: AnimatedScale(
                      scale: dragging ? 1 : 0,
                      duration: Motion.fast,
                      curve: Motion.spatialFast,
                      child: Container(
                        width: 14,
                        height: 14,
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SpeedChip extends StatelessWidget {
  const _SpeedChip({
    required this.label,
    required this.semantics,
    required this.onTap,
  });

  final String label;
  final String semantics;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Semantics(
      button: true,
      label: semantics,
      excludeSemantics: true,
      child: Tooltip(
        message: semantics,
        child: Material(
          color: scheme.secondaryContainer.withValues(alpha: .7),
          borderRadius: BorderRadius.circular(9),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
              child: AnimatedSwitcher(
                duration: Motion.fast,
                transitionBuilder: FadeRise.transition(dy: .4),
                child: Text(
                  label,
                  key: ValueKey(label),
                  style: mono(
                    context,
                    size: 11.5,
                    color: scheme.onSecondaryContainer,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
