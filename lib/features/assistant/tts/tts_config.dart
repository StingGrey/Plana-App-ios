/// AI 助手的语音朗读(TTS):接哪家服务、用哪个音色、要不要自动读。
///
/// 一份 [TtsConfig] 存在**加密存储**里 —— 服务条目带 Key / Secret,与自定义接口同一条
/// 规矩(见 `custom_endpoint.dart`)。总开关默认关:朗读是用户自己要开的东西,
/// 开了才在回复底下出那颗播放键。
///
/// 各家报文差得很远(OpenAI 兼容的 `/audio/speech`、Gemini 的 interactions、Azure 的
/// SSML、豆包的分块 JSON、讯飞的 WebSocket……),格式见 [TtsFormat],请求在
/// `tts_engines.dart`。「系统语音」是本机 AVSpeechSynthesizer,不用 Key、不联网,
/// 恒在列表最前,id 固定为 [kSystemTtsId]。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../../core/auth/secure_storage.dart';

const _key = 'assistant_tts';

/// 内置「系统语音」那一条的 id。
const kSystemTtsId = 'system';

/// 报文格式。一家一种;同格式的不同服务(OpenAI、硅基流动、智谱……)靠地址区分。
enum TtsFormat {
  /// OpenAI 兼容:`POST {base}/audio/speech`,`Authorization: Bearer`。
  /// 绝大多数中转、自建(Kokoro、GPT-SoVITS 适配层……)都是这个。模型名是
  /// `gpt-realtime*` 的走 Realtime WebSocket,`gpt-audio*` 的走对话接口出音频
  /// (OpenAI 官方 `/audio/speech` 那几个模型 2027-01-06 下线,官方让迁到这两条)。
  openai,

  /// Microsoft Azure AI 语音:`{region}.tts.speech.microsoft.com`,SSML。
  azure,

  /// Gemini API 的 TTS 模型(`v1beta/interactions`)。
  gemini,

  /// Google Cloud Text-to-Speech(`text:synthesize`,Chirp 3 HD 等)。
  googleCloud,

  /// ElevenLabs(`/text-to-speech/{voice_id}`)。
  elevenlabs,

  /// Fish Audio(`/v1/tts`,音色是声音模型 id)。
  fish,

  /// MiniMax 海螺(`/v1/t2a_v2`)。
  minimax,

  /// 火山引擎豆包语音(`/api/v3/tts/unidirectional`,分块 JSON)。
  volcengine,

  /// 阿里云百炼(千问 TTS / CosyVoice)。
  dashscope,

  /// 讯飞在线语音合成(WebSocket,HMAC 签名)。
  xunfei,

  /// 腾讯云语音合成(TC3 签名)。
  tencent,

  /// 本机系统语音。只有内置那一条是这个格式。
  system,
}

/// 添加服务时可以直接选的平台:格式、地址、默认模型和音色都带好。
class TtsPreset {
  const TtsPreset({
    required this.id,
    required this.label,
    required this.format,
    this.base = '',
    this.keyUrl = '',
    this.model = '',
    this.voice = '',
    this.models = const [],
    this.audioFormat = 'mp3',
  });

  final String id;
  final String label;
  final TtsFormat format;

  /// 默认地址。空 = 这家不用地址(按区域拼,或固定的)。
  final String base;

  /// 创建 Key 的页面。
  final String keyUrl;
  final String model;
  final String voice;

  /// 模型那格的候选。
  final List<String> models;

  /// OpenAI 兼容那几家要的音频格式(智谱只出 wav / pcm)。
  final String audioFormat;
}

