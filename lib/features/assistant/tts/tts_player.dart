/// 朗读的播放器:点哪条读哪条、回复落地自动读、边放边合成下一段,能暂停、跳句、拖进度。
///
/// 一条回复 → [speakableText] 清成纯文本 → [splitForSpeech] 切段 → 第一段合成好就开口,
/// 放着这段的同时合成下一段(只往前多拿一段:读到一半停了不白花钱)。合成过的段按
/// 「声音配置 + 文字」缓存在内存里([_AudioCache]),同一条再点、往回跳都不重复花钱。
/// 系统语音同样切段(上一句下一句、拖进度要用),只是不用合成,直接交给原生念。
///
/// 一段没合成出来(超时、限流、断网)先自动再试一次;还不行就**停在那一段**、标成失败,
/// 点播放从那段接着试,不用从头读。
///
/// 同一时刻只读一条:点另一条、开始新的一轮都会停掉正在读的。App 切到后台、来电是暂停,
/// 回来点一下接着读。
library;

import 'dart:async';
import 'dart:io' show IOException;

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

/// [paused]:停在原处;[TtsPlayback.failed] 时是那段没读出来停下的。
enum TtsPhase { idle, loading, playing, paused }

/// 正在读哪条、读到哪儿。[key] 是消息 id(设置页的试听用 [kTtsPreviewKey])。
class TtsPlayback {
  const TtsPlayback({
    this.key = '',
    this.phase = TtsPhase.idle,
    this.parts = const [],
    this.index = 0,
    this.progress = 0,
    this.failed = false,
    this.error = '',
    this.errorKey = '',
    this.errorSeq = 0,
  });

  final String key;
  final TtsPhase phase;

  /// 切好的段;[index] 是正在读(或停在)哪段,[progress] 是这段读到哪儿(0–1)。
  final List<String> parts;
  final int index;
  final double progress;

  /// 停在 [index] 这段是因为它没读出来;接着播放 = 重试这段。
  final bool failed;

  /// 最近一次出错的原文、出错的是哪条;[errorSeq] 每出一次错加一,界面据此弹一次提示。
  final String error;
  final String errorKey;
  final int errorSeq;

  int get total => parts.length;

  bool get active => phase != TtsPhase.idle;

  /// 在出声或马上要出声(合成中);暂停不算。
  bool get busy => phase == TtsPhase.loading || phase == TtsPhase.playing;

  /// [k] 这条是不是正在读(含合成中、暂停着)。
  bool on(String k) => active && key == k;

  /// 正在读的那段原文。
  String get sentence => index < parts.length ? parts[index] : '';

  /// 整条读到哪儿(0–1),按字数折算。
  double get overall {
    var all = 0;
    var before = 0;
    for (var i = 0; i < parts.length; i++) {
      all += parts[i].length;
      if (i < index) before += parts[i].length;
    }
    if (all == 0) return 0;
    return ((before + sentence.length * progress) / all).clamp(0.0, 1.0);
  }

  /// 整条的 [at](0–1)落在哪段的哪儿。
  (int, double) locate(double at) {
    final all = parts.fold<int>(0, (n, p) => n + p.length);
    if (all == 0) return (0, 0);
    var pos = at.clamp(0.0, 1.0) * all;
    for (var i = 0; i < parts.length; i++) {
      final n = parts[i].length;
      if (pos < n || i == parts.length - 1) {
        return (i, n == 0 ? 0 : (pos / n).clamp(0.0, 1.0));
      }
      pos -= n;
    }
    return (0, 0);
  }

  TtsPlayback copyWith({
    TtsPhase? phase,
    int? index,
    double? progress,
    bool? failed,
    String? error,
    String? errorKey,
    int? errorSeq,
  }) => TtsPlayback(
    key: key,
    phase: phase ?? this.phase,
    parts: parts,
    index: index ?? this.index,
    progress: progress ?? this.progress,
    failed: failed ?? this.failed,
    error: error ?? this.error,
    errorKey: errorKey ?? this.errorKey,
    errorSeq: errorSeq ?? this.errorSeq,
  );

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

typedef TtsSynthesizer = Future<TtsAudio> Function(
  TtsService s,
  String text, {
  required http.Client client,
  Future<void>? cancel,
});

final ttsPlayerProvider = NotifierProvider<TtsPlayer, TtsPlayback>(
  TtsPlayer.new,
);

class TtsPlayer extends Notifier<TtsPlayback> {
  /// 测试里换掉真的网络请求。
  @visibleForTesting
  static TtsSynthesizer synthesizer = synthesize;

  /// 自动重试前等多久。
  @visibleForTesting
  static Duration retryDelay = const Duration(milliseconds: 1200);

