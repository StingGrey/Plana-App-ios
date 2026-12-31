/// 创作页 UI 状态模型。当前里程碑仅承载界面,后续接 NAI API 时补充序列化。
library;

import 'dart:typed_data';

import '../../core/util/webp_to_png.dart' show webpSizeOf;
import 'res_rules.dart' show kFreePixelThreshold;

const Object _unset = Object();

/// 角色提示词卡的张数上限(NAI 侧约定,web 同值)。V4 系 6,NAI 5 抬到 32
/// (对齐 web maxCharactersForModel)—— 取值一律问 [maxCharactersOf],这个基线
/// 常量只作 V4 兜底。手动新增 / 法典多角色导入 / 灵感页选择上限 / 卡头读数共用,别再各写一份。
const kMaxCharacters = 6;
const kMaxCharactersNai5 = 32;

int maxCharactersOf(String displayModel) =>
    isNai5Model(displayModel) ? kMaxCharactersNai5 : kMaxCharacters;

/// 角色提示词当前编辑面
enum CharTab { positive, negative }

class CharacterPrompt {
  const CharacterPrompt({
    required this.id,
    required this.name,
    this.positive = '',
    this.negative = '',
    this.positiveRaw = '',
    this.negativeRaw = '',
    this.enabled = true,
    this.position, // 'A1'..'E5';null = AUTO
    this.activeTab = CharTab.positive,
    this.avatar,
    this.source,
  });

  final String id;
  final String name;
  final String positive;
  final String negative;

  /// 头像:从灵感角色库选来时带上的预览图(http URL 或本机文件路径)。
  /// 只在角色卡上显示,不进载荷;null = 没有(手写 / AI 写的 / 导入的角色)。
  final String? avatar;

  /// 从灵感角色库选来时的条目 id,不进载荷;图库按角色归类认它。
  final String? source;

  /// 编辑器原文草稿(含禁用 `~tag~` / 折叠 `<#名字: …>` 等仅编辑期语法),
  /// 空 = 与定稿无差别,不必单独存。有效性由读取侧判定,见 [pickEditorText]。
  final String positiveRaw;
  final String negativeRaw;

  final bool enabled;
  final String? position;
  final CharTab activeTab;

  CharacterPrompt copyWith({
    String? name,
    String? positive,
    String? negative,
    String? positiveRaw,
    String? negativeRaw,
    bool? enabled,
    Object? position = _unset,
    CharTab? activeTab,
    Object? avatar = _unset,
    Object? source = _unset,
  }) {
    return CharacterPrompt(
      id: id,
      name: name ?? this.name,
      positive: positive ?? this.positive,
      negative: negative ?? this.negative,
      positiveRaw: positiveRaw ?? this.positiveRaw,
      negativeRaw: negativeRaw ?? this.negativeRaw,
      enabled: enabled ?? this.enabled,
      position: position == _unset ? this.position : position as String?,
      activeTab: activeTab ?? this.activeTab,
      avatar: avatar == _unset ? this.avatar : avatar as String?,
      source: source == _unset ? this.source : source as String?,
    );
  }
}

/// 主体那一行在分区列表里的 id。主体的词不存在分区里,就是 [GenerateState.prompt]
/// 本身;列表里这一项只记它的名字和排在第几行。
const kMainSectionId = 'main';

/// 主提示词的一个分区(画风 / 场景 / 镜头…)。纯界面层的分类:载荷里没有分区,
/// 出图前按行序和主体拼成一整串(见 prompt_sections.dart 的 composeSections)。
///
/// 和角色一样各有正负两面、开关和编辑器草稿,只是没有站位。
class PromptSection {
  const PromptSection({
    required this.id,
    required this.name,
    this.positive = '',
    this.negative = '',
    this.positiveRaw = '',
    this.negativeRaw = '',
    this.enabled = true,
    this.artist = false,
    this.sources = const [],
  });

  /// 主体那一行(见 [kMainSectionId])。
  const PromptSection.main({this.name = '主体', this.enabled = true})
    : id = kMainSectionId,
      positive = '',
      negative = '',
      positiveRaw = '',
      negativeRaw = '',
      artist = false,
      sources = const [];

  final String id;
  final String name;
  final String positive;
  final String negative;

  /// 编辑器原文草稿,同 [CharacterPrompt.positiveRaw]。
  final String positiveRaw;
  final String negativeRaw;

  final bool enabled;

