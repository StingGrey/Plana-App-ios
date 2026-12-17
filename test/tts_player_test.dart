import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plana_app/features/assistant/tts/tts_config.dart';
import 'package:plana_app/features/assistant/tts/tts_engines.dart';
import 'package:plana_app/features/assistant/tts/tts_player.dart';
import 'package:plana_app/features/assistant/tts/tts_text.dart';

/// 不接对话的播放器:只测读、停、跳、重试这套。
class _Player extends TtsPlayer {
  @override
  TtsPlayback build() => const TtsPlayback();
}

/// 假的原生桥:play / speak 挂着,等测试说放完([finish])或被停。
class _Native {
  final calls = <MethodCall>[];
  Completer<String>? _playing;
  double progress = 0;

  List<MethodCall> named(String m) =>
      calls.where((c) => c.method == m).toList();

  void finish() {
    final c = _playing;
    if (c != null && !c.isCompleted) c.complete('done');
  }

  void _halt() {
    final c = _playing;
    if (c != null && !c.isCompleted) c.complete('stopped');
  }

  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    switch (call.method) {
      case 'play' || 'speak':
        _halt();
        return (_playing = Completer<String>()).future;
      case 'stop':
        _halt();
        return null;
      case 'pause' || 'resume' || 'seek':
        return true;
      case 'progress':
        return progress;
      default:
        return null;
    }
  }
}

var _seq = 0;

/// 每个测试一个新音色:播放器的音频缓存是全局的,别串到别的测试。
TtsService _service() => TtsService(
  id: 'a',
  format: TtsFormat.openai,
  apiKey: 'k',
  model: 'tts-1',
  voice: 'v${_seq++}',
);

Future<void> _settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

