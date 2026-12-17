/// 朗读的播放器:点哪条读哪条、回复落地自动读、边放边合成下一段。
///
/// 一条回复 → [speakableText] 清成纯文本 → [splitForSpeech] 切段 → 第一段合成好就开口,
/// 放着这段的同时合成下一段(只往前多拿一段:读到一半停了不白花钱)。合成过的段按
/// 「声音配置 + 文字」缓存在内存里([_AudioCache]),同一条再点不重复花钱。系统语音
/// 不切段,整段交给原生一口气念。
///
/// 同一时刻只读一条:点另一条、开始新的一轮、App 切到后台都会停掉正在读的。
library;

import 'dart:async';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../../core/platform/speech_audio.dart';
import '../application/assistant_controller.dart';
import '../domain/conversation.dart';
import 'tts_config.dart';
import 'tts_engines.dart';
import 'tts_text.dart';

enum TtsPhase { idle, loading, playing }

/// 正在读哪条、读到哪儿。[key] 是消息 id(设置页的试听用 [kTtsPreviewKey])。
class TtsPlayback {
  const TtsPlayback({
    this.key = '',
    this.phase = TtsPhase.idle,
    this.index = 0,
    this.total = 0,
    this.error = '',
    this.errorKey = '',
    this.errorSeq = 0,
  });

  final String key;
  final TtsPhase phase;

  /// 第几段 / 共几段(系统语音恒为 0 / 1)。
  final int index;
  final int total;

  /// 最近一次出错的原文、出错的是哪条;[errorSeq] 每出一次错加一,界面据此弹一次提示。
  final String error;
  final String errorKey;
  final int errorSeq;

  bool get active => phase != TtsPhase.idle;

  /// [k] 这条是不是正在读(含合成中)。
  bool on(String k) => active && key == k;

  TtsPlayback idle() =>
      TtsPlayback(error: error, errorKey: errorKey, errorSeq: errorSeq);
}

/// 设置页「试听」占的那个 key。
const kTtsPreviewKey = '\u0000preview';

/// 一条 AI 回复要念的字:正文 + 它反问用户的那句。
String ttsTextOf(AssistantMsg m) => [
  m.text.trim(),
  if (m.ask case final a? when a.question.trim().isNotEmpty) a.question.trim(),
].where((s) => s.isNotEmpty).join('\n');

final ttsPlayerProvider = NotifierProvider<TtsPlayer, TtsPlayback>(
  TtsPlayer.new,
);

class TtsPlayer extends Notifier<TtsPlayback> {
  /// 每次开读 / 停下加一;旧的那次一看对不上就悄悄退出。
  var _gen = 0;
  http.Client? _client;
  Completer<void>? _cancel;

  /// 自动读过的消息,同一条不读第二遍(重进页面、切会话回来)。
  final _autoPlayed = <String>{};
  AppLifecycleListener? _life;

  static final _cache = _AudioCache(24 << 20);

  @override
  TtsPlayback build() {
    ref.listen(assistantProvider, _onAssistant);
    try {
      // 没有背景音频权限:切到后台声音本来也会断,干脆停掉,回来不接着读
      _life = AppLifecycleListener(onHide: stop);
    } catch (_) {
      // 纯 Dart 测试里没有 WidgetsBinding
    }
    ref.onDispose(() {
      _life?.dispose();
      _gen++;
      _halt();
    });
    return const TtsPlayback();
  }

  /// 点了播放键:正在读这条就停,否则从头读它。
  Future<void> toggle(String key, String text) async {
    if (state.on(key)) return stop();
    await play(key, text);
  }

  /// 只在正在读 [key] 时停(离开设置页时停试听,不碰正在读的回复)。
  void stopKey(String key) {
    if (state.on(key)) stop();
  }

  void stop() {
    _gen++;
    _halt();
    if (state.active) state = state.idle();
  }