  /// 从灵感库「画风」类加进来的一格(画师串词典里收的也算)。名字清空时回到
  /// 「画风」而不是「分区 N」。
  final bool artist;

  /// 这一格来自的灵感库条目 id(合并过的格子有几个);图库按角色 / 画风归类认它。
  final List<String> sources;

  bool get isMain => id == kMainSectionId;

  PromptSection copyWith({
    String? name,
    String? positive,
    String? negative,
    String? positiveRaw,
    String? negativeRaw,
    bool? enabled,
    List<String>? sources,
  }) => PromptSection(
    id: id,
    name: name ?? this.name,
    positive: positive ?? this.positive,
    negative: negative ?? this.negative,
    positiveRaw: positiveRaw ?? this.positiveRaw,
    negativeRaw: negativeRaw ?? this.negativeRaw,
    enabled: enabled ?? this.enabled,
    artist: artist,
    sources: sources ?? this.sources,
  );
}

class VibeItem {
  const VibeItem({
    required this.id,
    this.name = '',
    this.enabled = true,
    this.strength = 0.6,
    this.infoExtracted = 1.0,
    this.image,
    this.imageHash,
    this.encodedByModel,
    this.sourceId,
  });

  final String id;
  final String name; // 来源文件名/展示名
  final bool enabled;
  final double strength;
  final double infoExtracted;

  /// 原始图片字节(用户选的图);编码时用,缩略图也用它显示。
  final Uint8List? image;

  /// 图片内容哈希(sha256 hex),编码缓存键用——内容寻址,重选同图/重启后仍可命中。
  final String? imageHash;

  /// 纯编码 vibe(库导入的 type:'encoding' 文件,无原图):
  /// encodings 键(v4-5full 等)→ 编码串;生成时按当前模型取,取不到跳过。
  /// IE 随文件固定,不可调。
  final Map<String, String>? encodedByModel;

  /// 来源库条目 id(从 Vibe 库添加/自动入库时有),生成成功后回写「最近使用」。
  final String? sourceId;

  /// 只有编码没有原图(IE 滑条锁定,无法重编码)。
  bool get isEncodingOnly => image == null;

  VibeItem copyWith({bool? enabled, double? strength, double? infoExtracted}) =>
      VibeItem(
        id: id,
        name: name,
        enabled: enabled ?? this.enabled,
        strength: strength ?? this.strength,
        infoExtracted: infoExtracted ?? this.infoExtracted,
        image: image,
        imageHash: imageHash,
        encodedByModel: encodedByModel,
        sourceId: sourceId,
      );
}

/// 角色参考主模式(用于 UI 选择器;「同时参考服装」开关叠加在 character / both 上)。
enum CharRefBaseMode { character, style, both, outfit }

/// 角色参考迁移模式。api 直接进载荷 base_caption(对齐 web)。
/// 保留旧枚举名 `character` / `style` / `both` 以兼容既有存档 JSON。
enum CharRefMode {
  character('character'),
  characterMainOutfit('character_mainoutfit'),
  style('style'),
  both('character&style'),
  bothAnyOutfit('character&style_anyoutfit'),
  outfit('costume');

  const CharRefMode(this.api);
  final String api;

  /// 对应的 UI 主模式。
  CharRefBaseMode get baseMode => switch (this) {
    CharRefMode.character ||
    CharRefMode.characterMainOutfit => CharRefBaseMode.character,
    CharRefMode.style => CharRefBaseMode.style,
    CharRefMode.both || CharRefMode.bothAnyOutfit => CharRefBaseMode.both,
    CharRefMode.outfit => CharRefBaseMode.outfit,
  };

  /// 是否支持「同时参考服装」开关(仅 character / both 主模式)。
  bool get supportsPreferSameOutfit =>
      baseMode == CharRefBaseMode.character || baseMode == CharRefBaseMode.both;

  /// 当前是否开启「同时参考服装」。
  /// character 默认不参考服装(`character`),开启为 `character_mainoutfit`;
  /// both 默认同时参考服装(`character&style`),关闭为 `character&style_anyoutfit`。
  bool get preferSameOutfit =>
      this == CharRefMode.characterMainOutfit || this == CharRefMode.both;

  /// 切换「同时参考服装」开关后的迁移模式。
  CharRefMode withPreferSameOutfit(bool prefer) => switch (baseMode) {
    CharRefBaseMode.character =>
      prefer ? CharRefMode.characterMainOutfit : CharRefMode.character,
    CharRefBaseMode.both =>
      prefer ? CharRefMode.both : CharRefMode.bothAnyOutfit,
    CharRefBaseMode.style || CharRefBaseMode.outfit => this,
  };