String _long(int n) => [for (var i = 0; i < n; i++) '这是第$i句话，内容稍微长一点点。'].join();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plana/speech');
  late _Native native;
  late ProviderContainer c;
  late _Player player;
  late List<String> synthCalls;

  TtsPlayback st() => c.read(ttsPlayerProvider);

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    FlutterSecureStorage.setMockInitialValues({});
    native = _Native();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, native.handle);
    synthCalls = [];
    TtsPlayer.retryDelay = Duration.zero;
    TtsPlayer.synthesizer = (s, text, {required client, cancel}) async {
      synthCalls.add(text);
      return TtsAudio(Uint8List.fromList([1, 2, 3]), 'mp3');
    };
    player = _Player();
    c = ProviderContainer(
      overrides: [ttsPlayerProvider.overrideWith(() => player)],
    );
    c.read(ttsPlayerProvider);
  });

  tearDown(() {
    player.stop();
    c.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    TtsPlayer.synthesizer = synthesize;
    debugDefaultTargetPlatformOverride = null;
  });

  test('长文本:段长 60→120→240 递增,一段段读完', () async {
    final text = _long(60);
    unawaited(player.play('m1', text, service: _service()));
    await _settle();
    final parts = st().parts;
    expect(parts.length, greaterThanOrEqualTo(4));
    expect(parts[0].length, lessThanOrEqualTo(60));
    expect(parts[1].length, lessThanOrEqualTo(120));
    expect(parts[2].length, lessThanOrEqualTo(240));
    expect(parts.every((p) => p.length <= 300), isTrue);
    expect(parts.join(), text);

    // 放第一段的同时已经在合成第二段,不多拿
    expect(st().phase, TtsPhase.playing);
    expect(synthCalls, parts.take(2).toList());
    for (var i = 0; i < parts.length; i++) {
      expect(st().index, i);
      native.finish();
      await _settle();
    }
    expect(st().phase, TtsPhase.idle);
    expect(synthCalls, parts);
    expect(native.named('play').length, parts.length);
  });

  test('超时这类错误自动再试一次,成了照常读', () async {
    var n = 0;
    TtsPlayer.synthesizer = (s, text, {required client, cancel}) async {
      synthCalls.add(text);
      if (n++ == 0) throw const TtsException('timeout', retryable: true);
      return TtsAudio(Uint8List.fromList([1]), 'mp3');
    };
    unawaited(player.play('m1', '你好。', service: _service()));
    await _settle();
    expect(synthCalls, ['你好。', '你好。']);
    expect(st().phase, TtsPhase.playing);
    expect(st().errorSeq, 0);
  });

  test('一段没读出来:停在那段,点播放从那段重试接着读', () async {
    final text = _long(12);
    var broken = true;
    final service = _service();
    unawaited(player.play('m1', text, service: service));
    await _settle();
    final parts = st().parts;
    TtsPlayer.synthesizer = (s, t, {required client, cancel}) async {
      synthCalls.add(t);
      if (broken && t == parts[2]) {
        throw const TtsException('HTTP 401: bad key');
      }
      return TtsAudio(Uint8List.fromList([1]), 'mp3');
    };
    native.finish(); // 第 1 段放完,开始放第 2 段、预取第 3 段(会失败)
    await _settle();
    native.finish();
    await _settle();
    expect(st().phase, TtsPhase.paused);
    expect(st().failed, isTrue);
    expect(st().index, 2);
    expect(st().error, 'HTTP 401: bad key');
    expect(st().errorSeq, 1);
    // 不能重试的错不自动重试
    expect(synthCalls.where((t) => t == parts[2]).length, 1);

    broken = false;
    await player.resume();
    await _settle();
    expect(st().phase, TtsPhase.playing);
    expect(st().failed, isFalse);
    expect(st().index, 2);
    expect(native.named('play').length, 3);
  });

  test('暂停 / 继续走原生;合成中暂停,合成回来了也先不放', () async {
    unawaited(player.play('m1', '第一句。第二句。', service: _service()));
    await _settle();
    expect(st().phase, TtsPhase.playing);
    await player.pause();
    expect(st().phase, TtsPhase.paused);
    expect(native.named('pause'), hasLength(1));
    await player.toggle('m1', '');
    expect(st().phase, TtsPhase.playing);
    expect(native.named('resume'), hasLength(1));

    // 合成慢:合成中按暂停
    final gate = Completer<void>();
    TtsPlayer.synthesizer = (s, t, {required client, cancel}) async {
      await gate.future;
      return TtsAudio(Uint8List.fromList([1]), 'mp3');
    };
    unawaited(player.play('m2', '慢慢来的一句。', service: _service()));
    await _settle();
    expect(st().phase, TtsPhase.loading);
    await player.pause();
    final plays = native.named('play').length;
    gate.complete();
    await _settle();
    expect(st().phase, TtsPhase.paused);
    expect(native.named('play').length, plays);
    await player.resume();
    await _settle();
    expect(st().phase, TtsPhase.playing);
    expect(native.named('play').length, plays + 1);
  });

  test('下一句、上一句、拖进度', () async {
    unawaited(player.play('m1', _long(30), service: _service()));
    await _settle();
    final parts = st().parts;
    expect(parts.length, greaterThanOrEqualTo(4));

    player.next();
    await _settle();
    expect(st().index, 1);
    expect(st().phase, TtsPhase.playing);

    // 刚开头:上一句回到上一段
    player.previous();
    await _settle();
    expect(st().index, 0);

    // 同一段里拖:原生直接跳,不重新开
    final plays = native.named('play').length;
    await player.seekTo(parts[0].length * .5 / st().locateTotal);
    final seek = native.named('seek').single.arguments as Map;
    expect(seek['to'], closeTo(.5, .01));
    expect(native.named('play').length, plays);

    // 拖到别的段:从那段中间开
    final before = parts[0].length + parts[1].length;
    await player.seekTo((before + parts[2].length * .25) / st().locateTotal);
    await _settle();
    expect(st().index, 2);
    final last = native.named('play').last.arguments as Map;
    expect(last['start'], closeTo(.25, .01));

    // 暂停着跳句:跳过去还是暂停
    await player.pause();
    player.next();
    await _settle();
    expect(st().index, 3);
    expect(st().phase, TtsPhase.paused);
  });

  test('换语速:正在放的立刻变,下次开读也用新的', () async {
    unawaited(player.play('m1', '你好。', service: _service()));
    await _settle();
    player.setRate(1.5);
    await _settle();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(native.named('setRate').single.arguments, {'rate': 1.5});
    expect(c.read(ttsConfigProvider).value?.rate, 1.5);
  });

  test('试听没读出来:直接收摊,错误留给表单', () async {
    TtsPlayer.synthesizer = (s, t, {required client, cancel}) async =>
        throw const TtsException('HTTP 401: bad key');
    await player.play(kTtsPreviewKey, '试听一下。', service: _service());
    expect(st().phase, TtsPhase.idle);
    expect(st().errorKey, kTtsPreviewKey);
    expect(st().error, 'HTTP 401: bad key');
  });

  group('TtsPlayback', () {
    const p = TtsPlayback(
      key: 'a',
      phase: TtsPhase.playing,
      parts: ['一二三四', '五六', '七八九十'],
      index: 1,
      progress: .5,
    );

    test('整条进度按字数折算', () {
      expect(p.overall, closeTo(5 / 10, 1e-9));
      expect(p.copyWith(index: 0, progress: 0).overall, 0);
      expect(p.copyWith(index: 2, progress: 1).overall, 1);
    });

    test('整条的位置落在哪段', () {
      expect(p.locate(0), (0, 0.0));
      expect(p.locate(.5), (1, .5));
      final (i, f) = p.locate(.7);
      expect(i, 2);
      expect(f, closeTo(.25, 1e-9));
      expect(p.locate(1), (2, 1.0));
    });
  });

  test('切段:系统语音、慢模型、腾讯云的封顶', () {
    expect(ttsSlowModel('gpt-realtime-2.1-mini'), isTrue);
    expect(ttsSlowModel('gpt-audio-mini'), isTrue);
    expect(ttsSlowModel('gpt-4o-mini-tts'), isFalse);
    expect(
      ttsMaxChars(const TtsService(id: 's', format: TtsFormat.system)),
      200,
    );
  });
}

extension on TtsPlayback {
  int get locateTotal => parts.fold(0, (n, p) => n + p.length);
}
