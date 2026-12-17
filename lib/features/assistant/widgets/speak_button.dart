/// AI 回复底下那颗朗读键:点一下读这条,再点暂停,暂停着点继续。停、跳句、拖进度在
/// 输入框上面那条控制条(tts_bar.dart)里。
///
///     🔈           ← 没在读
///     ◌            ← 合成中
///     ▁▃▅          ← 正在读:三根跳动的音量条,点了暂停
///     ▶            ← 暂停着,点了接着读
///     ↻            ← 卡在没读出来的那段,点了重试
///
/// 和用量那行同一个调子:不描边,压在气泡底下的一枚小注解;读着的时候垫一层很淡的
/// 主色底,一眼看得出是哪条在出声。「减弱动态效果」时音量条不跳,停成高低三根。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/util/haptics.dart';
import '../../../l10n/l10n.dart';
import '../tts/tts_player.dart';

class SpeakButton extends ConsumerWidget {
  const SpeakButton({super.key, required this.id, required this.text});

  /// 消息 id。
  final String id;

  /// 要念的原文(Markdown,念之前会清洗)。
  final String text;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (phase, failed) = ref.watch(
      ttsPlayerProvider.select(
        (p) => p.on(id) ? (p.phase, p.failed) : (TtsPhase.idle, false),
      ),
    );
    final scheme = context.scheme;
    final l = context.l10n;
    final reduced = Motion.reduced(context);
    final on = phase != TtsPhase.idle;
    final tip = switch (phase) {
      TtsPhase.idle => l.ttsSpeak,
      TtsPhase.loading || TtsPhase.playing => l.ttsPause,
      TtsPhase.paused => failed ? l.ttsRetryShort : l.ttsResume,
    };
    final Widget glyph = switch (phase) {
      TtsPhase.idle => Icon(
        Icons.volume_up_rounded,
        key: const ValueKey(TtsPhase.idle),
        size: 16,
        color: scheme.onSurfaceVariant,
      ),
      TtsPhase.loading => SizedBox.square(
        key: const ValueKey(TtsPhase.loading),
        dimension: 13,
        child: CircularProgressIndicator(
          strokeWidth: 1.8,
          color: scheme.primary,
        ),
      ),
      TtsPhase.playing => _Bars(
        key: const ValueKey(TtsPhase.playing),
        color: scheme.primary,
        animate: !reduced,
      ),
      TtsPhase.paused when failed => Icon(
        Icons.replay_rounded,
        key: const ValueKey('failed'),
        size: 16,
        color: scheme.error,
      ),
      TtsPhase.paused => Icon(
        Icons.play_arrow_rounded,
        key: const ValueKey(TtsPhase.paused),
        size: 17,
        color: scheme.primary,
      ),
    };
    return Semantics(
      button: true,
      label: tip,
      child: Tooltip(
        message: tip,
        child: AnimatedContainer(
          duration: Motion.fast,
          curve: Motion.standard,
          decoration: BoxDecoration(
            color: on
                ? scheme.primary.withValues(alpha: .10)
                : scheme.primary.withValues(alpha: 0),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Material(
            type: MaterialType.transparency,
            borderRadius: BorderRadius.circular(9),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () {
                Haptics.selection();
                ref.read(ttsPlayerProvider.notifier).toggle(id, text);
              },
              child: SizedBox(
                width: 32,
                height: 26,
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
                              scale: Tween(begin: .55, end: 1.0).animate(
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
      ),
    );
  }
}

/// 三根错开相位起伏的音量条。
class _Bars extends StatefulWidget {
  const _Bars({super.key, required this.color, required this.animate});

  final Color color;
  final bool animate;

  @override
  State<_Bars> createState() => _BarsState();
}

class _BarsState extends State<_Bars> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  @override
  void initState() {
    super.initState();
    if (widget.animate) _c.repeat();
  }

  @override
  void didUpdateWidget(_Bars old) {
    super.didUpdateWidget(old);
    if (widget.animate && !_c.isAnimating) {
      _c.repeat();
    } else if (!widget.animate && _c.isAnimating) {
      _c.stop();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 14,
    height: 13,
    child: AnimatedBuilder(
      animation: _c,
      builder: (context, _) =>
          CustomPaint(painter: _BarsPainter(widget.color, _levels())),
    ),
  );

  /// 每根条 0–1 的高度。静止时摆成中、高、低。
  List<double> _levels() {
    if (!widget.animate) return const [.55, 1, .7];
    final t = _c.value * 2 * math.pi;
    return [
      for (var i = 0; i < 3; i++)
        .3 + .7 * (.5 + .5 * math.sin(t * (i == 1 ? 2 : 1) + i * 2.1)),
    ];
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter(this.color, this.levels);

  final Color color;
  final List<double> levels;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    const w = 2.6;
    final gap = (size.width - w * levels.length) / (levels.length - 1);
    for (var i = 0; i < levels.length; i++) {
      final h = size.height * levels[i];
      final x = i * (w + gap);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, (size.height - h) / 2, w, h),
          const Radius.circular(w / 2),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) =>
      old.color != color ||
      old.levels[0] != levels[0] ||
      old.levels[1] != levels[1] ||
      old.levels[2] != levels[2];
}