  /// 从主模式构造迁移模式。传入 [preferSameOutfit] 时沿用该开关状态;
  /// 未传时按主模式默认:角色&风格开启、角色关闭。
  static CharRefMode fromBaseMode(
    CharRefBaseMode base, {
    bool? preferSameOutfit,
  }) => switch (base) {
    CharRefBaseMode.character =>
      (preferSameOutfit ?? false)
          ? CharRefMode.characterMainOutfit
          : CharRefMode.character,
    CharRefBaseMode.style => CharRefMode.style,
    CharRefBaseMode.both =>
      (preferSameOutfit ?? true) ? CharRefMode.both : CharRefMode.bothAnyOutfit,
    CharRefBaseMode.outfit => CharRefMode.outfit,
  };

  /// 同时兼容既有存档枚举名(`character` / `both`…)与 API 串(`costume` / `character_mainoutfit`…)。
  static CharRefMode? tryParse(Object? raw) {
    if (raw is! String) return null;
    for (final v in values) {
      if (v.name == raw || v.api == raw) return v;
    }
    return null;
  }
}

class CharRefItem {
  const CharRefItem({
    required this.id,
    this.name = '',
    this.enabled = true,
    this.mode = CharRefMode.both,
    this.strength = 1.0,
    this.infoExtracted = 1.0,
    this.image,
    this.imageHash,
  });

  final String id;
  final String name;
  final bool enabled;
  final CharRefMode mode;
  final double strength;

  /// UI 上的「保真度 Fidelity」;载荷 secondary_strength = 1 - infoExtracted。
  /// (director_reference_information_extracted 本身恒为 1,故此字段其实是 Fidelity。)
  final double infoExtracted;
  final Uint8List? image;
  final String? imageHash;

  CharRefItem copyWith({
    bool? enabled,
    CharRefMode? mode,
    double? strength,
    double? infoExtracted,
  }) => CharRefItem(
    id: id,
    name: name,
    enabled: enabled ?? this.enabled,
    mode: mode ?? this.mode,
    strength: strength ?? this.strength,
    infoExtracted: infoExtracted ?? this.infoExtracted,
    image: image,
    imageHash: imageHash,
  );
}

/// 一次重绘任务的完整载荷(由重绘编辑器构造,只存在于生成快照中,
/// 不进创作页 UI)。image/mask 已按发送尺寸备好(整图或 64 对齐的局部框)。
class InpaintJob {
  const InpaintJob({
    required this.image,
    required this.mask,
    required this.strength,
    this.paste,
    this.sourceId,
    this.grid,
  });

  /// 发送底图 PNG(整图重绘=原图;局部=裁切子图)。
  final Uint8List image;

  /// 与 image 同尺寸的黑白 mask PNG(白=重绘区,已 8×8 对齐)。
  final Uint8List mask;

  final double strength;

  /// 局部重绘的贴回信息;null = 整图 / 扩图(成图混回 [image])。
  final InpaintPaste? paste;

  /// 底图在图库里的 id;回编辑器时用它认「是不是同一张图」。
  /// 从无图库归属的入口进来时为 null。
  final String? sourceId;

  /// 涂抹网格的编码(`MaskGrid.encode()`)。[mask] 那张 PNG 是**发给服务端**的,
  /// 回不成可编辑的格子;要接着涂就得留这一份。
  ///
  /// 蒙版记忆因此不再需要图库那套按图存盘的实现 —— 遮罩跟着创作页状态走,
  /// 工作区一起持久化,重启也在。
  final Uint8List? grid;

  /// 发送尺寸(宽, 高):遮罩与底图同尺寸,读遮罩的 PNG 头即得。重绘只能按这个
  /// 尺寸发 —— 声明的宽高和图对不上,服务端拒单,贴回也对不上框。读不出 null。
  (int, int)? get sendSize => pngSizeOf(mask);

  InpaintJob copyWith({double? strength}) => InpaintJob(
    image: image,
    mask: mask,
    strength: strength ?? this.strength,
    paste: paste,
    sourceId: sourceId,
    grid: grid,
  );
}