  /// 每次开读一段 / 跳段 / 停下加一;旧的那轮一看对不上就悄悄退出。
  var _gen = 0;

  // ── 这一条的会话:停下或读完才清 ──
  TtsService? _service;
  http.Client? _client;
  Completer<void>? _cancel;
  var _rate = 1.0;
  var _lang = '';
  final _fetching = <int, Future<TtsAudio>>{};

  /// [play] 返回的那个:读完、停下、或卡在没读出来的那段时完成。
  Completer<void>? _over;

  /// 原生那边挂着这一轮的一段(在放或暂停着)。
  var _native = false;

  /// 系统语音从这段的哪儿开念的(0–1):原生报的进度是剩下那截的。
  var _base = 0.0;

  /// 暂停着的时候合成回来了:在这儿等继续。
  Completer<void>? _resume;
  Timer? _poll;

  /// 自动读过的消息,同一条不读第二遍(重进页面、切会话回来)。
  final _autoPlayed = <String>{};
  AppLifecycleListener? _life;

  static final _cache = _AudioCache(24 << 20);

  @override
  TtsPlayback build() {
    ref.listen(assistantProvider, _onAssistant);
    try {
      // 没有后台音频权限:切到后台声音本来也会断。先暂停,回来点一下接着读
      _life = AppLifecycleListener(onHide: _onHide);
    } catch (_) {
      // 纯 Dart 测试里没有 WidgetsBinding
    }
    SpeechAudio.onInterrupted = _onInterrupted;
    ref.onDispose(() {
      _life?.dispose();
      SpeechAudio.onInterrupted = null;
      _gen++;
      _end();
    });
    return const TtsPlayback();
  }

  // ───────────────────────── 对外 ─────────────────────────

  /// 回复底下那颗键:没在读这条就从头读;在读就暂停,暂停着就接着读。
  Future<void> toggle(String key, String text) async {
    if (!state.on(key)) return play(key, text);
    return state.busy ? pause() : resume();
  }

  /// 只在正在读 [key] 时停(离开设置页时停试听,不碰正在读的回复)。
  void stopKey(String key) {
    if (state.on(key)) stop();
  }

  void stop() {
    _gen++;
    _end();
    if (state.active) state = state.idle();
  }

  /// 从头读 [text]。[service] 不给时用设置里选着的那条。
  /// 读完、被停、或卡在没读出来的那段时返回。
  Future<void> play(String key, String text, {TtsService? service}) {
    stop();
    final cfg = ttsConfigOf(ref);
    final s = service ?? cfg.active;
    final clean = speakableText(text);
    if (clean.isEmpty) return Future.value();
    final max = ttsMaxChars(s);
    // 系统语音不用等合成,第一段不必特意短
    final parts = splitForSpeech(clean, max: max, first: s.isSystem ? max : 60);
    _service = s;
    _rate = cfg.rate;
    _lang = _guessLang(clean);
    if (!s.isSystem) _client = http.Client();
    _cancel = Completer<void>();
    final over = _over = Completer<void>();
    state = TtsPlayback(
      key: key,
      phase: TtsPhase.loading,
      parts: parts,
      error: state.error,
      errorKey: state.errorKey,
      errorSeq: state.errorSeq,
    );
    _start(0, 0);
    return over.future;
  }

  /// 暂停。合成中暂停:合成照常回来,回来了先不放。
  Future<void> pause() async {
    if (!state.busy) return;
    _stopPoll();
    state = state.copyWith(phase: TtsPhase.paused);
    if (!_native || await SpeechAudio.pause()) return;
    // 系统语音刚交出去、还没开口时暂停不住:稍等再按一次
    final gen = _gen;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    if (gen == _gen && _native && state.phase == TtsPhase.paused) {
      await SpeechAudio.pause();
    }
  }

  /// 接着读;停在没读出来的那段就重试那段。
  Future<void> resume() async {
    if (state.phase != TtsPhase.paused) return;
    if (state.failed) return _start(state.index, state.progress);
    if (_native) {
      final gen = _gen;
      state = state.copyWith(phase: TtsPhase.playing);
      _startPoll(gen);
      final ok = await SpeechAudio.resume();
      // 接不上(那段已经没了):从停下的地方重开这段
      if (!ok && gen == _gen && state.phase == TtsPhase.playing) {
        _start(state.index, state.progress);
      }
      return;
    }
    // 合成好了在等:放它走,它自己切到 playing
    if (_resume != null) return _wake();
    state = state.copyWith(phase: TtsPhase.loading);
  }

