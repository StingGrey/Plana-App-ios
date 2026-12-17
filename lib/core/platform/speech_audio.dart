import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';
import 'platform_support.dart';

/// 系统音色(AVSpeechSynthesisVoice)。[quality] 1 默认、2 增强、3 高级。
class SystemVoice {
  const SystemVoice({
    required this.id,
    required this.name,
    required this.lang,
    this.quality = 1,
  });

  final String id;
  final String name;
  final String lang;
  final int quality;
}

/// 放音频 / 系统语音朗读的原生桥(tool/ios/SceneDelegate.swift 的 SpeechBridge)。
///
/// [play] 和 [speak] 在**放完或被停**时才返回:放完回 true,被 [stop] 或新的一段
/// 顶掉回 false;[pause] 着的时候一直挂着,[resume] 之后接着等。同一时刻只出一个声。
/// 解码失败、音频会话拿不到时抛 [PlatformException]。来电、别的 App 抢了声音时原生
/// 自己暂停,再通过 [onInterrupted] 告诉这边。
/// 只有 iOS 接了;别的平台抛 [UnsupportedError]。
class SpeechAudio {
  SpeechAudio._();

  static const _ch = MethodChannel('plana/speech');

  static bool get supported => isIOSPlatform;

  static void Function()? _onInterrupted;

  /// 被系统打断(来电、闹钟)时调;原生那边已经停在原处了。
  static set onInterrupted(void Function()? f) {
    _onInterrupted = f;
    if (!supported) return;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'interrupted') _onInterrupted?.call();
    });
  }

  static void _check() {
    if (!supported) throw UnsupportedError(l10nNow.ttsErrPlatform);
  }

  static Future<bool> _run(String method, Map<String, Object?> args) async {
    _check();
    try {
      return await _ch.invokeMethod<String>(method, args) == 'done';
    } on MissingPluginException {
      throw UnsupportedError(l10nNow.ttsErrPlatform);
    }
  }

  /// 放一段音频。[type] 是容器格式提示(`mp3`、`wav`),[rate] 0.5–2 变速不变调,
  /// [start] 0–1 从这段的哪儿开始。
  static Future<bool> play(
    Uint8List bytes, {
    String type = '',
    double rate = 1,
    double start = 0,
  }) => _run('play', {
    'bytes': bytes,
    'type': type,
    'rate': rate,
    'start': start,
  });

  /// 用系统语音念。[voice] 空时按 [lang](如 `zh-CN`)挑,再空按系统语言。
  static Future<bool> speak(
    String text, {
    String voice = '',
    String lang = '',
    double rate = 1,
  }) =>
      _run('speak', {'text': text, 'voice': voice, 'lang': lang, 'rate': rate});

  static Future<void> stop() async {
    if (!supported) return;
    try {
      await _ch.invokeMethod<void>('stop');
    } on MissingPluginException {
      // 原生桥没接上:本来也没在放
    }
  }

  /// 停在原处。没东西在放回 false。
  static Future<bool> pause() => _ask<bool>('pause').then((v) => v ?? false);

  /// 接着放。接不上回 false(那段已经没了,得从头开这一段)。
  static Future<bool> resume() => _ask<bool>('resume').then((v) => v ?? false);

  /// 这一段放到哪儿了,0–1;没在放回 null。
  static Future<double?> progress() =>
      _ask<num>('progress').then((v) => v?.toDouble());

  /// 在正在放的这段音频里跳到 [to](0–1)。系统语音跳不了,回 false。
  static Future<bool> seek(double to) =>
      _ask<bool>('seek', {'to': to}).then((v) => v ?? false);

  /// 正在放的音频立刻换语速(系统语音下一段才生效)。
  static Future<void> setRate(double rate) =>
      _ask<void>('setRate', {'rate': rate});

  /// 不出声的小调用:别的平台、没接上原生桥时当没在放。
  static Future<T?> _ask<T>(String method, [Map<String, Object?>? args]) async {
    if (!supported) return null;
    try {
      return await _ch.invokeMethod<T>(method, args);
    } on MissingPluginException {
      return null;
    }
  }

  /// 本机的系统音色,按语言、名字排好。
  static Future<List<SystemVoice>> voices() async {
    _check();
    final List<Object?> raw;
    try {
      raw = await _ch.invokeListMethod<Object?>('voices') ?? const [];
    } on MissingPluginException {
      throw UnsupportedError(l10nNow.ttsErrPlatform);
    }
    final out = [
      for (final v in raw)
        if (v case {
          'id': final String id,
          'name': final String name,
          'lang': final String lang,
          'quality': final Object? q,
        })
          SystemVoice(
            id: id,
            name: name,
            lang: lang,
            quality: q is int ? q : 1,
          ),
    ];
    out.sort((a, b) {
      final l = a.lang.compareTo(b.lang);
      if (l != 0) return l;
      final q = b.quality.compareTo(a.quality);
      return q != 0 ? q : a.name.compareTo(b.name);
    });
    return out;
  }
}