/// 只读 PNG 头拿宽高(IHDR 在 offset 16 / 20),不解码整图;不是 PNG 给 null。
(int, int)? pngSizeOf(Uint8List b) {
  const sig = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  if (b.length < 24) return null;
  for (var i = 0; i < sig.length; i++) {
    if (b[i] != sig[i]) return null;
  }
  final d = ByteData.sublistView(b);
  final w = d.getUint32(16), h = d.getUint32(20);
  return w > 0 && h > 0 ? (w, h) : null;
}

/// 成图宽高(PNG / WebP 都只读文件头);两种都不是给 null。
(int, int)? imageSizeOf(Uint8List b) => pngSizeOf(b) ?? webpSizeOf(b);

/// 局部重绘贴回:成图(发送尺寸)缩回 [region] 大小,按羽化遮罩混回原图。
class InpaintPaste {
  const InpaintPaste({
    required this.original,
    required this.sendX,
    required this.sendY,
    required this.tightX,
    required this.tightY,
    required this.tightW,
    required this.tightH,
    required this.outW,
    required this.outH,
  });

  /// 原完整图 PNG(贴回底)。
  final Uint8List original;

  /// 发送那块在原图里的左上角(同 [tightX] / [tightY])。
  final int sendX, sendY;

  /// 发送那块在原图里的位置与大小,见 [region]。
  final int tightX, tightY, tightW, tightH;

  /// 入库尺寸(=原图尺寸)。
  final int outW, outH;

  /// 发送那块在原图里的位置与大小。局部框会放大到约 100 万像素再发,
  /// 这里是放大前的;实际发送尺寸是快照的 params.width / height。
  ({int x, int y, int w, int h}) get region =>
      (x: tightX, y: tightY, w: tightW, h: tightH);
}

/// 放大重绘的倍率。[factor] 为 null = Max ✨ 档:**发原图尺寸 + upscaled_enhance**,
/// 由服务端放大到总像素上限,客户端不自己算目标尺寸(算了也只用于预估价格)。
enum EnhanceScale {
  max('Max', null),
  x2('2×', 2.0),
  x15('1.5×', 1.5),
  x1('1×', 1.0);

  const EnhanceScale(this.label, this.factor);

  final String label;
  final double? factor;
}

/// 图生图放大:底图按倍率重新生成。[srcW]×[srcH] 是底图原尺寸,发送尺寸由它和
/// 倍率算(见 `img2imgUpscaleSendSize`),主分辨率不动。
class Img2ImgUpscale {
  const Img2ImgUpscale({
    required this.scale,
    required this.srcW,
    required this.srcH,
  });

  final EnhanceScale scale;
  final int srcW;
  final int srcH;

  Img2ImgUpscale copyWith({EnhanceScale? scale}) =>
      Img2ImgUpscale(scale: scale ?? this.scale, srcW: srcW, srcH: srcH);
}

class Img2ImgConfig {
  const Img2ImgConfig({
    this.strength = 0.7,
    this.noise = 0.0,
    this.image,
    this.upscaledEnhance = false,
    this.upscale,
  });

  final double strength;
  final double noise;

  /// 原始底图字节;生成时 cover 到目标分辨率再编码发送。
  final Uint8List? image;

  /// 官方 Max ✨ 放大重绘:发**原图尺寸** + 此标志,由服务端放大到总像素上限。
  /// 仅 V5 支持(能力表 maxEnhance)。只有重绘放大的 Max 档会置 true —— 别的
  /// 倍率是客户端自己把 params 的宽高算好再发的。
  final bool upscaledEnhance;

  /// 非空 = 图生图放大形态。
  final Img2ImgUpscale? upscale;

  Img2ImgConfig copyWith({
    double? strength,
    double? noise,
    Uint8List? image,
    bool? upscaledEnhance,
    Img2ImgUpscale? upscale,
  }) => Img2ImgConfig(
    strength: strength ?? this.strength,
    noise: noise ?? this.noise,
    image: image ?? this.image,
    upscaledEnhance: upscaledEnhance ?? this.upscaledEnhance,
    upscale: upscale ?? this.upscale,
  );
}

enum LoopCount {
  x4('4'),
  x8('8'),
  x16('16'),
  infinite('∞');

  const LoopCount(this.label);
  final String label;

  /// 循环张数;0 表示无限(手动停止或失败为止)。
  int get count => switch (this) {
    LoopCount.x4 => 4,
    LoopCount.x8 => 8,
    LoopCount.x16 => 16,
    LoopCount.infinite => 0,
  };
}

class SizePreset {
  const SizePreset(
    this.name,
    this.ratio,
    this.width,
    this.height, {
    this.free = false,
  });
  final String name;
  final String ratio;
  final int width;
  final int height;
  final bool free;
}