  /// 下一句;已经是最后一句就停。暂停着跳过去还是暂停着。
  void next() {
    if (!state.active) return;
    if (state.index + 1 >= state.total) return stop();
    _start(state.index + 1, 0, paused: _holding);
  }

  /// 上一句;这句已经读了一截(约三秒)就回到这句开头。
  void previous() {
    if (!state.active) return;
    final into = state.progress * state.sentence.length;
    final i = into > 12 || state.index == 0 ? state.index : state.index - 1;
    _start(i, 0, paused: _holding);
  }

  /// 拖进度条松手:跳到整条的 [at](0–1)。同一段里的音频直接跳,不重新合成。
  Future<void> seekTo(double at) async {
    if (!state.active) return;
    final (i, f) = state.locate(at);
    final hold = _holding;
    if (i == state.index && _native && !(_service?.isSystem ?? true)) {
      final gen = _gen;
      state = state.copyWith(progress: f);
      if (await SpeechAudio.seek(f) || gen != _gen) return;
    }
    _start(i, f, paused: hold);
  }

  /// 换语速:存进设置,正在放的立刻变。
  void setRate(double rate) {
    final r = rate.clamp(TtsConfig.rateMin, TtsConfig.rateMax).toDouble();
    unawaited(
      ref.read(ttsConfigProvider.notifier).patch((c) => c.copyWith(rate: r)),
    );
    _rate = r;
    if (!_native) return;
    if (_service?.isSystem ?? false) {
      // 系统语音一句念出去就改不了速:从刚才那儿用新语速接着念
      if (state.phase == TtsPhase.playing) _start(state.index, state.progress);
    } else {
      unawaited(SpeechAudio.setRate(r));
    }
  }

  // ───────────────────────── 内部 ─────────────────────────

  /// 正常暂停着(不是卡在失败那段):跳句、拖进度之后也保持暂停。
  bool get _holding => state.phase == TtsPhase.paused && !state.failed;

  /// 从第 [index] 段的 [offset] 处(0–1)重新开读。
  void _start(int index, double offset, {bool paused = false}) {
    if (_service == null) return;
    final gen = ++_gen;
    _stopPoll();
    _wake(); // 在等继续的那轮放它走,它一看 gen 对不上就退了
    if (_native) {
      _native = false;
      unawaited(SpeechAudio.stop());
    }
    state = state.copyWith(
      phase: paused ? TtsPhase.paused : TtsPhase.loading,
      index: index,
      progress: offset,
      failed: false,
    );
    unawaited(_run(gen, index, offset));
  }

  Future<void> _run(int gen, int from, double offset) async {
    final s = _service!;
    var i = from;
    var start = offset;
    try {
      for (; i < state.total; i++) {
        if (gen != _gen) return;
        final seg = state.parts[i];
        _set(
          gen,
          index: i,
          progress: start,
          phase: state.phase == TtsPhase.paused ? null : TtsPhase.loading,
        );
        TtsAudio? audio;
        if (!s.isSystem) {
          audio = await _fetch(i);
          if (gen != _gen) return;
          _prefetch(i + 1);
        }
        if (state.phase == TtsPhase.paused) {
          await (_resume = Completer<void>()).future;
          if (gen != _gen) return;
        }
        _set(gen, phase: TtsPhase.playing);
        _native = true;
        _startPoll(gen);
        final bool done;
        if (audio != null) {
          _base = 0;
          done = await SpeechAudio.play(
            audio.bytes,
            type: audio.type,
            rate: _rate,
            start: start,
          );
        } else {
          final at = _wordStart(seg, (start * seg.length).floor());
          _base = seg.isEmpty ? 0 : at / seg.length;
          done = await SpeechAudio.speak(
            seg.substring(at),
            voice: s.voice,
            lang: _lang,
            rate: _rate,
          );
        }
        if (gen != _gen) return;
        _native = false;
        _stopPoll();
        // 原生那边被别的停掉了(不是这边停的):当作停
        if (!done) return stop();
        start = 0;
      }
      if (gen == _gen) stop();
    } catch (e) {
      if (gen == _gen) _fail(i, e);
    }
  }

  void _set(int gen, {TtsPhase? phase, int? index, double? progress}) {
    if (gen != _gen) return;
    state = state.copyWith(phase: phase, index: index, progress: progress);
  }

