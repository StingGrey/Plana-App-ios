import 'package:flutter/material.dart';

import 'app_modals.dart';
import '../theme/app_theme.dart';
import '../../l10n/l10n.dart';

/// 参数说明 —— 文案取自 web 桌面端 `LeftSidebar.tsx` 的 `<HelpTip>`,**连行前缀
/// 一起原样保留**:web 改文案时对着 diff 覆盖即可,不用在这边重新排版。
///
/// 行前缀约定(与 web 一致):
///   `·`  → 要点条目
///   `💡` → 使用提示(单独一块高亮区展示)
///   其余 → 普通说明行
class ParamHelp {
  const ParamHelp(this._title, this._body) : _id = null;

  /// 文案在 ARB 里,按界面语言取(见 [_helpTitle] / [_helpBody])。
  const ParamHelp.l10n(String id) : _id = id, _title = '', _body = '';

  final String? _id;
  final String _title;
  final String _body;

  String get title => switch (_id) {
    final id? => _helpTitle(l10nNow, id),
    null => _title,
  };

  String get body => switch (_id) {
    final id? => _helpBody(l10nNow, id),
    null => _body,
  };

  /// 说明区:`(是否列表项, 文本)`。
  List<(bool, String)> get points => [
    for (final l in _lines)
      if (!_isTip(l))
        l.startsWith('·') ? (true, l.substring(1).trim()) : (false, l),
  ];

  /// 使用提示区(已剥掉 💡 前缀)。
  List<String> get tips => [
    for (final l in _lines)
      if (_isTip(l)) l.replaceFirst(_tipHead, ''),
  ];

  List<String> get _lines => [
    for (final l in body.split('\n'))
      if (l.trim().isNotEmpty) l.trim(),
  ];

  // 💡 后可以没有空格(web 的 Noise Schedule 就是这么写的),用 \s* 兜住。
  static final _tipHead = RegExp(r'^(💡|⚠️|⚠)\s*');

  static bool _isTip(String l) => _tipHead.hasMatch(l);
}

/// 全部参数说明的单一出处。
///
/// web 角色参考的两条提示里有「点击数字框可输入负值」——
/// app 的强度/保真度下限就是 0,照抄会教出一个做不到的操作,已删。
abstract final class Help {
  // ---- 画布 ----
  // app 独有的功能,web 没有对应的 HelpTip。

  static const canvas = ParamHelp.l10n('canvas');

  // ---- 分辨率 ----
  // web 没有对应的 HelpTip,这条是 app 自写的。

  static const resolution = ParamHelp.l10n('resolution');

  // ---- 图生图 ----

  static const img2imgStrength = ParamHelp.l10n('img2imgStrength');

  static const img2imgNoise = ParamHelp.l10n('img2imgNoise');

  // ---- Vibe ----

  static const vibeStrength = ParamHelp.l10n('vibeStrength');

  static const normalizeVibe = ParamHelp.l10n('normalizeVibe');

  static const infoExtracted = ParamHelp.l10n('infoExtracted');

  // ---- 角色参考 ----

  static const charRefStrength = ParamHelp.l10n('charRefStrength');

  static const fidelity = ParamHelp.l10n('fidelity');

  // ---- 采样 ----

  static const steps = ParamHelp.l10n('steps');

  static const cfg = ParamHelp.l10n('cfg');

  static const varietyPlus = ParamHelp.l10n('varietyPlus');

  static const sampler = ParamHelp.l10n('sampler');

  static const noiseSchedule = ParamHelp.l10n('noiseSchedule');

  // ---- 修正 ----

  static const seed = ParamHelp.l10n('seed');

  static const cfgRescale = ParamHelp.l10n('cfgRescale');
}

/// 弹出参数说明。桌面端靠 hover 浮气泡,手机上没有 hover,也没地方稳稳浮一张
/// 卡片(参数本身就在 sheet 里),所以走底部弹层:拇指可达、挤不出屏幕。
Future<void> showParamHelp(BuildContext context, ParamHelp help) {
  return showAppSheet<void>(
    context: context,
    isScrollControlled: true, // 采样算法那条有 6 条要点,默认高度装不下
    useSafeArea: true,
    builder: (_) => _ParamHelpSheet(help),
  );
}

class _ParamHelpSheet extends StatelessWidget {
  const _ParamHelpSheet(this.help);

