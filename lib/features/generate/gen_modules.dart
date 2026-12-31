import 'dart:convert';

import 'package:flutter/material.dart' show IconData, Icons;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/store/app_stores.dart';
import '../gallery/upscale_model.dart'
    show effectiveEnhanceScale, img2imgUpscaleSendSize;
import 'models.dart';
import 'prompt_sections.dart';
import '../../l10n/l10n.dart';

/// 可排序的创作页模块。
enum GenModule { character, vibe, charRef, img2img }

/// 每个模块的图标与支持条件。
class GenModuleDef {
  const GenModuleDef(this.key, this.icon, {this.supports});

  final GenModule key;
  final IconData icon;

  /// 组内按具体型号的能力门槛;null = 该组全部型号支持。
  final bool Function(String displayModel)? supports;

  bool supportsModel(String displayModel) =>
      supports?.call(displayModel) ?? true;
}

/// 新增模块 = 此处加一行 + 主页 `_moduleCard` 加一张卡。
const kGenModuleDefs = <GenModuleDef>[
  GenModuleDef(GenModule.character, Icons.group_outlined),
  // NAI 5 预载期屏蔽(官方未确认支持),门槛见 vibeSupportsModel。
  GenModuleDef(
    GenModule.vibe,
    Icons.palette_outlined,
    supports: vibeSupportsModel,
  ),
  GenModuleDef(
    GenModule.charRef,
    Icons.face_retouching_natural,
    supports: crSupportsModel,
  ),
  GenModuleDef(GenModule.img2img, Icons.image_outlined),
];

GenModuleDef genModuleDef(GenModule m) =>
    kGenModuleDefs.firstWhere((d) => d.key == m);

const kDefaultModuleOrder = <GenModule>[
  GenModule.character,
  GenModule.vibe,
  GenModule.charRef,
  GenModule.img2img,
];

class GenModuleSettings {
  const GenModuleSettings({
    this.enabled = const {},
    this.order = kDefaultModuleOrder,
  });

  /// 每模块启用位,缺省视为启用。
  final Map<GenModule, bool> enabled;

  final List<GenModule> order;

  bool isEnabled(GenModule m) => enabled[m] ?? true;

  /// 仅显示已启用且当前型号支持的模块。
  /// 渲染、请求剥离、生成前提示全部走同一判定,不允许分叉。
  bool isVisibleFor(GenModule m, String displayModel) {
    final def = genModuleDef(m);
    return isEnabled(m) && def.supportsModel(displayModel);
  }

  /// 主页可见序列。
  List<GenModule> visibleFor(String displayModel) => [
    for (final m in order)
      if (isVisibleFor(m, displayModel)) m,
  ];

  GenModuleSettings copyWith({
    Map<GenModule, bool>? enabled,
    List<GenModule>? order,
  }) => GenModuleSettings(
    enabled: enabled ?? this.enabled,
    order: order ?? this.order,
  );

  /// 容错读取:以默认为骨架 —— 每组过滤不属于该组/未知的项、去重,
  /// 新增模块补到组尾;旧版扁平 order(数组)直接归入 nai 组。
  factory GenModuleSettings.fromJson(Map<String, dynamic> j) {
    final byName = {for (final m in GenModule.values) m.name: m};
    final enabled = <GenModule, bool>{};
    final je = j['enabled'];
    if (je is Map) {
      for (final e in je.entries) {
        final m = byName[e.key];
        final v = e.value;
        if (m != null && v is bool) enabled[m] = v;
      }
    }

    List<GenModule> repair(Object? raw) {
      final out = <GenModule>[];
      if (raw is List) {
        for (final name in raw) {
          final m = byName[name];
          if (m != null && !out.contains(m)) {
            out.add(m);
          }
        }
      }
      for (final m in kDefaultModuleOrder) {
        if (!out.contains(m)) out.add(m);
      }
      return out;
    }

    final jo = j['order'];
    final order = repair(jo is Map ? jo['nai'] : jo);
    return GenModuleSettings(enabled: enabled, order: order);
  }