/// 分辨率三档
const sizeTabs = <String, List<SizePreset>>{
  '小图': [
    SizePreset('竖图', '2:3', 832, 1216, free: true),
    SizePreset('横图', '3:2', 1216, 832, free: true),
    SizePreset('方形', '1:1', 1024, 1024, free: true),
  ],
  '大图': [
    SizePreset('竖图', '2:3', 1024, 1536),
    SizePreset('横图', '3:2', 1536, 1024),
    SizePreset('方形', '1:1', 1472, 1472),
  ],
  '壁纸': [
    SizePreset('竖屏', '9:16', 1088, 1920),
    SizePreset('横屏', '16:9', 1920, 1088),
    SizePreset('手机', '15:34', 960, 2176),
  ],
};

// 对齐 web 移动端:只保留 V4/V4.5(V3 用另一套载荷,移动端不提供)。
const models = <String>[
  'NAI 4.5 Full',
  'NAI 4.5 Curated',
  'NAI 4.0 Full',
  'NAI 4.0 Curated',
];

/// NAI 5 系列，支持的功能由各模型能力判断。
const nai5Models = <String>[
  'NAI 5.0 Full',
  'NAI 5.0 Full Medium',
  'NAI 5.0 Curated',
];

bool isNai5Model(String displayModel) => displayModel.startsWith('NAI 5.0');

/// 界面上显示的模型名:NAI 去掉版本号的「.0」(`NAI 5.0 Full Medium` →
/// `NAI 5 Full Medium`)。只管显示,存档与判定仍用全名。
String modelName(String model) {
  final parts = model.split(' ');
  if (parts.length < 2 || parts.first != 'NAI') return model;
  parts[1] = parts[1].replaceFirst(RegExp(r'\.0$'), '');
  return parts.join(' ');
}

/// 顶栏模型入口的短名:再把 Medium 缩成 M(`NAI 5.0 Full Medium` →
/// `NAI 5 Full M`),Full / Curated 不缩。
String shortModelName(String model) =>
    modelName(model).replaceFirst(RegExp(r' Medium$'), ' M');

/// V5 Full 的 Medium 档:步数、采样器按官方固定,不发 CFG Rescale。
bool isNai5MediumModel(String displayModel) =>
    displayModel == 'NAI 5.0 Full Medium';

const kNai5MediumSteps = 14;
const kNai5MediumSampler = 'Euler Ancestral';

/// V5 精确参考单次请求张数上限。
const kMaxCrRefsV5 = 16;

/// 角色参考(Director/Precise Reference)支持门槛:
/// 仅 NAI 4.5 Full / Curated 与 NAI 5.0 Full / Curated 支持;
/// NAI 5.0 Full Medium、NAI 4.0 均不支持。
/// 载荷构造 / 成本预估 / 模块可见性共用此判定,入参为 UI 展示名。
bool crSupportsModel(String displayModel) => switch (displayModel) {
  'NAI 4.5 Full' ||
  'NAI 4.5 Curated' ||
  'NAI 5.0 Full' ||
  'NAI 5.0 Curated' => true,
  _ => false,
};

/// 局部重绘下是否支持角色参考:仅 4.5 系支持,V5 重绘不支持(不发、不计费)。
bool crSupportsInpainting(String displayModel) =>
    displayModel == 'NAI 4.5 Full' || displayModel == 'NAI 4.5 Curated';

/// 是否支持「服装」模式与「同时参考服装」开关(仅 V5 Full / Curated)。
bool crSupportsOutfit(String displayModel) =>
    displayModel == 'NAI 5.0 Full' || displayModel == 'NAI 5.0 Curated';

/// 是否支持 Fidelity 保真度滑块(仅 4.5 系;V5 隐藏滑块,发送时强制 fidelity=1.0 → secondary=0)。
bool crSupportsFidelity(String displayModel) =>
    displayModel == 'NAI 4.5 Full' || displayModel == 'NAI 4.5 Curated';

/// 参考强度上限:V5 为 5.0,V4.5 为 1.0。
double crStrengthMax(String displayModel) =>
    crSupportsOutfit(displayModel) ? 5.0 : 1.0;

/// 参考图预处理是否走 V5 97 档桶表 Cover 裁切(否则走 4.5 三档黑边 contain)。
bool crUsesBucketResize(String displayModel) => crSupportsOutfit(displayModel);