const kTtsPresets = <TtsPreset>[
  TtsPreset(
    id: 'openai',
    label: 'OpenAI',
    format: TtsFormat.openai,
    base: 'https://api.openai.com/v1',
    keyUrl: 'https://platform.openai.com/api-keys',
    model: 'gpt-realtime-2.1-mini',
    voice: 'marin',
    models: [
      'gpt-realtime-2.1-mini',
      'gpt-audio-1.5',
      'gpt-4o-mini-tts',
      'tts-1-hd',
      'tts-1',
    ],
  ),
  TtsPreset(
    id: 'azure',
    label: 'Azure',
    format: TtsFormat.azure,
    keyUrl: 'https://portal.azure.com/#create/Microsoft.CognitiveServicesSpeechServices',
    voice: 'zh-CN-XiaoxiaoMultilingualNeural',
  ),
  TtsPreset(
    id: 'gemini',
    label: 'Gemini',
    format: TtsFormat.gemini,
    base: 'https://generativelanguage.googleapis.com/v1beta',
    keyUrl: 'https://aistudio.google.com/apikey',
    model: 'gemini-3.8-flash-tts',
    voice: 'Kore',
    models: [
      'gemini-3.8-flash-tts',
      'gemini-3.8-flash-lite-tts',
      'gemini-3.1-flash-tts-preview',
      'gemini-2.5-pro-preview-tts',
    ],
  ),
  TtsPreset(
    id: 'google',
    label: 'Google Cloud',
    format: TtsFormat.googleCloud,
    base: 'https://texttospeech.googleapis.com/v1',
    keyUrl: 'https://console.cloud.google.com/apis/credentials',
    voice: 'cmn-CN-Chirp3-HD-Aoede',
  ),
  TtsPreset(
    id: 'elevenlabs',
    label: 'ElevenLabs',
    format: TtsFormat.elevenlabs,
    base: 'https://api.elevenlabs.io/v1',
    keyUrl: 'https://elevenlabs.io/app/settings/api-keys',
    model: 'eleven_flash_v2_5',
    models: [
      'eleven_flash_v2_5',
      'eleven_v3',
      'eleven_v4',
      'eleven_multilingual_v2',
    ],
  ),
  TtsPreset(
    id: 'fish',
    label: 'Fish Audio',
    format: TtsFormat.fish,
    base: 'https://api.fish.audio',
    keyUrl: 'https://fish.audio/app/api-keys/',
    model: 's2.1-pro',
    models: ['s2.1-pro', 's2.1-pro-free', 's2-pro', 's1'],
  ),
  TtsPreset(
    id: 'minimax',
    label: 'MiniMax',
    format: TtsFormat.minimax,
    base: 'https://api.minimax.cn',
    keyUrl: 'https://platform.minimaxi.com/user-center/basic-information/interface-key',
    model: 'speech-2.8-hd',
    voice: 'female-shaonv',
    models: [
      'speech-2.8-hd',
      'speech-2.8-turbo',
      'speech-2.6-hd',
      'speech-2.6-turbo',
      'speech-02-hd',
    ],
  ),
  TtsPreset(
    id: 'minimax-intl',
    label: 'MiniMax Global',
    format: TtsFormat.minimax,
    base: 'https://api.minimax.io',
    keyUrl: 'https://platform.minimax.io/user-center/basic-information/interface-key',
    model: 'speech-2.8-hd',
    voice: 'English_Graceful_Lady',
    models: [
      'speech-2.8-hd',
      'speech-2.8-turbo',
      'speech-2.6-hd',
      'speech-2.6-turbo',
      'speech-02-hd',
    ],
  ),
  TtsPreset(
    id: 'volcengine',
    label: '豆包语音',
    format: TtsFormat.volcengine,
    base: 'https://openspeech.bytedance.com',
    keyUrl: 'https://console.volcengine.com/speech/new/setting/apikeys',
    model: 'seed-tts-2.0',
    voice: 'zh_female_vv_uranus_bigtts',
    models: ['seed-tts-2.0', 'seed-tts-1.0', 'seed-icl-2.0'],
  ),
  TtsPreset(
    id: 'dashscope',
    label: '阿里云百炼',
    format: TtsFormat.dashscope,
    base: 'https://dashscope.aliyuncs.com/api/v1',
    keyUrl: 'https://bailian.console.aliyun.com/?tab=model#/api-key',
    model: 'qwen3-tts-flash',
    voice: 'Cherry',
    models: [
      'qwen3-tts-flash',
      'qwen-tts',
      'cosyvoice-v3-flash',
      'cosyvoice-v3-plus',
    ],
  ),
  TtsPreset(
    id: 'xunfei',
    label: '讯飞',
    format: TtsFormat.xunfei,
    base: 'wss://tts-api.xfyun.cn/v2/tts',
    keyUrl: 'https://console.xfyun.cn/services/tts',
    voice: 'xiaoyan',
  ),
  TtsPreset(
    id: 'tencent',
    label: '腾讯云',
    format: TtsFormat.tencent,
    keyUrl: 'https://console.cloud.tencent.com/cam/capi',
    voice: '501004',
  ),
  TtsPreset(
    id: 'siliconflow',
    label: '硅基流动',
    format: TtsFormat.openai,
    base: 'https://api.siliconflow.cn/v1',
    keyUrl: 'https://cloud.siliconflow.cn/account/ak',
    model: 'FunAudioLLM/CosyVoice2-0.5B',
    voice: 'FunAudioLLM/CosyVoice2-0.5B:anna',
    models: ['FunAudioLLM/CosyVoice2-0.5B', 'IndexTeam/IndexTTS-2'],
  ),
  TtsPreset(
    id: 'zhipu',
    label: '智谱',
    format: TtsFormat.openai,
    base: 'https://open.bigmodel.cn/api/paas/v4',
    keyUrl: 'https://bigmodel.cn/usercenter/proj-mgmt/apikeys',
    model: 'glm-tts',
    voice: 'tongtong',
    models: ['glm-tts'],
    audioFormat: 'wav',
  ),
];