  Map<String, dynamic> toJson() => {
    'enabled': {for (final e in enabled.entries) e.key.name: e.value},
    'order': {
      'nai': [for (final m in order) m.name],
    },
  };
}

/// 生成快照不包含隐藏或当前型号不支持的模块，原工作区内容保持不变。
///
/// 主提示词分区也在这里并成一整串(见 [composeSections]):面板发起的每条
/// 生成路线都过这一道,快照里就只有发给 NAI 的那串。挂着重绘时宽高也在这里
/// 换成重绘那块的发送尺寸(见 [InpaintJob.sendSize])。
GenerateState stripHiddenModules(GenerateState s, GenModuleSettings ms) {
  final model = s.params.model;
  bool on(GenModule m) => ms.isVisibleFor(m, model);
  var out = composeSections(s);
  if (!on(GenModule.character) && out.characters.isNotEmpty) {
    out = out.copyWith(characters: const []);
  }
  // 角色按模型上限收口,只数启用的(见 _withinCharCap):超出的发给 NAI 是
  // 未定义行为。卡头徽章同步标红,token 读数(countedCharacters)也走同一口径
  // —— 读数与载荷不许分叉。
  if (on(GenModule.character)) {
    final capped = _withinCharCap(out.characters, model);
    if (!identical(capped, out.characters)) {
      out = out.copyWith(characters: capped);
    }
  }
  if (!on(GenModule.vibe) && out.vibes.isNotEmpty) {
    out = out.copyWith(vibes: const []);
  }
  if (!on(GenModule.charRef) && out.charRefs.isNotEmpty) {
    out = out.copyWith(charRefs: const []);
  }
  // 遮罩挂在图生图这张卡下面(带遮罩的图生图就是重绘),卡收走了它也得跟着走 ——
  // 否则卡片没了、重绘照跑,用户找不到地方关掉它。
  if (!on(GenModule.img2img)) {
    if (out.img2img != null) out = out.copyWith(img2img: null);
    if (out.inpaint != null) out = out.copyWith(inpaint: null);
  }
  out = withoutInpaintVibes(out);
  out = withoutInpaintCharRefs(out);
  // 重绘按它自己那块的尺寸发(局部是裁切区、扩图是垫大后的整张):存入后再改
  // 尺寸,画布那个尺寸就不是这块的了。请求、贴回、估价都读这份快照的宽高。
  if (out.inpaint?.sendSize case (final w, final h)
      when w != out.params.width || h != out.params.height) {
    out = out.copyWith(
      params: out.params.copyWith(width: w, height: h),
    );
  }
  // 图生图放大同理:按倍率算出的发送尺寸换进快照,Max 档带 upscaled_enhance
  final i2i = out.img2img;
  if (i2i?.upscale case final u? when i2i!.image != null) {
    final scale = effectiveEnhanceScale(u, model);
    final t = img2imgUpscaleSendSize(scale, u.srcW, u.srcH);
    out = out.copyWith(
      img2img: i2i.copyWith(upscaledEnhance: scale.factor == null),
      params: out.params.copyWith(width: t.w, height: t.h),
    );
  }
  return out;
}

/// 重绘不带 Vibe(同官方:V4 / V4.5 的重绘不收 Vibe,V5 本来没有)。
/// 画布里的 Vibe 原样留着,去掉遮罩就照常发。
GenerateState withoutInpaintVibes(GenerateState s) =>
    s.inpaint != null && s.vibes.isNotEmpty ? s.copyWith(vibes: const []) : s;

/// 重绘不支持角色参考的模型(如 V5)剥离快照中的角色参考。
/// 画布里的角色参考原样留着,去掉遮罩就照常发。
GenerateState withoutInpaintCharRefs(GenerateState s) =>
    s.inpaint != null &&
        !crSupportsInpainting(s.params.model) &&
        s.charRefs.isNotEmpty
    ? s.copyWith(charRefs: const [])
    : s;

