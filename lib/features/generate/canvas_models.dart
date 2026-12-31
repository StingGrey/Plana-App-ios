import 'models.dart';
import 'prompt_sections.dart' show flattenSectionsValues;

/// 画布名的长度上限(改名框与「· 副本」后缀共用)。
const kCanvasNameMax = 32;

/// 画布保存提示词、角色、预设、参考图、图生图、重绘和采样设置。
class CanvasPrompts {
  const CanvasPrompts({
    this.prompt = '',
    this.promptRaw = '',
    this.negativePrompt = '',
    this.negativePromptRaw = '',
    this.sections = const [],
    this.characters = const [],
    this.useCoords = false,
    this.promptPresetId = kDefaultPromptPresetId,
    this.sampling,
    this.vibes = const [],
    this.normalizeVibe = true,
    this.charRefs = const [],
    this.img2img,
    this.inpaint,
  });

  /// 从完整创作状态里取出跟画布走的那几项。
  factory CanvasPrompts.of(GenerateState s) => CanvasPrompts(
    prompt: s.prompt,
    promptRaw: s.promptRaw,
    negativePrompt: s.negativePrompt,
    negativePromptRaw: s.negativePromptRaw,
    sections: s.sections,
    characters: s.characters,
    useCoords: s.params.useCoords,
    promptPresetId: s.promptPresetId,
    sampling: CanvasSampling.of(s.params),
    vibes: s.vibes,
    normalizeVibe: s.params.normalizeVibe,
    charRefs: s.charRefs,
    img2img: s.img2img,
    inpaint: s.inpaint,
  );

  final String prompt;
  final String promptRaw;
  final String negativePrompt;
  final String negativePromptRaw;

  /// 主提示词分区(见 [GenerateState.sections])。
  final List<PromptSection> sections;
  final List<CharacterPrompt> characters;

  /// 角色定位开关(`params.useCoords`):跟角色站位绑在一起,所以随画布走。
  final bool useCoords;

  /// 这张画布的提示词预设(见 [GenerateState.promptPresetId])。
  final String promptPresetId;

  /// 这张画布的模型和采样参数。null 只出现在它们跟画布走之前的老存档里,
  /// 套用时沿用当前那份;载入时就会补成当时的全局参数。
  final CanvasSampling? sampling;

  final List<VibeItem> vibes;

  /// 多张 Vibe 时强度按比例缩(`params.normalizeVibe`)。
  final bool normalizeVibe;
  final List<CharRefItem> charRefs;
  final Img2ImgConfig? img2img;
  final InpaintJob? inpaint;

  /// 把这组内容套到完整创作状态上,其余全局设置原样不动。
  GenerateState applyTo(GenerateState s) {
    var params = sampling?.writeInto(s.params) ?? s.params;
    if (params.useCoords != useCoords ||
        params.normalizeVibe != normalizeVibe) {
      params = params.copyWith(
        useCoords: useCoords,
        normalizeVibe: normalizeVibe,
      );
    }
    return s.copyWith(
      prompt: prompt,
      promptRaw: promptRaw,
      negativePrompt: negativePrompt,
      negativePromptRaw: negativePromptRaw,
      sections: sections,
      characters: characters,
      params: identical(params, s.params) ? null : params,
      promptPresetId: promptPresetId,
      vibes: vibes,
      charRefs: charRefs,
      img2img: img2img,
      inpaint: inpaint,
    );
  }

  /// 列表、表和图片配置按引用比:创作状态改别的字段时它们原样沿用,改它们必换新的。
  bool sameAs(CanvasPrompts o) =>
      prompt == o.prompt &&
      promptRaw == o.promptRaw &&
      negativePrompt == o.negativePrompt &&
      negativePromptRaw == o.negativePromptRaw &&
      identical(sections, o.sections) &&
      identical(characters, o.characters) &&
      useCoords == o.useCoords &&
      promptPresetId == o.promptPresetId &&
      identical(vibes, o.vibes) &&
      normalizeVibe == o.normalizeVibe &&
      identical(charRefs, o.charRefs) &&
      identical(img2img, o.img2img) &&
      identical(inpaint, o.inpaint) &&
      switch ((sampling, o.sampling)) {
        (null, null) => true,
        (final a?, final b?) => a.sameAs(b),
        _ => false,
      };

  /// [img2img]、[inpaint] 传 null 是清掉;不传保持不动。
  CanvasPrompts copyWith({
    String? prompt,
    String? promptRaw,
    String? negativePrompt,
    String? negativePromptRaw,
    List<PromptSection>? sections,
    List<CharacterPrompt>? characters,
    bool? useCoords,
    String? promptPresetId,
    CanvasSampling? sampling,
    List<VibeItem>? vibes,
    bool? normalizeVibe,
    List<CharRefItem>? charRefs,
    Object? img2img = _unset,
    Object? inpaint = _unset,
  }) => CanvasPrompts(
    prompt: prompt ?? this.prompt,
    promptRaw: promptRaw ?? this.promptRaw,
    negativePrompt: negativePrompt ?? this.negativePrompt,
    negativePromptRaw: negativePromptRaw ?? this.negativePromptRaw,
    sections: sections ?? this.sections,
    characters: characters ?? this.characters,
    useCoords: useCoords ?? this.useCoords,
    promptPresetId: promptPresetId ?? this.promptPresetId,
    sampling: sampling ?? this.sampling,
    vibes: vibes ?? this.vibes,
    normalizeVibe: normalizeVibe ?? this.normalizeVibe,
    charRefs: charRefs ?? this.charRefs,
    img2img: img2img == _unset ? this.img2img : img2img as Img2ImgConfig?,
    inpaint: inpaint == _unset ? this.inpaint : inpaint as InpaintJob?,
  );