/// 按格式 + 地址认出是哪一家;认不出(中转、自建)返回 null。
/// 不用地址的几家(Azure、腾讯云)恒为那一家。
TtsPreset? ttsPresetOf(TtsFormat format, String baseUrl) {
  String norm(String u) =>
      u.trim().toLowerCase().replaceAll(RegExp(r'/+$'), '');
  final b = norm(baseUrl);
  for (final p in kTtsPresets) {
    if (p.format != format) continue;
    if (p.base.isEmpty || norm(p.base) == b) return p;
  }
  return null;
}

/// 这个格式下用得上哪几格。表单和「填齐没」都按它走。
class TtsFields {
  const TtsFields({
    this.base = true,
    this.region = false,
    this.appId = false,
    this.appIdRequired = false,
    this.key = true,
    this.secret = false,
    this.model = true,
    this.style = false,
  });

  final bool base;
  final bool region;
  final bool appId;
  final bool appIdRequired;
  final bool key;
  final bool secret;
  final bool model;
  final bool style;
}

TtsFields ttsFieldsOf(TtsFormat f) => switch (f) {
  TtsFormat.openai => const TtsFields(style: true),
  TtsFormat.azure => const TtsFields(base: false, region: true, model: false),
  TtsFormat.gemini => const TtsFields(style: true),
  TtsFormat.googleCloud => const TtsFields(model: false),
  TtsFormat.elevenlabs => const TtsFields(),
  TtsFormat.fish => const TtsFields(),
  TtsFormat.minimax => const TtsFields(),
  // 新控制台只要 API Key;旧控制台是 App ID + Access Token
  TtsFormat.volcengine => const TtsFields(appId: true, style: true),
  TtsFormat.dashscope => const TtsFields(),
  TtsFormat.xunfei => const TtsFields(
    appId: true,
    appIdRequired: true,
    secret: true,
    model: false,
  ),
  TtsFormat.tencent => const TtsFields(
    base: false,
    region: true,
    appId: true,
    appIdRequired: true,
    model: false,
  ),
  TtsFormat.system => const TtsFields(base: false, key: false, model: false),
};

/// 一条语音服务。字段按格式取用(见 [ttsFieldsOf]),用不上的恒为空。
class TtsService {
  const TtsService({
    required this.id,
    required this.format,
    this.name = '',
    this.baseUrl = '',
    this.region = '',
    this.appId = '',
    this.apiKey = '',
    this.secret = '',
    this.model = '',
    this.voice = '',
    this.style = '',
    this.audioFormat = 'mp3',
  });

  /// 内置的系统语音。[voice] 空 = 跟着系统语言挑。
  static const system = TtsService(id: kSystemTtsId, format: TtsFormat.system);

  final String id;
  final TtsFormat format;

  /// 界面上的名字。空的话按地址认出的平台名或主机名。
  final String name;

  /// 末尾无斜杠。空 = 用这家的默认地址。
  final String baseUrl;

  /// Azure 的区域(`eastasia`)、腾讯云的地域(可空)。
  final String region;

  /// 讯飞的 APPID、豆包旧控制台的 App ID、腾讯云的 SecretId。
  final String appId;

  /// API Key;讯飞是 APIKey,腾讯云是 SecretKey,豆包旧控制台是 Access Token。
  final String apiKey;

  /// 讯飞的 APISecret。
  final String secret;

  /// 模型;豆包是资源 ID(`seed-tts-2.0`)。
  final String model;

  /// 音色 id(各家叫法不同:voice / voice_id / speaker / reference_id / vcn / VoiceType)。
  final String voice;

  /// 说话风格(OpenAI 的 instructions、Gemini 的 style、豆包 2.0 的 context_texts)。可空。
  final String style;

  /// OpenAI 兼容那条要的音频格式。AVAudioPlayer 放得了的才给选(不收 ogg)。
  final String audioFormat;