/// 把快照适配到**另一个模型**:只按型号能力剥,不看用户的模块显隐。
///
/// 换模型重跑会碰到这件事(图库的「重绘放大」用创作页当前的模型跑一张老图):
/// 4.5 的快照带着 Vibe,换到 V5 就得整组去掉;4.5 切到 Medium 等不支持角色参考
/// 的型号则剥掉角色参考 —— 发过去是未定义行为,费用还会白算一笔。角色数上限同理
/// (V5 32 / 其余 6)。
///
/// **刻意不复用 [stripHiddenModules]**:那个还会按用户当前的模块显隐剥,而快照
/// 该忠实执行自己的内容;更要命的是它会把 img2img 一起剥掉 —— 重绘放大的底图
/// 正是 img2img,剥了就等于这次放大白跑。
GenerateState retargetModel(GenerateState s, String model) {
  var out = s.copyWith(params: s.params.copyWith(model: model));
  if (!vibeSupportsModel(model) && out.vibes.isNotEmpty) {
    out = out.copyWith(vibes: const []);
  }
  if (!crSupportsModel(model) && out.charRefs.isNotEmpty) {
    out = out.copyWith(charRefs: const []);
  }
  out = withoutInpaintCharRefs(out);
  final capped = _withinCharCap(out.characters, model);
  if (!identical(capped, out.characters)) {
    out = out.copyWith(characters: capped);
  }
  return out;
}

/// 启用数超出模型上限时,去掉排在后面的那几张启用卡;停用的不占额度,原样留着。
List<CharacterPrompt> _withinCharCap(
  List<CharacterPrompt> chars,
  String model,
) {
  final cap = maxCharactersOf(model);
  if (chars.where((c) => c.enabled).length <= cap) return chars;
  var kept = 0;
  return [
    for (final c in chars)
      if (!c.enabled || ++kept <= cap) c,
  ];
}

/// 真正会进载荷、因而该计入 token 读数的角色串。
/// 隐藏的角色模块不计入词数。
List<CharacterPrompt> countedCharacters(GenerateState s, GenModuleSettings ms) {
  if (!ms.isVisibleFor(GenModule.character, s.params.model)) return const [];
  // take:超出上限的启用卡不进载荷(见 stripHiddenModules),读数也不许算它们。
  return s.characters
      .where((c) => c.enabled)
      .take(maxCharactersOf(s.params.model))
      .toList();
}

const _key = 'gen_modules';

final genModulesProvider =
    AsyncNotifierProvider<GenModulesNotifier, GenModuleSettings>(
      GenModulesNotifier.new,
    );

class GenModulesNotifier extends AsyncNotifier<GenModuleSettings> {
  @override
  Future<GenModuleSettings> build() async {
    try {
      final raw = await ref.read(prefsStoreProvider).read(key: _key);
      if (raw == null || raw.isEmpty) return const GenModuleSettings();
      return GenModuleSettings.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } catch (_) {
      return const GenModuleSettings();
    }
  }

  /// 先改状态(立即生效),再尽力持久化。
  Future<void> patch(
    GenModuleSettings Function(GenModuleSettings) change,
  ) async {
    final next = change(state.value ?? const GenModuleSettings());
    state = AsyncData(next);
    try {
      await ref
          .read(prefsStoreProvider)
          .write(key: _key, value: jsonEncode(next.toJson()));
    } catch (_) {}
  }
}

/// 以当前界面语言显示模块名。
String genModuleLabel(AppLocalizations l, GenModuleDef d) => switch (d.key) {
  GenModule.character => l.characters,
  GenModule.vibe => l.vibeTransfer,
  GenModule.charRef => l.preciseReference,
  GenModule.img2img => l.img2img,
};