  /// 读 [text]。[service] 不给时用设置里选着的那条。
  Future<void> play(String key, String text, {TtsService? service}) async {
    final cfg = ttsConfigOf(ref);
    final s = service ?? cfg.active;
    final gen = ++_gen;
    _halt();
    final clean = speakableText(text);
    if (clean.isEmpty) {
      state = state.idle();
      return;
    }
    final parts = s.isSystem
        ? [clean]
        : splitForSpeech(clean, max: ttsMaxChars(s));
    state = TtsPlayback(
      key: key,
      phase: TtsPhase.loading,
      total: parts.length,
      error: state.error,
      errorKey: state.errorKey,
      errorSeq: state.errorSeq,
    );
    try {
      if (s.isSystem) {
        _set(gen, TtsPhase.playing, 0);
        await SpeechAudio.speak(
          clean,
          voice: s.voice,
          lang: _guessLang(clean),
          rate: cfg.rate,
        );
        return;
      }
      final client = _client = http.Client();
      final cancel = _cancel = Completer<void>();
      Future<TtsAudio> fetch(int i) {
        final f = _synth(s, parts[i], client, cancel.future);
        // 预取的那段可能没人等了(中途停下):错误别漏成未处理异常
        unawaited(f.then((_) {}, onError: (_) {}));
        return f;
      }

      var next = fetch(0);
      for (var i = 0; i < parts.length; i++) {
        _set(gen, TtsPhase.loading, i);
        final audio = await next;
        if (gen != _gen) return;
        if (i + 1 < parts.length) next = fetch(i + 1);
        _set(gen, TtsPhase.playing, i);
        final done = await SpeechAudio.play(
          audio.bytes,
          type: audio.type,
          rate: cfg.rate,
        );
        if (!done || gen != _gen) return;
      }
    } catch (e) {
      if (gen != _gen) return;
      state = TtsPlayback(
        error: _message(e),
        errorKey: key,
        errorSeq: state.errorSeq + 1,
      );
    } finally {
      if (gen == _gen) {
        _halt(native: false);
        if (state.active) state = state.idle();
      }
    }
  }

  void _set(int gen, TtsPhase phase, int index) {
    if (gen != _gen) return;
    if (state.phase == phase && state.index == index) return;
    state = TtsPlayback(
      key: state.key,
      phase: phase,
      index: index,
      total: state.total,
      error: state.error,
      errorKey: state.errorKey,
      errorSeq: state.errorSeq,
    );
  }

  /// 掐断在途的请求;[native] 时连正在放的声音一起停。
  void _halt({bool native = true}) {
    _client?.close();
    _client = null;
    if (_cancel case final c? when !c.isCompleted) c.complete();
    _cancel = null;
    if (native) unawaited(SpeechAudio.stop());
  }

  Future<TtsAudio> _synth(
    TtsService s,
    String text,
    http.Client client,
    Future<void> cancel,
  ) async {
    final k = '${s.fingerprint}\u0000$text';
    if (_cache.get(k) case final hit?) return hit;
    final a = await synthesize(s, text, client: client, cancel: cancel);
    _cache.put(k, a);
    return a;
  }

  /// 一轮刚跑完、最后一条是 AI 的回复:开着自动朗读就读它。正在读的那条被删了
  /// (重新生成、清空对话)就停。新的一轮开跑时也停,免得两轮的话叠在一起。
  void _onAssistant(AssistantState? prev, AssistantState next) {
    if (state.active &&
        state.key != kTtsPreviewKey &&
        !next.msgs.any((m) => m.id == state.key)) {
      stop();
    }
    if (prev == null) return;
    if (!prev.running && next.running) {
      if (state.active && state.key != kTtsPreviewKey) stop();
      return;
    }
    if (!prev.running || next.running) return;
    final cfg = ttsConfigOf(ref);
    if (!cfg.ready || !cfg.autoPlay) return;
    final last = next.msgs.lastOrNull;
    if (last == null || last.role != MsgRole.ai) return;
    // 打开历史会话也会 running → false:只认这一轮新长出来的那条
    if (prev.msgs.any((m) => m.id == last.id)) return;
    final text = ttsTextOf(last);
    if (text.isEmpty || !_autoPlayed.add(last.id)) return;
    // 在后台跑完的那轮不读:没有后台音频权限,拿不到音频会话,回来只会弹一个错
    final life = WidgetsBinding.instance.lifecycleState;
    if (life != null && life != AppLifecycleState.resumed) return;
    unawaited(play(last.id, text));
  }
}

/// 系统语音没选音色时按文字挑语言:有假名是日文,有汉字是中文,否则英文。
String _guessLang(String s) {
  if (RegExp(r'[\u3040-\u30FF]').hasMatch(s)) return 'ja-JP';
  if (RegExp(r'[\u3400-\u9FFF]').hasMatch(s)) return 'zh-CN';
  return 'en-US';
}

String _message(Object e) => switch (e) {
  TtsException(:final message) => message,
  PlatformException(:final message, :final code) => message ?? code,
  UnsupportedError(:final message) => message ?? '$e',
  http.ClientException(:final message) => message,
  _ => '$e',
};

/// 按总字节数封顶的 LRU:最久没用的先扔。
class _AudioCache {
  _AudioCache(this.maxBytes);

  final int maxBytes;
  final _map = <String, TtsAudio>{};
  var _bytes = 0;

  TtsAudio? get(String k) {
    final v = _map.remove(k);
    if (v != null) _map[k] = v;
    return v;
  }

  void put(String k, TtsAudio v) {
    if (v.bytes.length > maxBytes) return;
    if (_map.remove(k) case final old?) _bytes -= old.bytes.length;
    _map[k] = v;
    _bytes += v.bytes.length;
    while (_bytes > maxBytes && _map.isNotEmpty) {
      final first = _map.keys.first;
      _bytes -= _map.remove(first)!.bytes.length;
    }
  }
}