  bool get isSystem => format == TtsFormat.system;

  TtsFields get fields => ttsFieldsOf(format);

  TtsPreset? get preset => ttsPresetOf(format, effectiveBase);

  /// 实际请求的地址(末尾无斜杠)。
  String get effectiveBase {
    final b = baseUrl.trim();
    if (b.isNotEmpty) return b.replaceAll(RegExp(r'/+$'), '');
    for (final p in kTtsPresets) {
      if (p.format == format && p.base.isNotEmpty) return p.base;
    }
    return '';
  }

  /// 填齐了才能用。缺一样就发不出去,列表里置灰。
  bool get usable {
    if (isSystem) return true;
    final f = fields;
    if (f.key && apiKey.trim().isEmpty) return false;
    if (f.appIdRequired && appId.trim().isEmpty) return false;
    if (f.secret && secret.trim().isEmpty) return false;
    if (format == TtsFormat.azure && region.trim().isEmpty) return false;
    if (f.model && model.trim().isEmpty) return false;
    // 系统语音不填音色按系统语言挑;别家都得有
    return voice.trim().isNotEmpty;
  }

  String get displayName {
    if (name.trim().isNotEmpty) return name.trim();
    if (preset case final p?) return p.label;
    final host = Uri.tryParse(effectiveBase)?.host ?? '';
    return host.isNotEmpty ? host : effectiveBase;
  }

  /// 合成结果缓存的键:影响声音的字段都在里面,名字、id 不算。
  String get fingerprint => jsonEncode([
    format.name,
    effectiveBase,
    region.trim(),
    appId.trim(),
    model.trim(),
    voice.trim(),
    style.trim(),
    audioFormat,
  ]);

  TtsService copyWith({
    String? name,
    TtsFormat? format,
    String? baseUrl,
    String? region,
    String? appId,
    String? apiKey,
    String? secret,
    String? model,
    String? voice,
    String? style,
    String? audioFormat,
  }) => TtsService(
    id: id,
    name: name ?? this.name,
    format: format ?? this.format,
    baseUrl: baseUrl ?? this.baseUrl,
    region: region ?? this.region,
    appId: appId ?? this.appId,
    apiKey: apiKey ?? this.apiKey,
    secret: secret ?? this.secret,
    model: model ?? this.model,
    voice: voice ?? this.voice,
    style: style ?? this.style,
    audioFormat: audioFormat ?? this.audioFormat,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'format': format.name,
    if (name.isNotEmpty) 'name': name,
    if (baseUrl.isNotEmpty) 'baseUrl': baseUrl,
    if (region.isNotEmpty) 'region': region,
    if (appId.isNotEmpty) 'appId': appId,
    if (apiKey.isNotEmpty) 'apiKey': apiKey,
    if (secret.isNotEmpty) 'secret': secret,
    if (model.isNotEmpty) 'model': model,
    if (voice.isNotEmpty) 'voice': voice,
    if (style.isNotEmpty) 'style': style,
    if (audioFormat != 'mp3') 'audioFormat': audioFormat,
  };

  static TtsService? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id']?.toString() ?? '';
    final format = TtsFormat.values.asNameMap()[j['format']];
    if (id.isEmpty || format == null) return null;
    String s(String k) => j[k]?.toString() ?? '';
    return TtsService(
      id: id,
      format: format,
      name: s('name'),
      baseUrl: s('baseUrl'),
      region: s('region'),
      appId: s('appId'),
      apiKey: s('apiKey'),
      secret: s('secret'),
      model: s('model'),
      voice: s('voice'),
      style: s('style'),
      audioFormat: switch (j['audioFormat']) {
        final String f when kTtsAudioFormats.contains(f) => f,
        _ => 'mp3',
      },
    );
  }
}

/// OpenAI 兼容那条可选的音频格式(iOS 的 AVAudioPlayer 都放得了)。
const kTtsAudioFormats = ['mp3', 'wav', 'aac', 'flac'];

class TtsConfig {
  const TtsConfig({
    this.enabled = false,
    this.autoPlay = false,
    this.rate = 1.0,
    this.selected = kSystemTtsId,
    this.services = const [],
    this.system = TtsService.system,
  });

  /// 语速的范围与步长(播放时整体变速,不变调;各家报文里的语速不动)。
  static const rateMin = 0.5;
  static const rateMax = 2.0;
  static const rateStep = 0.1;

  /// 总开关:开着才在回复底下出播放键。
  final bool enabled;