/// V5 精确参考强度滑块非线性映射:物理位置 t ∈ [0.0, 1.0] → 强度 v ∈ [0.0, 5.0],
/// 中点 t = 0.5 精确对应常用默认强度 1.0。
double crV5StrengthFromSlider(double t) {
  final x = t.clamp(0.0, 1.0);
  return x <= 0.5 ? x * 2.0 : 1.0 + (x - 0.5) * 8.0;
}

/// V5 精确参考强度滑块逆映射:强度 v ∈ [0.0, 5.0] → 物理位置 t ∈ [0.0, 1.0]。
double crV5StrengthToSlider(double v) {
  final x = v.clamp(0.0, 5.0);
  return x <= 1.0 ? x / 2.0 : 0.5 + (x - 1.0) / 8.0;
}

/// 返回在 [displayModel] 与 [inpaint] 下真正会生效并参与发送/计费的精确参考列表:
/// - 不支持的模型或重绘不支持时返回空;
/// - 仅保留启用项;
/// - V4.5 下跳过 `outfit`,并将 `characterMainOutfit -> character`、`bothAnyOutfit -> both`;
/// - 按模型能力收口 `strength`(V4.5 `0..1`,V5 `0..5`)与 `infoExtracted`(V5 恒 `1.0`);
/// - V5 截断至上限 [kMaxCrRefsV5] 张。
List<CharRefItem> effectiveCrRefs(
  List<CharRefItem> refs,
  String displayModel, {
  bool inpaint = false,
}) {
  if (!crSupportsModel(displayModel)) return const [];
  if (inpaint && !crSupportsInpainting(displayModel)) return const [];
  final outfitOk = crSupportsOutfit(displayModel);
  final fidelityOk = crSupportsFidelity(displayModel);
  final maxStrength = crStrengthMax(displayModel);
  final cap = isNai5Model(displayModel) ? kMaxCrRefsV5 : null;
  final out = <CharRefItem>[];
  for (final r in refs) {
    if (!r.enabled) continue;
    if (!outfitOk && r.mode == CharRefMode.outfit) continue;
    final mode = outfitOk
        ? r.mode
        : switch (r.mode) {
            CharRefMode.characterMainOutfit => CharRefMode.character,
            CharRefMode.bothAnyOutfit => CharRefMode.both,
            _ => r.mode,
          };
    final strength = r.strength.clamp(0.0, maxStrength);
    final fidelity = fidelityOk ? r.infoExtracted.clamp(0.0, 1.0) : 1.0;
    out.add(
      mode == r.mode && strength == r.strength && fidelity == r.infoExtracted
          ? r
          : r.copyWith(mode: mode, strength: strength, infoExtracted: fidelity),
    );
    if (cap != null && out.length >= cap) break;
  }
  return out;
}

/// Vibe Transfer 门槛:NAI 5 官方未确认支持(编码接口是否兼容也未知),
/// 预载期整卡屏蔽 —— 渲染与载荷剥离都走模块可见性,这里一处管住。
/// 确认支持后放开这里,并给 naiv4vibe_codec.kModelToEncodingKey 补编码键。
bool vibeSupportsModel(String displayModel) => !isNai5Model(displayModel);

/// 提示词 token 上限(生成页卡头 / 编辑器顶栏的 x/上限 读数共用)。
/// V4 系 512;NAI 5 官方抬到 Curated 703 / Full 1471。
int tokenLimitOf(String displayModel) => switch (displayModel) {
  'NAI 5.0 Full' || 'NAI 5.0 Full Medium' => 1471,
  'NAI 5.0 Curated' => 703,
  _ => 512,
};

/// 可用于新请求的模型。旧图库和工作台可保留原始型号用于查看。
bool isNaiModel(String model) =>
    models.contains(model) || nai5Models.contains(model);

({int min, int max}) stepsRangeOf(String displayModel) => (min: 1, max: 50);

const samplers = <String>[
  'Euler Ancestral',
  'Euler',
  'DPM++ 2S A',
  'DPM++ 2M SDE',
  'DPM++ 2M',
  'DPM++ SDE',
];

const noiseSchedules = <String>['karras', 'exponential', 'polyexponential'];

class GenParams {
  const GenParams({
    this.model = 'NAI 4.5 Full',
    this.width = 832,
    this.height = 1216,
    this.steps = 28,
    this.cfg = 5.0,
    this.varietyPlus = false,
    this.sampler = 'Euler Ancestral',
    this.noiseSchedule = 'karras',
    this.seed = '',
    this.cfgRescale = 0.0,
    this.normalizeVibe = true,
    this.loop = LoopCount.x8,
    this.useCoords = false,
  });