  final ParamHelp help;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final texts = context.texts;
    final tips = help.tips;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 2, 20, 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            help.title,
            style: texts.titleSmall!.copyWith(
              color: scheme.primary,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          Divider(color: scheme.primary.withValues(alpha: .25), height: 1),
          const SizedBox(height: 12),
          for (final (bullet, text) in help.points)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: bullet
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 6, right: 8),
                          child: Container(
                            width: 4,
                            height: 4,
                            decoration: BoxDecoration(
                              color: scheme.outline,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                        Expanded(child: _body(context, text)),
                      ],
                    )
                  : _body(context, text),
            ),
          if (tips.isNotEmpty) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: .09),
                border: Border(
                  left: BorderSide(
                    color: scheme.primary.withValues(alpha: .5),
                    width: 3,
                  ),
                ),
                borderRadius: const BorderRadius.horizontal(
                  right: Radius.circular(8),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '💡 使用提示',
                    style: texts.labelMedium!.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  for (final t in tips)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 6, right: 8),
                            child: Container(
                              width: 4,
                              height: 4,
                              decoration: BoxDecoration(
                                color: scheme.primary.withValues(alpha: .55),
                                shape: BoxShape.circle,
                              ),
                            ),
                          ),
                          Expanded(child: _body(context, t)),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _body(BuildContext context, String text) => Text(
    text,
    style: context.texts.bodyMedium!.copyWith(
      color: context.scheme.onSurfaceVariant,
      height: 1.45,
    ),
  );
}

/// 参数标签 + 尾随问号。**整条标签带都是靶子**,问号只是「这里有说明」的视觉
/// 提示 —— 照搬 web 那个 12px 图标做点击区,手机上基本按不中。
class HelpLabel extends StatelessWidget {
  const HelpLabel({
    super.key,
    required this.text,
    required this.help,
    this.style,
    this.iconSize = 16,
  });

  final String text;
  final ParamHelp help;
  final TextStyle? style;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => showParamHelp(context, help),
      child: Padding(
        // 只加 4:标签行本身才 18dp 高,配上整行宽度已经够按了,
        // 再撑就把卡片里那几对滑杆的节奏拉散。
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Flexible(
              child: Text(
                text,
                style: style,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 5),
            Icon(
              Icons.help_outline,
              size: iconSize,
              color: context.scheme.outline,
            ),
          ],
        ),
      ),
    );
  }
}

/// 光秃秃的问号按钮 —— 给挂不上 [HelpLabel] 的控件用(输入框、chip)。
class HelpDot extends StatelessWidget {
  const HelpDot(this.help, {super.key, this.size = 34, this.iconSize = 19});

  final ParamHelp help;
  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    return InkResponse(
      onTap: () => showParamHelp(context, help),
      radius: size / 2,
      child: SizedBox(
        width: size,
        height: size,
        child: Icon(
          Icons.help_outline,
          size: iconSize,
          color: context.scheme.outline,
        ),
      ),
    );
  }
}

String _helpTitle(AppLocalizations l, String id) => switch (id) {
  'canvas' => l.helpCanvasTitle,
  'resolution' => l.helpResolutionTitle,
  'img2imgStrength' => l.helpImg2imgStrengthTitle,
  'img2imgNoise' => l.helpImg2imgNoiseTitle,
  'vibeStrength' => l.helpVibeStrengthTitle,
  'normalizeVibe' => l.helpNormalizeVibeTitle,
  'infoExtracted' => l.helpInfoExtractedTitle,
  'charRefStrength' => l.helpCharRefStrengthTitle,
  'fidelity' => l.helpFidelityTitle,
  'steps' => l.helpStepsTitle,
  'cfg' => l.helpCfgTitle,
  'varietyPlus' => l.helpVarietyPlusTitle,
  'sampler' => l.helpSamplerTitle,
  'noiseSchedule' => l.helpNoiseScheduleTitle,
  'seed' => l.helpSeedTitle,
  'cfgRescale' => l.helpCfgRescaleTitle,
  _ => id,
};

String _helpBody(AppLocalizations l, String id) => switch (id) {
  'canvas' => l.helpCanvasBody,
  'resolution' => l.helpResolutionBody,
  'img2imgStrength' => l.helpImg2imgStrengthBody,
  'img2imgNoise' => l.helpImg2imgNoiseBody,
  'vibeStrength' => l.helpVibeStrengthBody,
  'normalizeVibe' => l.helpNormalizeVibeBody,
  'infoExtracted' => l.helpInfoExtractedBody,
  'charRefStrength' => l.helpCharRefStrengthBody,
  'fidelity' => l.helpFidelityBody,
  'steps' => l.helpStepsBody,
  'cfg' => l.helpCfgBody,
  'varietyPlus' => l.helpVarietyPlusBody,
  'sampler' => l.helpSamplerBody,
  'noiseSchedule' => l.helpNoiseScheduleBody,
  'seed' => l.helpSeedBody,
  'cfgRescale' => l.helpCfgRescaleBody,
  _ => '',
};