  /// 回复一落地就自动读。
  final bool autoPlay;

  /// 播放语速,1 = 原速。
  final double rate;

  /// 用哪一条:[kSystemTtsId] 或某条 [services] 的 id。
  final String selected;

  /// 用户加的服务(不含系统语音)。
  final List<TtsService> services;

  /// 系统语音那条(只存选的音色)。
  final TtsService system;

  /// 全部可选的:系统语音在最前。
  List<TtsService> get all => [system, ...services];

  /// 选着的那条;选的被删了退回系统语音。
  TtsService get active =>
      services.where((s) => s.id == selected).firstOrNull ?? system;

  /// 现在点得了播放:开着、选着的那条填齐了。
  bool get ready => enabled && active.usable;

  TtsConfig copyWith({
    bool? enabled,
    bool? autoPlay,
    double? rate,
    String? selected,
    List<TtsService>? services,
    TtsService? system,
  }) => TtsConfig(
    enabled: enabled ?? this.enabled,
    autoPlay: autoPlay ?? this.autoPlay,
    rate: rate ?? this.rate,
    selected: selected ?? this.selected,
    services: services ?? this.services,
    system: system ?? this.system,
  );

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'autoPlay': autoPlay,
    'rate': rate,
    'selected': selected,
    'services': [for (final s in services) s.toJson()],
    if (system.voice.isNotEmpty) 'systemVoice': system.voice,
  };

  factory TtsConfig.fromJson(Map<String, dynamic> j) {
    final services = [
      if (j['services'] case final List l)
        for (final e in l)
          if (TtsService.fromJson(e) case final s? when !s.isSystem) s,
    ];
    return TtsConfig(
      enabled: j['enabled'] == true,
      autoPlay: j['autoPlay'] == true,
      rate: switch (j['rate']) {
        final num v when v.isFinite =>
          v.toDouble().clamp(rateMin, rateMax).toDouble(),
        _ => 1.0,
      },
      selected: switch (j['selected']) {
        final String id when services.any((s) => s.id == id) => id,
        _ => kSystemTtsId,
      },
      services: services,
      system: TtsService.system.copyWith(
        voice: j['systemVoice']?.toString() ?? '',
      ),
    );
  }
}

final ttsConfigProvider = AsyncNotifierProvider<TtsConfigNotifier, TtsConfig>(
  TtsConfigNotifier.new,
  retry: (_, _) => null,
);

class TtsConfigNotifier extends AsyncNotifier<TtsConfig> {
  // 同 CustomEndpointsNotifier:必须用共享的那份加密存储配置
  FlutterSecureStorage get _storage => ref.read(secureStorageProvider);

  var _seq = 0;
  Future<void> _chain = Future.value();

  String newId() => 'tts${DateTime.now().microsecondsSinceEpoch}_${_seq++}';

  @override
  Future<TtsConfig> build() async {
    try {
      final raw = await _storage.read(key: _key);
      if (raw == null || raw.isEmpty) return const TtsConfig();
      return TtsConfig.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return const TtsConfig();
    }
  }

  /// 先改状态(立即生效),再按序落盘。
  Future<void> patch(TtsConfig Function(TtsConfig) change) {
    final op = _chain.catchError((Object _, StackTrace _) {}).then((_) async {
      if (state.isLoading || state.hasError) await future;
      final next = change(state.value ?? const TtsConfig());
      state = AsyncData(next);
      await _storage.write(key: _key, value: jsonEncode(next.toJson()));
    });
    _chain = op.catchError((Object _, StackTrace _) {});
    return op;
  }

  /// 新增或就地替换(按 id)。系统语音只换音色。
  Future<void> put(TtsService s) => patch((c) {
    if (s.isSystem) {
      return c.copyWith(system: c.system.copyWith(voice: s.voice));
    }
    final list = [...c.services];
    final i = list.indexWhere((x) => x.id == s.id);
    if (i < 0) {
      list.add(s);
    } else {
      list[i] = s;
    }
    return c.copyWith(services: list);
  });

  Future<void> remove(String id) => patch(
    (c) => c.copyWith(
      services: [
        for (final s in c.services)
          if (s.id != id) s,
      ],
      selected: c.selected == id ? kSystemTtsId : null,
    ),
  );

  Future<void> select(String id) => patch((c) => c.copyWith(selected: id));
}

/// 同步读一份;还没读完按默认(总开关关)算。
TtsConfig ttsConfigOf(Ref ref) =>
    ref.read(ttsConfigProvider).value ?? const TtsConfig();