  final String model;
  final int width;
  final int height;
  final int steps;
  final double cfg;
  final bool varietyPlus;
  final String sampler;
  final String noiseSchedule;
  final String seed;
  final double cfgRescale;

  /// 多张 Vibe 时把强度按比例缩到合计 ≤1(关掉则各自独立相加)。
  final bool normalizeVibe;
  final LoopCount loop;

  /// 角色定位：`false` = AI 自选（官方 "AI's Choice"），`true` = 用我摆的位置
  /// （"Custom"）。直接对应请求里的 `v4_prompt.use_coords`。
  ///
  /// **默认 false，与官方一致**。为 false 时坐标照发，只是模型不理会 —— 官方
  /// 也是这么发的，所以这个字段不影响 centers 怎么算。
  ///
  /// 早先没有这个开关、恒发 true，「AUTO」是每个角色各自的一个档位；那是我们
  /// 自己发明的模型，官方没有。存量存档在 [decodeGenerateState] 里迁移成
  /// `true` + 具体坐标，保证老提示词还能复现出同一张图。
  final bool useCoords;

  int get activeSteps => naiSteps;

  /// NAI 实际发送的步数 / 采样器(Medium 档固定,见 [isNai5MediumModel])。
  int get naiSteps => isNai5MediumModel(model) ? kNai5MediumSteps : steps;
  String get naiSampler =>
      isNai5MediumModel(model) ? kNai5MediumSampler : sampler;

  GenParams withActiveSteps(int v) => copyWith(steps: v);

  /// Opus 免费判定(像素 ≤ 免费阈值 + ≤28 步),按像素而非预设成员,兼容自定义尺寸。
  bool get isFree => naiSteps <= 28 && width * height <= kFreePixelThreshold;

  GenParams copyWith({
    String? model,
    int? width,
    int? height,
    int? steps,
    double? cfg,
    bool? varietyPlus,
    String? sampler,
    String? noiseSchedule,
    String? seed,
    double? cfgRescale,
    bool? normalizeVibe,
    LoopCount? loop,
    bool? useCoords,
  }) {
    return GenParams(
      model: model ?? this.model,
      width: width ?? this.width,
      height: height ?? this.height,
      steps: steps ?? this.steps,
      cfg: cfg ?? this.cfg,
      varietyPlus: varietyPlus ?? this.varietyPlus,
      sampler: sampler ?? this.sampler,
      noiseSchedule: noiseSchedule ?? this.noiseSchedule,
      seed: seed ?? this.seed,
      cfgRescale: cfgRescale ?? this.cfgRescale,
      normalizeVibe: normalizeVibe ?? this.normalizeVibe,
      loop: loop ?? this.loop,
      useCoords: useCoords ?? this.useCoords,
    );
  }
}

/// 折叠面板标识
enum Panel { prompt, characters, vibe, charRef, i2i }

/// 没选过预设时用的那一档:新用户的第一张画布、存档里没记的,同 web 默认档。
const kDefaultPromptPresetId = 'heavy';

class GenerateState {
  const GenerateState({
    required this.prompt,
    required this.negativePrompt,
    this.promptRaw = '',
    this.negativePromptRaw = '',
    this.sections = const [],
    this.composedSections = const [],
    this.usedEntries = const [],
    required this.characters,
    required this.vibes,
    required this.charRefs,
    required this.img2img,
    required this.params,
    required this.anlas,
    required this.openPanels,
    this.inpaint,
    this.promptPresetId = kDefaultPromptPresetId,
    this.nsfw = false,
  });

  factory GenerateState.initial() => const GenerateState(
    prompt: '',
    negativePrompt: '',
    characters: [],
    vibes: [], // 真实 Vibe:用户选图后才有
    charRefs: [],
    img2img: null,
    params: GenParams(),
    anlas: 8420,
    openPanels: {},
  );

  final String prompt;
  final String negativePrompt;

  /// 当前画布用的提示词预设。每张画布各存一份,换预设只改这一张;记的档
  /// 后来被删了,用的时候按「无」算(见 [selectedPromptPresetId])。
  final String promptPresetId;