  /// 换掉采样参数,可以换成 null(读老存档时用)。
  CanvasPrompts withSampling(CanvasSampling? sampling) => CanvasPrompts(
    prompt: prompt,
    promptRaw: promptRaw,
    negativePrompt: negativePrompt,
    negativePromptRaw: negativePromptRaw,
    sections: sections,
    characters: characters,
    useCoords: useCoords,
    promptPresetId: promptPresetId,
    sampling: sampling,
    vibes: vibes,
    normalizeVibe: normalizeVibe,
    charRefs: charRefs,
    img2img: img2img,
    inpaint: inpaint,
  );

  /// 把全部分区合并为主提示词并清空分区列表。
  CanvasPrompts flattenSections() {
    if (sections.isEmpty) return this;
    final flat = flattenSectionsValues(
      prompt: prompt,
      promptRaw: promptRaw,
      negativePrompt: negativePrompt,
      negativePromptRaw: negativePromptRaw,
      sections: sections,
    );
    return copyWith(
      prompt: flat.prompt,
      promptRaw: flat.promptRaw,
      negativePrompt: flat.negativePrompt,
      negativePromptRaw: flat.negativePromptRaw,
      sections: const [],
    );
  }
}

const _unset = Object();

/// 切换画布时一起恢复模型、尺寸、种子和采样参数。
class CanvasSampling {
  const CanvasSampling({
    required this.model,
    required this.width,
    required this.height,
    required this.seed,
    required this.steps,
    required this.cfg,
    required this.varietyPlus,
    required this.sampler,
    required this.noiseSchedule,
    required this.cfgRescale,
  });

  factory CanvasSampling.of(GenParams p) => CanvasSampling(
    model: p.model,
    width: p.width,
    height: p.height,
    seed: p.seed,
    steps: p.steps,
    cfg: p.cfg,
    varietyPlus: p.varietyPlus,
    sampler: p.sampler,
    noiseSchedule: p.noiseSchedule,
    cfgRescale: p.cfgRescale,
  );

  final String model;
  final int width;
  final int height;

  /// 空串 = 每次随机。
  final String seed;
  final int steps;
  final double cfg;
  final bool varietyPlus;
  final String sampler;
  final String noiseSchedule;
  final double cfgRescale;

  /// 原样写进 [p],连 [model] 一起。
  GenParams writeInto(GenParams p) => p.copyWith(
    model: model,
    width: width,
    height: height,
    seed: seed,
    steps: steps,
    cfg: cfg,
    varietyPlus: varietyPlus,
    sampler: sampler,
    noiseSchedule: noiseSchedule,
    cfgRescale: cfgRescale,
  );

  /// 分档记忆、重绘放大按引用比:参数没动时原样沿用,改了必换新的。
  bool sameAs(CanvasSampling o) =>
      model == o.model &&
      width == o.width &&
      height == o.height &&
      seed == o.seed &&
      steps == o.steps &&
      cfg == o.cfg &&
      varietyPlus == o.varietyPlus &&
      sampler == o.sampler &&
      noiseSchedule == o.noiseSchedule &&
      cfgRescale == o.cfgRescale;
}

class CanvasDraft {
  const CanvasDraft({
    required this.id,
    required this.name,
    required this.prompts,
  });

  final String id;
  final String name;
  final CanvasPrompts prompts;

  CanvasDraft copyWith({String? name, CanvasPrompts? prompts}) => CanvasDraft(
    id: id,
    name: name ?? this.name,
    prompts: prompts ?? this.prompts,
  );
}

/// 一次出图来自哪张画布、发起时那张画布的内容(记画布历史用)。
typedef CanvasOrigin = ({String canvasId, CanvasPrompts content});

/// 默认画布的名字,固定不能改。
const kDefaultCanvasName = '默认画布';

/// 画布集合。**最上面那张是默认画布**:固定置顶、拖不动、删不掉、名字固定叫
/// [kDefaultCanvasName],别的画布也排不到它前面 —— 不另存标记,老存档里排第一的
/// 那张载入时改叫默认画布(内容不动)。
class CanvasWorkspace {
  const CanvasWorkspace({
    required this.canvases,
    required this.activeId,
    this.nextId = 2,
  });

  factory CanvasWorkspace.single(CanvasPrompts prompts) => CanvasWorkspace(
    canvases: [
      CanvasDraft(id: 'canvas1', name: kDefaultCanvasName, prompts: prompts),
    ],
    activeId: 'canvas1',
  );

  final List<CanvasDraft> canvases;
  final String activeId;
  final int nextId;

  CanvasDraft get active => find(activeId) ?? canvases.first;

  /// 默认画布(最上面那张)的 id。
  String get defaultId => canvases.first.id;

  CanvasDraft? find(String id) {
    for (final canvas in canvases) {
      if (canvas.id == id) return canvas;
    }
    return null;
  }

  CanvasWorkspace copyWith({
    List<CanvasDraft>? canvases,
    String? activeId,
    int? nextId,
  }) => CanvasWorkspace(
    canvases: canvases ?? this.canvases,
    activeId: activeId ?? this.activeId,
    nextId: nextId ?? this.nextId,
  );
}