  /// 第 [i] 段没读出来:停在这段,标成失败,点播放重试。试听直接收摊,错写在表单里。
  void _fail(int i, Object e) {
    _native = false;
    _stopPoll();
    _fetching.remove(i);
    // 放不出来的那份(解码失败)别留在缓存里,重试时重新合成
    if (_service case final s? when i < state.total) {
      _cache.remove(_cacheKey(s, state.parts[i]));
    }
    final msg = _message(e);
    final seq = state.errorSeq + 1;
    if (state.key == kTtsPreviewKey) {
      _gen++;
      _end();
      state = TtsPlayback(error: msg, errorKey: kTtsPreviewKey, errorSeq: seq);
      return;
    }
    state = state.copyWith(
      phase: TtsPhase.paused,
      index: i,
      failed: true,
      error: msg,
      errorKey: state.key,
      errorSeq: seq,
    );
    _settle();
  }

  Future<TtsAudio> _fetch(int i) => _fetching[i] ??= _load(state.parts[i]);

  /// 往前多合成一段;没人等时的错误别漏成未处理异常。
  void _prefetch(int i) {
    if (i >= state.total || _fetching.containsKey(i)) return;
    unawaited(_fetch(i).then((_) {}, onError: (_) {}));
  }

  /// 合成一段:先查缓存;超时、限流、断网这类自动再试一次。
  Future<TtsAudio> _load(String text) async {
    final s = _service!;
    final client = _client!;
    final cancel = _cancel!;
    final k = _cacheKey(s, text);
    if (_cache.get(k) case final hit?) return hit;
    TtsAudio a;
    try {
      a = await synthesizer(s, text, client: client, cancel: cancel.future);
    } catch (e) {
      if (cancel.isCompleted || !_retryable(e)) rethrow;
      await Future.any([Future<void>.delayed(retryDelay), cancel.future]);
      if (cancel.isCompleted) rethrow;
      a = await synthesizer(s, text, client: client, cancel: cancel.future);
    }
    _cache.put(k, a);
    return a;
  }

  String _cacheKey(TtsService s, String text) => '${s.fingerprint}\u0000$text';

  void _startPoll(int gen) {
    _poll?.cancel();
    _poll = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => _tick(gen),
    );
  }

  void _stopPoll() {
    _poll?.cancel();
    _poll = null;
  }

  Future<void> _tick(int gen) async {
    final p = await SpeechAudio.progress();
    if (p == null || gen != _gen || state.phase != TtsPhase.playing) return;
    final v = (_base + (1 - _base) * p).clamp(0.0, 1.0);
    if ((v - state.progress).abs() < .002) return;
    state = state.copyWith(progress: v);
  }

  void _wake() {
    final c = _resume;
    _resume = null;
    if (c != null && !c.isCompleted) c.complete();
  }

  void _settle() {
    final o = _over;
    _over = null;
    if (o != null && !o.isCompleted) o.complete();
  }

  /// 收摊:掐断在途的请求、停声、清掉这一条的会话(不动 [state])。
  void _end() {
    _stopPoll();
    _wake();
    _client?.close();
    _client = null;
    if (_cancel case final c? when !c.isCompleted) c.complete();
    _cancel = null;
    _fetching.clear();
    _service = null;
    if (_native) unawaited(SpeechAudio.stop());
    _native = false;
    _settle();
  }

  void _onHide() {
    if (!state.active) return;
    if (state.key == kTtsPreviewKey) return stop();
    unawaited(pause());
  }

  /// 来电、闹钟把声音抢走了:原生已经停在原处,这边跟着变成暂停。
  void _onInterrupted() {
    if (state.phase != TtsPhase.playing) return;
    _stopPoll();
    state = state.copyWith(phase: TtsPhase.paused);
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

/// 系统语音从段中间开念:落在英文单词中间就退到词首,别念半个词。
int _wordStart(String s, int at) {
  if (s.isEmpty) return 0;
  var i = at.clamp(0, s.length - 1);
  bool word(int c) =>
      (c >= 0x30 && c <= 0x39) ||
      (c >= 0x41 && c <= 0x5A) ||
      (c >= 0x61 && c <= 0x7A) ||
      c == 0x27;
  while (i > 0 && word(s.codeUnitAt(i - 1)) && word(s.codeUnitAt(i))) {
    i--;
  }
  return i;
}

/// 再试一次多半就好的错:超时、限流、5xx、连接断了。
bool _retryable(Object e) => switch (e) {
  TtsException(:final retryable) => retryable,
  http.ClientException() || IOException() || TimeoutException() => true,
  _ => false,
};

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
    remove(k);
    _map[k] = v;
    _bytes += v.bytes.length;
    while (_bytes > maxBytes && _map.isNotEmpty) {
      final first = _map.keys.first;
      _bytes -= _map.remove(first)!.bytes.length;
    }
  }

  void remove(String k) {
    if (_map.remove(k) case final old?) _bytes -= old.bytes.length;
  }
}