  /// 创作页的 NSFW 开关:开着时出图在预设前缀与主提示词之间夹一个 `nsfw`
  /// (见 [withNsfwTag])。和预设一样只在拼请求时加,[prompt] 里不写这个词。
  ///
  /// 全局一份、不跟画布走:它是「我现在在出哪类图」的模式,切画布不该悄悄
  /// 翻过去。随快照走,所以图库「重新生成」与队列都按当时的开关复现。
  final bool nsfw;

  /// 编辑器原文草稿(含禁用/折叠等仅编辑期语法),空 = 与定稿无差别。
  /// [prompt] 恒为定稿:发给 NAI 的、算 token 的、拼预设的都只看它,
  /// 草稿不参与生成链路的任何一环。有效性判定见 [pickEditorText]。
  final String promptRaw;
  final String negativePromptRaw;

  /// 主提示词的分区,按卡上的行序;空 = 没分区(卡片是原来的样子)。
  /// 最多一项是主体([PromptSection.isMain]),它的词就是 [prompt];主体那一行
  /// 也能删(正向随之清空),这时列表里就没有它。
  /// 只活在创作页:生成快照里已拼进 [prompt](见 composeSections)。
  final List<PromptSection> sections;

  /// 生成快照里拼进 [prompt] 的那几格(只留进了载荷的,主体的词也写在行里,
  /// 见 composeSections)。不发给 NAI、不落盘,入库时写进 PNG(见 section_layout.dart)。
  final List<PromptSection> composedSections;

  /// 生成快照里拼进 [prompt] 的那几格来自的灵感库条目 id(见 composeSections)。
  /// 不发给 NAI;图库按角色 / 画风归类认它。
  final List<String> usedEntries;

  final List<CharacterPrompt> characters;
  final List<VibeItem> vibes;
  final List<CharRefItem> charRefs;
  final Img2ImgConfig? img2img;
  final GenParams params;
  final int anlas;
  final Set<Panel> openPanels;

  /// 重绘任务载荷(底图 + 遮罩 + 强度 + 回贴信息)。与 [img2img] 互斥、优先生效
  /// —— 带遮罩的图生图就是重绘,两者不该同时存在。
  ///
  /// **是创作页的常驻状态,不再是一次性快照**(2026-08-31 改):遮罩编辑器只负责
  /// 把它存进来,发车统一交给主生成按钮 —— 对齐官网。所以它跟着工作区一起持久化
  /// (见 state_codec),也跟着「图生图」模块的显隐一起剥(见 stripHiddenModules)。
  final InpaintJob? inpaint;

  /// 粗略 token 估算(占位;正式版接 T5 分词)
  int get promptTokens => (prompt.length / 2.2).round().clamp(0, 999);
  int get negativeTokens => (negativePrompt.length / 2.2).round().clamp(0, 999);

  int get enabledVibes => vibes.where((v) => v.enabled).length;
  int get enabledCharRefs => charRefs.where((r) => r.enabled).length;
  GenerateState copyWith({
    String? prompt,
    String? negativePrompt,
    String? promptRaw,
    String? negativePromptRaw,
    List<PromptSection>? sections,
    List<PromptSection>? composedSections,
    List<String>? usedEntries,
    List<CharacterPrompt>? characters,
    List<VibeItem>? vibes,
    List<CharRefItem>? charRefs,
    Object? img2img = _unset,
    GenParams? params,
    int? anlas,
    Set<Panel>? openPanels,
    Object? inpaint = _unset,
    String? promptPresetId,
    bool? nsfw,
  }) {
    return GenerateState(
      prompt: prompt ?? this.prompt,
      negativePrompt: negativePrompt ?? this.negativePrompt,
      promptRaw: promptRaw ?? this.promptRaw,
      negativePromptRaw: negativePromptRaw ?? this.negativePromptRaw,
      sections: sections ?? this.sections,
      composedSections: composedSections ?? this.composedSections,
      usedEntries: usedEntries ?? this.usedEntries,
      characters: characters ?? this.characters,
      vibes: vibes ?? this.vibes,
      charRefs: charRefs ?? this.charRefs,
      img2img: img2img == _unset ? this.img2img : img2img as Img2ImgConfig?,
      params: params ?? this.params,
      anlas: anlas ?? this.anlas,
      openPanels: openPanels ?? this.openPanels,
      inpaint: inpaint == _unset ? this.inpaint : inpaint as InpaintJob?,
      promptPresetId: promptPresetId ?? this.promptPresetId,
      nsfw: nsfw ?? this.nsfw,
    );
  }
}
