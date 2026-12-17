/// 各家 TTS 的请求:一段文字进去,一段音频(mp3 / wav……)出来。
///
/// 只管「这一段怎么合成」,切段、排队、缓存、播放都在 `tts_player.dart`。每家的报文
/// 形状见 [TtsFormat] 各值的注释;两家走 WebSocket(OpenAI Realtime、讯飞),其余都是
/// 一次 HTTP 请求拿回整段音频。出来的音频交给原生 AVAudioPlayer 放,所以只出它认得
/// 的格式:mp3 / wav / aac / flac。只给裸 PCM 的(Realtime、老的 Gemini TTS)这里补上
/// WAV 头。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpDate, SocketException, WebSocket;
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../../../l10n/l10n.dart';
import '../llm/http_provider.dart' show extractJsonError;
import 'tts_config.dart';

/// 合成出来的一段音频。[type] 是容器格式(`mp3`、`wav`……),给播放器做提示。
class TtsAudio {
  const TtsAudio(this.bytes, this.type);

  final Uint8List bytes;
  final String type;
}

/// 合成或拉音色失败。[message] 直接给用户看:优先用接口自己的报错原文。
/// [retryable]:超时、限流、服务端 5xx、连接断了这类再试一次多半就好的。
class TtsException implements Exception {
  const TtsException(this.message, {this.retryable = false});

  final String message;
  final bool retryable;

  @override
  String toString() => message;
}

/// 音色列表里的一项。[note] 是补充说明(语言、性别、风格)。
class TtsVoice {
  const TtsVoice(this.id, this.name, {this.note = ''});

  final String id;
  final String name;
  final String note;
}

/// 一次 HTTP 合成最多等多久。Gemini、gpt-audio 这类整段生成完才回,长一点的段要几十秒。
const _timeout = Duration(seconds: 90);
const _connectTimeout = Duration(seconds: 15);

/// WebSocket 那几家边合成边回:隔这么久一条都没来算卡住;总时长另有上限。
const _wsIdle = Duration(seconds: 30);
const _wsTimeout = Duration(seconds: 180);

/// 让 Realtime / gpt-audio 这类「会说话的对话模型」只照念、不接话。
const _verbatimPrompt =
    'You are a text-to-speech voice. Read the user message aloud exactly as '
    'written, word for word, in its original language. Do not answer it, '
    'translate it, comment on it, or add or omit anything.';

/// 合成一段。[client] 由调用方管(停播时关掉就能掐断请求);[cancel] 完成时
/// 掐断 WebSocket 那两家。
Future<TtsAudio> synthesize(
  TtsService s,
  String text, {
  required http.Client client,
  Future<void>? cancel,
}) async {
  try {
    final audio = await switch (s.format) {
      TtsFormat.openai => _openai(s, text, client, cancel),
      TtsFormat.azure => _azure(s, text, client),
      TtsFormat.gemini => _gemini(s, text, client),
      TtsFormat.googleCloud => _googleCloud(s, text, client),
      TtsFormat.elevenlabs => _elevenlabs(s, text, client),
      TtsFormat.fish => _fish(s, text, client),
      TtsFormat.minimax => _minimax(s, text, client),
      TtsFormat.volcengine => _volcengine(s, text, client),
      TtsFormat.dashscope => _dashscope(s, text, client),
      TtsFormat.xunfei => _xunfei(s, text, cancel),
      TtsFormat.tencent => _tencent(s, text, client),
      // 系统语音由原生直接念,不经这里
      TtsFormat.system => throw StateError('system voice has no synthesis'),
    };
    if (audio.bytes.isEmpty) throw TtsException(l10nNow.ttsErrNoAudio);
    return audio;
  } on TimeoutException {
    throw TtsException(l10nNow.ttsErrTimeout, retryable: true);
  }
}

// ───────────────────────── 公共 ─────────────────────────

/// 拼地址:base 末尾已经带了 path 的版本段(`/v1`)就不重复。
Uri _join(String base, String path) {
  final b = base.replaceAll(RegExp(r'/+$'), '');
  final p = path.startsWith('/') ? path : '/$path';
  final firstSeg = RegExp(r'^/[^/]+').stringMatch(p);
  if (firstSeg != null && b.endsWith(firstSeg) && p != firstSeg) {
    return Uri.parse('$b${p.substring(firstSeg.length)}');
  }
  return Uri.parse('$b$p');
}

Map<String, String> _bearer(TtsService s) => {
  'Authorization': 'Bearer ${s.apiKey.trim()}',
  'Content-Type': 'application/json',
};

Future<http.Response> _post(
  http.Client c,
  Uri uri,
  Map<String, String> headers,
  Object body,
) => c
    .post(
      uri,
      headers: headers,
      body: body is String || body is List<int> ? body : jsonEncode(body),
    )
    .timeout(_timeout);

Future<http.Response> _get(
  http.Client c,
  Uri uri,
  Map<String, String> headers,
) => c.get(uri, headers: headers).timeout(_timeout);

bool _ok(http.Response r) => r.statusCode >= 200 && r.statusCode < 300;

bool _isJson(http.Response r) =>
    (r.headers['content-type'] ?? '').toLowerCase().contains('json');

Object? _json(http.Response r) {
  try {
    return jsonDecode(utf8.decode(r.bodyBytes, allowMalformed: true));
  } catch (_) {
    return null;
  }
}

/// 各家报错对象 → 一句话。认不出的给状态码 + 开头一截原文。
String _errorText(http.Response r) {
  final j = _json(r);
  final msg = _errorOf(j);
  if (msg != null && msg.isNotEmpty) return 'HTTP ${r.statusCode}: $msg';
  final raw = utf8.decode(r.bodyBytes, allowMalformed: true).trim();
  final cut = raw.length > 200 ? '${raw.substring(0, 200)}…' : raw;
  return cut.isEmpty ? 'HTTP ${r.statusCode}' : 'HTTP ${r.statusCode}: $cut';
}

String? _errorOf(Object? j) {
  if (j is! Map) return null;
  if (extractJsonError(j) case final e?) return e;
  // MiniMax
  if (j['base_resp'] case {'status_code': final num c, 'status_msg': final m}
      when c != 0) {
    return '$m ($c)';
  }
  // 腾讯云
  if (j['Response'] case {'Error': {'Message': final m}}) return '$m';
  // ElevenLabs / FastAPI
  if (j['detail'] case final d?) {
    if (d is Map) return '${d['message'] ?? d['status'] ?? jsonEncode(d)}';
    if (d is List && d.isNotEmpty && d.first is Map) {
      return '${(d.first as Map)['msg'] ?? jsonEncode(d.first)}';
    }
    return '$d';
  }
  for (final k in ['message', 'msg', 'status_msg', 'header_text']) {
    final v = j[k];
    if (v is String && v.trim().isNotEmpty) return v.trim();
  }
  return null;
}

Never _fail(http.Response r) => throw TtsException(
  _errorText(r),
  retryable: r.statusCode == 408 || r.statusCode == 429 || r.statusCode >= 500,
);

/// 直接回音频字节的那几家:2xx 且不是 JSON 才算拿到音频。
TtsAudio _audioBody(http.Response r, String type) {
  if (!_ok(r) || _isJson(r)) _fail(r);
  return TtsAudio(r.bodyBytes, _sniff(r.bodyBytes) ?? type);
}

Map<String, dynamic> _jsonBody(http.Response r) {
  final j = _json(r);
  if (!_ok(r) || j is! Map<String, dynamic>) _fail(r);
  // 有的网关出错也回 200,错误放在 error 里
  if (extractJsonError(j) case final e?) throw TtsException(e);
  return j;
}

/// 看开头几个字节认格式;认不出返回 null。
String? _sniff(Uint8List b) {
  if (b.length < 4) return null;
  if (b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46) {
    return 'wav';
  }
  if (b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33) return 'mp3';
  if (b[0] == 0x66 && b[1] == 0x4C && b[2] == 0x61 && b[3] == 0x43) {
    return 'flac';
  }
  if (b[0] == 0xFF && (b[1] & 0xF6) == 0xF0) return 'aac'; // ADTS
  if (b[0] == 0xFF && (b[1] & 0xE0) == 0xE0) return 'mp3';
  return null;
}

/// 16 位小端 PCM → WAV(补 44 字节的头)。
Uint8List wavFromPcm16(List<int> pcm, {int rate = 24000, int channels = 1}) {
  final out = BytesBuilder(copy: false);
  final h = ByteData(44);
  void str(int o, String s) {
    for (var i = 0; i < s.length; i++) {
      h.setUint8(o + i, s.codeUnitAt(i));
    }
  }

  str(0, 'RIFF');
  h.setUint32(4, 36 + pcm.length, Endian.little);
  str(8, 'WAVE');
  str(12, 'fmt ');
  h.setUint32(16, 16, Endian.little);
  h.setUint16(20, 1, Endian.little);
  h.setUint16(22, channels, Endian.little);
  h.setUint32(24, rate, Endian.little);
  h.setUint32(28, rate * channels * 2, Endian.little);
  h.setUint16(32, channels * 2, Endian.little);
  h.setUint16(34, 16, Endian.little);
  str(36, 'data');
  h.setUint32(40, pcm.length, Endian.little);
  out.add(h.buffer.asUint8List());
  out.add(pcm);
  return out.takeBytes();
}

/// 有 RIFF 头的原样用;裸 PCM(按 mime 里的 rate)补头。
TtsAudio _wavOrPcm(Uint8List b, {String mime = ''}) {
  final known = _sniff(b);
  if (known != null) return TtsAudio(b, known);
  final rate =
      int.tryParse(RegExp(r'rate=(\d+)').firstMatch(mime)?[1] ?? '') ?? 24000;
  return TtsAudio(wavFromPcm16(b, rate: rate), 'wav');
}

Uint8List _b64(String s) => base64.decode(base64.normalize(s.trim()));

String _uuid() {
  final r = Random.secure();
  final b = List<int>.generate(16, (_) => r.nextInt(256));
  b[6] = (b[6] & 0x0F) | 0x40;
  b[8] = (b[8] & 0x3F) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
      '${h.substring(16, 20)}-${h.substring(20)}';
}

bool _hasCjk(String s) => RegExp(r'[\u3040-\u30FF\u3400-\u9FFF]').hasMatch(s);

String _xml(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');

/// 音色名开头的语言段:`zh-CN-XiaoxiaoNeural` → `zh-CN`、`cmn-CN-Chirp3-HD-Aoede` → `cmn-CN`。
String _langOfVoice(String voice, {String fallback = 'zh-CN'}) {
  final m = RegExp(r'^([a-z]{2,3}-[A-Za-z]{2,4})-').firstMatch(voice.trim());
  return m?[1] ?? fallback;
}

/// 在 JSON 里找第一段音频:`{type: audio, data}` 或 `{mimeType: audio/…, data}`。
({String data, String mime})? _findAudio(Object? j) {
  if (j is Map) {
    final mime = '${j['mime_type'] ?? j['mimeType'] ?? ''}';
    final data = j['data'];
    if (data is String &&
        data.isNotEmpty &&
        (j['type'] == 'audio' || mime.startsWith('audio'))) {
      return (data: data, mime: mime);
    }
    for (final v in j.values) {
      if (_findAudio(v) case final a?) return a;
    }
  } else if (j is List) {
    for (final v in j) {
      if (_findAudio(v) case final a?) return a;
    }
  }
  return null;
}

/// 收一条 WebSocket 直到 [onMessage] 返回 true(收完)。出错、超时、被掐断都抛。
Future<void> _wsRun(
  WebSocket ws, {
  required bool Function(Object? msg) onMessage,
  Future<void>? cancel,
}) {
  final done = Completer<void>();
  Timer? idle;
  void arm() {
    idle?.cancel();
    idle = Timer(_wsIdle, () {
      if (done.isCompleted) return;
      done.completeError(TtsException(l10nNow.ttsErrTimeout, retryable: true));
    });
  }

  arm();
  late final StreamSubscription<dynamic> sub;
  sub = ws.listen(
    (raw) {
      if (done.isCompleted) return;
      arm();
      try {
        final msg = raw is String ? jsonDecode(raw) : null;
        if (onMessage(msg)) done.complete();
      } catch (e, st) {
        done.completeError(e, st);
      }
    },
    onError: (Object e, StackTrace st) {
      if (!done.isCompleted) {
        done.completeError(TtsException('$e', retryable: true), st);
      }
    },
    onDone: () {
      if (done.isCompleted) return;
      final why = ws.closeReason;
      done.completeError(
        TtsException(
          why != null && why.isNotEmpty
              ? why
              : 'WebSocket closed (${ws.closeCode ?? '-'})',
          // 没说原因就断了:多半是网络或服务端抖了一下
          retryable: why == null || why.isEmpty,
        ),
      );
    },
    cancelOnError: true,
  );
  unawaited(
    cancel?.then((_) {
      if (!done.isCompleted) done.completeError(const TtsException('cancel'));
    }),
  );
  return done.future.timeout(_wsTimeout).whenComplete(() {
    idle?.cancel();
    unawaited(sub.cancel());
    unawaited(ws.close().catchError((_) {}));
  });
}

Future<WebSocket> _wsConnect(String url, {Map<String, String>? headers}) async {
  final connecting = WebSocket.connect(url, headers: headers);
  try {
    return await connecting.timeout(_connectTimeout);
  } on TimeoutException {
    // 不等了,但握手可能稍后才成:连上就关,别挂着
    unawaited(connecting.then((ws) => ws.close(), onError: (_) {}));
    rethrow;
  } on Exception catch (e) {
    // 握手被拒(401、地址不对)时的报错里带整条 URL,讯飞那条有签名:去掉查询串
    throw TtsException(
      '$e'.replaceAll(RegExp(r'\?[^\s\x27"]*'), ''),
      // 连不上(断网、DNS)再试一次;握手被拒(Key 不对)试了也白试
      retryable: e is SocketException,
    );
  }
}

// ───────────────────────── OpenAI 兼容 ─────────────────────────

bool _azureOpenAiHost(String base) {
  final h = Uri.tryParse(base)?.host.toLowerCase() ?? '';
  return h.endsWith('.openai.azure.com') ||
      h.endsWith('.cognitiveservices.azure.com') ||
      h.endsWith('.services.ai.azure.com');
}

Map<String, String> _openaiHeaders(TtsService s) => {
  ..._bearer(s),
  if (_azureOpenAiHost(s.effectiveBase)) 'api-key': s.apiKey.trim(),
};

Future<TtsAudio> _openai(
  TtsService s,
  String text,
  http.Client c,
  Future<void>? cancel,
) {
  final model = s.model.trim();
  if (model.startsWith('gpt-realtime')) {
    return _openaiRealtime(s, text, cancel);
  }
  if (model.contains('audio') && !model.contains('tts')) {
    return _openaiChatAudio(s, text, c);
  }
  return _openaiSpeech(s, text, c);
}

Future<TtsAudio> _openaiSpeech(TtsService s, String text, http.Client c) async {
  final model = s.model.trim();
  final r = await _post(
    c,
    _join(s.effectiveBase, '/audio/speech'),
    _openaiHeaders(s),
    {
      'model': model,
      'input': text,
      'voice': s.voice.trim(),
      'response_format': s.audioFormat,
      // tts-1 系列不认 instructions,带上会 400
      if (s.style.trim().isNotEmpty && !model.startsWith('tts-1'))
        'instructions': s.style.trim(),
    },
  );
  return _audioBody(r, s.audioFormat);
}

String _verbatim(TtsService s) => s.style.trim().isEmpty
    ? _verbatimPrompt
    : '$_verbatimPrompt\nSpeaking style: ${s.style.trim()}';

Future<TtsAudio> _openaiChatAudio(
  TtsService s,
  String text,
  http.Client c,
) async {
  final r = await _post(
    c,
    _join(s.effectiveBase, '/chat/completions'),
    _openaiHeaders(s),
    {
      'model': s.model.trim(),
      'modalities': ['text', 'audio'],
      'audio': {'voice': s.voice.trim(), 'format': 'mp3'},
      'messages': [
        {'role': 'system', 'content': _verbatim(s)},
        {'role': 'user', 'content': text},
      ],
    },
  );
  final j = _jsonBody(r);
  final data = switch (j) {
    {'choices': [{'message': {'audio': {'data': final String d}}}, ...]} => d,
    _ => '',
  };
  if (data.isEmpty) throw TtsException(l10nNow.ttsErrNoAudio);
  final bytes = _b64(data);
  return TtsAudio(bytes, _sniff(bytes) ?? 'mp3');
}

/// Realtime:建会话 → 塞一条用户消息 → 要一次只出音频的回复,收齐 PCM。
Future<TtsAudio> _openaiRealtime(
  TtsService s,
  String text,
  Future<void>? cancel,
) async {
  final wsBase = s.effectiveBase.replaceFirst(RegExp(r'^http'), 'ws');
  final url =
      '${_join(wsBase, '/realtime')}?model=${Uri.encodeQueryComponent(s.model.trim())}';
  final ws = await _wsConnect(
    url,
    headers: {'Authorization': 'Bearer ${s.apiKey.trim()}'},
  );
  final pcm = BytesBuilder(copy: false);
  void send(Map<String, dynamic> m) => ws.add(jsonEncode(m));
  send({
    'type': 'session.update',
    'session': {
      'type': 'realtime',
      'output_modalities': ['audio'],
      'instructions': _verbatim(s),
      'audio': {
        'output': {
          'format': {'type': 'audio/pcm', 'rate': 24000},
          'voice': s.voice.trim(),
        },
      },
    },
  });
  send({
    'type': 'conversation.item.create',
    'item': {
      'type': 'message',
      'role': 'user',
      'content': [
        {'type': 'input_text', 'text': text},
      ],
    },
  });
  send({'type': 'response.create'});
  await _wsRun(
    ws,
    cancel: cancel,
    onMessage: (m) {
      if (m is! Map) return false;
      switch (m['type']) {
        case 'response.output_audio.delta' || 'response.audio.delta':
          if (m['delta'] case final String d when d.isNotEmpty) {
            pcm.add(_b64(d));
          }
          return false;
        case 'error':
          throw TtsException(_errorOf(m) ?? jsonEncode(m));
        case 'response.done':
          final resp = m['response'];
          if (resp is Map && resp['status'] == 'failed') {
            final err = (resp['status_details'] as Map?)?['error'];
            throw TtsException(
              err is Map ? '${err['message'] ?? jsonEncode(err)}' : 'failed',
            );
          }
          return true;
      }
      return false;
    },
  );
  return TtsAudio(wavFromPcm16(pcm.takeBytes()), 'wav');
}

// ───────────────────────── Azure ─────────────────────────

/// 区域码拼地址;填的是整条地址(中国区 `….azure.cn`、自建容器)就照用。
String _azureBase(TtsService s) {
  final r = s.region.trim().replaceAll(RegExp(r'/+$'), '');
  if (r.contains('://')) return r;
  if (r.contains('.')) return 'https://$r';
  return 'https://$r.tts.speech.microsoft.com';
}

Future<TtsAudio> _azure(TtsService s, String text, http.Client c) async {
  final voice = s.voice.trim();
  final lang = _langOfVoice(voice);
  final ssml =
      "<speak version='1.0' xml:lang='$lang'>"
      "<voice name='${_xml(voice)}'>${_xml(text)}</voice></speak>";
  final r = await _post(c, Uri.parse('${_azureBase(s)}/cognitiveservices/v1'), {
    'Ocp-Apim-Subscription-Key': s.apiKey.trim(),
    'Content-Type': 'application/ssml+xml',
    'X-Microsoft-OutputFormat': 'audio-24khz-48kbitrate-mono-mp3',
    'User-Agent': 'Plana',
  }, utf8.encode(ssml));
  return _audioBody(r, 'mp3');
}

// ───────────────────────── Gemini ─────────────────────────

Future<TtsAudio> _gemini(TtsService s, String text, http.Client c) async {
  final headers = {
    'x-goog-api-key': s.apiKey.trim(),
    'Content-Type': 'application/json',
  };
  final style = s.style.trim();
  final r = await _post(c, _join(s.effectiveBase, '/interactions'), headers, {
    'model': s.model.trim(),
    'input': [
      {
        'type': 'user_input',
        'content': [
          {
            'type': 'text',
            'text': text,
            if (style.isNotEmpty)
              'annotations': [
                {'type': 'speech_metadata', 'style': style},
              ],
          },
        ],
      },
    ],
    'response_format': {'type': 'audio'},
    'generation_config': {
      'speech_config': [
        {'voice': s.voice.trim()},
      ],
    },
    'store': false,
  });
  // 中转、旧网关只认 generateContent:回落一次
  if (r.statusCode == 404) return _geminiGenerate(s, text, c, headers);
  final a = _findAudio(_jsonBody(r));
  if (a == null) throw TtsException(l10nNow.ttsErrNoAudio);
  return _wavOrPcm(_b64(a.data), mime: a.mime);
}

Future<TtsAudio> _geminiGenerate(
  TtsService s,
  String text,
  http.Client c,
  Map<String, String> headers,
) async {
  final style = s.style.trim();
  final model = s.model.trim().replaceFirst(RegExp(r'^models/'), '');
  final r = await _post(
    c,
    _join(s.effectiveBase, '/models/$model:generateContent'),
    headers,
    {
      'contents': [
        {
          'role': 'user',
          'parts': [
            {'text': style.isEmpty ? text : '$style:\n$text'},
          ],
        },
      ],
      'generationConfig': {
        'responseModalities': ['AUDIO'],
        'speechConfig': {
          'voiceConfig': {
            'prebuiltVoiceConfig': {'voiceName': s.voice.trim()},
          },
        },
      },
    },
  );
  final a = _findAudio(_jsonBody(r));
  if (a == null) throw TtsException(l10nNow.ttsErrNoAudio);
  return _wavOrPcm(_b64(a.data), mime: a.mime);
}

// ───────────────────────── Google Cloud ─────────────────────────

Future<TtsAudio> _googleCloud(TtsService s, String text, http.Client c) async {
  final voice = s.voice.trim();
  final r = await _post(
    c,
    _join(s.effectiveBase, '/text:synthesize'),
    {'X-Goog-Api-Key': s.apiKey.trim(), 'Content-Type': 'application/json'},
    {
      'input': {'text': text},
      'voice': {'languageCode': _langOfVoice(voice), 'name': voice},
      'audioConfig': {'audioEncoding': 'MP3'},
    },
  );
  final data = '${_jsonBody(r)['audioContent'] ?? ''}';
  if (data.isEmpty) throw TtsException(l10nNow.ttsErrNoAudio);
  return TtsAudio(_b64(data), 'mp3');
}

// ───────────────────────── ElevenLabs ─────────────────────────

Future<TtsAudio> _elevenlabs(TtsService s, String text, http.Client c) async {
  final uri = _join(
    s.effectiveBase,
    '/text-to-speech/${Uri.encodeComponent(s.voice.trim())}',
  ).replace(queryParameters: {'output_format': 'mp3_44100_128'});
  final r = await _post(
    c,
    uri,
    {'xi-api-key': s.apiKey.trim(), 'Content-Type': 'application/json'},
    {'text': text, 'model_id': s.model.trim()},
  );
  return _audioBody(r, 'mp3');
}

// ───────────────────────── Fish Audio ─────────────────────────

Future<TtsAudio> _fish(TtsService s, String text, http.Client c) async {
  final r = await _post(
    c,
    _join(s.effectiveBase, '/v1/tts'),
    {..._bearer(s), 'model': s.model.trim()},
    {'text': text, 'reference_id': s.voice.trim(), 'format': 'mp3'},
  );
  return _audioBody(r, 'mp3');
}

// ───────────────────────── MiniMax ─────────────────────────

Future<TtsAudio> _minimax(TtsService s, String text, http.Client c) async {
  final r = await _post(c, _join(s.effectiveBase, '/v1/t2a_v2'), _bearer(s), {
    'model': s.model.trim(),
    'text': text,
    'stream': false,
    'voice_setting': {
      'voice_id': s.voice.trim(),
      'speed': 1,
      'vol': 1,
      'pitch': 0,
    },
    'audio_setting': {
      'sample_rate': 32000,
      'bitrate': 128000,
      'format': 'mp3',
      'channel': 1,
    },
    'output_format': 'hex',
  });
  final j = _json(r);
  if (!_ok(r) || j is! Map) _fail(r);
  if (j['base_resp'] case {'status_code': final num code} when code != 0) {
    throw TtsException(_errorOf(j) ?? 'MiniMax $code');
  }
  final hex = switch (j['data']) {
    {'audio': final String a} => a,
    _ => '',
  };
  if (hex.isEmpty) throw TtsException(l10nNow.ttsErrNoAudio);
  return TtsAudio(_hex(hex), 'mp3');
}

Uint8List _hex(String s) {
  final out = Uint8List(s.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(s.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

// ───────────────────────── 豆包语音(火山引擎) ─────────────────────────

Future<TtsAudio> _volcengine(TtsService s, String text, http.Client c) async {
  final appId = s.appId.trim();
  final model = s.model.trim();
  final style = s.style.trim();
  final r = await _post(
    c,
    _join(s.effectiveBase, '/api/v3/tts/unidirectional'),
    {
      // 新控制台一个 API Key;旧控制台 App ID + Access Token
      if (appId.isEmpty)
        'X-Api-Key': s.apiKey.trim()
      else ...{
        'X-Api-App-Id': appId,
        'X-Api-Access-Key': s.apiKey.trim(),
      },
      'X-Api-Resource-Id': model,
      'X-Api-Request-Id': _uuid(),
      'Content-Type': 'application/json',
    },
    {
      'user': {'uid': 'plana'},
      'req_params': {
        'text': text,
        'speaker': s.voice.trim(),
        'audio_params': {'format': 'mp3', 'sample_rate': 24000},
        // 语气提示只有 2.0 认
        if (style.isNotEmpty && model.contains('2.0'))
          'additions': jsonEncode({
            'context_texts': [style],
          }),
      },
    },
  );
  if (!_ok(r)) _fail(r);
  return TtsAudio(volcengineAudio(r.bodyBytes), 'mp3');
}

/// 豆包的响应是一串首尾相接的 JSON(不一定有换行):`{"code":0,"data":"<b64>"}`……
/// 最后一块 `code` 是 20000000。拼起所有 data;中途有别的 code 就报错。
Uint8List volcengineAudio(List<int> body) {
  final s = utf8.decode(body, allowMalformed: true);
  final out = BytesBuilder(copy: false);
  for (final chunk in splitJsonObjects(s)) {
    final Object? j;
    try {
      j = jsonDecode(chunk);
    } catch (_) {
      continue;
    }
    if (j is! Map) continue;
    final code = j['code'];
    if (code is num && code != 0 && code != 20000000) {
      throw TtsException('${j['message'] ?? 'error'} ($code)');
    }
    if (j['data'] case final String d when d.isNotEmpty) out.add(_b64(d));
  }
  return out.takeBytes();
}

/// 把首尾相接的若干 JSON 对象切开(括号配对,跳过字符串里的括号)。
List<String> splitJsonObjects(String s) {
  final out = <String>[];
  var depth = 0;
  var start = -1;
  var inStr = false;
  var esc = false;
  for (var i = 0; i < s.length; i++) {
    final ch = s.codeUnitAt(i);
    if (inStr) {
      if (esc) {
        esc = false;
      } else if (ch == 0x5C) {
        esc = true;
      } else if (ch == 0x22) {
        inStr = false;
      }
      continue;
    }
    if (ch == 0x22) {
      inStr = true;
    } else if (ch == 0x7B) {
      if (depth == 0) start = i;
      depth++;
    } else if (ch == 0x7D && depth > 0) {
      depth--;
      if (depth == 0 && start >= 0) {
        out.add(s.substring(start, i + 1));
        start = -1;
      }
    }
  }
  return out;
}

// ───────────────────────── 阿里云百炼 ─────────────────────────

Future<TtsAudio> _dashscope(TtsService s, String text, http.Client c) async {
  final model = s.model.trim();
  final cosy = model.startsWith('cosyvoice');
  final r = await _post(
    c,
    _join(
      s.effectiveBase,
      cosy
          ? '/services/audio/tts/SpeechSynthesizer'
          : '/services/aigc/multimodal-generation/generation',
    ),
    _bearer(s),
    {
      'model': model,
      'input': {
        'text': text,
        'voice': s.voice.trim(),
        if (cosy) ...{'format': 'mp3', 'sample_rate': 24000},
      },
    },
  );
  final j = _jsonBody(r);
  if (j['code'] case final String code when code.isNotEmpty) {
    throw TtsException('${j['message'] ?? code}');
  }
  final audio = switch (j['output']) {
    {'audio': final Map a} => a,
    _ => const {},
  };
  final data = '${audio['data'] ?? ''}';
  if (data.isNotEmpty) {
    final b = _b64(data);
    return cosy ? TtsAudio(b, _sniff(b) ?? 'mp3') : _wavOrPcm(b);
  }
  // 千问 TTS 默认给一个 24 小时有效的下载地址
  final url = '${audio['url'] ?? ''}';
  if (url.isEmpty) throw TtsException(l10nNow.ttsErrNoAudio);
  final dl = await _get(c, Uri.parse(url), const {});
  if (!_ok(dl)) _fail(dl);
  return TtsAudio(dl.bodyBytes, _sniff(dl.bodyBytes) ?? (cosy ? 'mp3' : 'wav'));
}

// ───────────────────────── 讯飞 ─────────────────────────

/// 讯飞的鉴权:对 `host / date / request-line` 做 HMAC-SHA256,拼进 URL 查询串。
Uri xunfeiUrl(TtsService s, {DateTime? now}) {
  final base = Uri.parse(s.effectiveBase);
  final date = HttpDate.format((now ?? DateTime.now()).toUtc());
  final path = base.path.isEmpty ? '/' : base.path;
  final origin = 'host: ${base.host}\ndate: $date\nGET $path HTTP/1.1';
  final sig = base64.encode(
    Hmac(
      sha256,
      utf8.encode(s.secret.trim()),
    ).convert(utf8.encode(origin)).bytes,
  );
  final auth =
      'api_key="${s.apiKey.trim()}", algorithm="hmac-sha256", '
      'headers="host date request-line", signature="$sig"';
  return base.replace(
    queryParameters: {
      'authorization': base64.encode(utf8.encode(auth)),
      'date': date,
      'host': base.host,
    },
  );
}

Future<TtsAudio> _xunfei(
  TtsService s,
  String text,
  Future<void>? cancel,
) async {
  final ws = await _wsConnect(xunfeiUrl(s).toString());
  final out = BytesBuilder(copy: false);
  ws.add(
    jsonEncode({
      'common': {'app_id': s.appId.trim()},
      'business': {
        'aue': 'lame',
        'sfl': 1,
        'auf': 'audio/L16;rate=16000',
        'vcn': s.voice.trim(),
        'speed': 50,
        'volume': 50,
        'pitch': 50,
        'tte': 'UTF8',
      },
      'data': {'status': 2, 'text': base64.encode(utf8.encode(text))},
    }),
  );
  await _wsRun(
    ws,
    cancel: cancel,
    onMessage: (m) {
      if (m is! Map) return false;
      final code = m['code'];
      if (code is num && code != 0) {
        throw TtsException('${m['message'] ?? 'error'} ($code)');
      }
      final data = m['data'];
      if (data is! Map) return false;
      if (data['audio'] case final String a when a.isNotEmpty) out.add(_b64(a));
      return data['status'] == 2;
    },
  );
  return TtsAudio(out.takeBytes(), 'mp3');
}

// ───────────────────────── 腾讯云 ─────────────────────────

String _sha256Hex(List<int> b) => sha256.convert(b).toString();

List<int> _hmac(List<int> key, String msg) =>
    Hmac(sha256, key).convert(utf8.encode(msg)).bytes;

/// TC3-HMAC-SHA256 签名后的请求头。[payload] 必须和发出去的字节一模一样。
Map<String, String> tencentHeaders(
  TtsService s,
  List<int> payload, {
  DateTime? now,
}) {
  const host = 'tts.tencentcloudapi.com';
  const service = 'tts';
  const ct = 'application/json; charset=utf-8';
  final t = (now ?? DateTime.now()).toUtc();
  final ts = t.millisecondsSinceEpoch ~/ 1000;
  final date =
      '${t.year.toString().padLeft(4, '0')}-'
      '${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
  final canonical =
      'POST\n/\n\ncontent-type:$ct\nhost:$host\n\n'
      'content-type;host\n${_sha256Hex(payload)}';
  final scope = '$date/$service/tc3_request';
  final toSign =
      'TC3-HMAC-SHA256\n$ts\n$scope\n${_sha256Hex(utf8.encode(canonical))}';
  final kDate = _hmac(utf8.encode('TC3${s.apiKey.trim()}'), date);
  final kService = _hmac(kDate, service);
  final kSigning = _hmac(kService, 'tc3_request');
  final sig = Hmac(sha256, kSigning).convert(utf8.encode(toSign)).toString();
  return {
    'Authorization':
        'TC3-HMAC-SHA256 Credential=${s.appId.trim()}/$scope, '
        'SignedHeaders=content-type;host, Signature=$sig',
    'Content-Type': ct,
    'Host': host,
    'X-TC-Action': 'TextToVoice',
    'X-TC-Version': '2019-08-23',
    'X-TC-Timestamp': '$ts',
    if (s.region.trim().isNotEmpty) 'X-TC-Region': s.region.trim(),
  };
}

Future<TtsAudio> _tencent(TtsService s, String text, http.Client c) async {
  final voice = int.tryParse(s.voice.trim());
  if (voice == null) throw TtsException(l10nNow.ttsErrTencentVoice);
  final payload = utf8.encode(
    jsonEncode({
      'Text': text,
      'SessionId': _uuid(),
      'VoiceType': voice,
      'Codec': 'mp3',
      'SampleRate': 16000,
      'ModelType': 1,
      'PrimaryLanguage': _hasCjk(text) ? 1 : 2,
    }),
  );
  final r = await _post(
    c,
    Uri.parse('https://tts.tencentcloudapi.com/'),
    tencentHeaders(s, payload),
    payload,
  );
  final j = _json(r);
  if (!_ok(r) || j is! Map) _fail(r);
  final resp = j['Response'];
  if (resp is! Map) _fail(r);
  if (resp['Error'] case {'Message': final m, 'Code': final code}) {
    throw TtsException('$m ($code)');
  }
  final data = '${resp['Audio'] ?? ''}';
  if (data.isEmpty) throw TtsException(l10nNow.ttsErrNoAudio);
  return TtsAudio(_b64(data), 'mp3');
}

// ───────────────────────── 音色列表 ─────────────────────────

/// 这条服务能挑的音色。有接口的现拉(Azure、Google Cloud、ElevenLabs、MiniMax、
/// Fish Audio),没有的给一份常用的内置表;[query] 只有 Fish Audio 拿去搜(声音库太大)。
/// 系统语音的在原生那边,不经这里。
Future<List<TtsVoice>> listVoices(
  TtsService s, {
  required http.Client client,
  String query = '',
}) async {
  try {
    return switch (s.format) {
      TtsFormat.openai => _openaiVoices(s),
      TtsFormat.gemini => _geminiVoices,
      TtsFormat.volcengine => _volcVoices,
      TtsFormat.dashscope =>
        s.model.trim().startsWith('cosyvoice') ? _cosyVoices : _qwenVoices,
      TtsFormat.xunfei => _xunfeiVoices,
      TtsFormat.tencent => _tencentVoices,
      TtsFormat.azure => await _azureVoices(s, client),
      TtsFormat.googleCloud => await _googleVoices(s, client),
      TtsFormat.elevenlabs => await _elevenVoices(s, client),
      TtsFormat.minimax => await _minimaxVoices(s, client),
      TtsFormat.fish => await _fishVoices(s, client, query),
      TtsFormat.system => const [],
    };
  } on TimeoutException {
    throw TtsException(l10nNow.ttsErrTimeout);
  }
}

List<TtsVoice> _openaiVoices(TtsService s) {
  final host = Uri.tryParse(s.effectiveBase)?.host ?? '';
  final model = s.model.trim();
  if (host.contains('siliconflow')) {
    const names = [
      'alex',
      'anna',
      'bella',
      'benjamin',
      'charles',
      'claire',
      'david',
      'diana',
    ];
    final m = model.isEmpty ? 'FunAudioLLM/CosyVoice2-0.5B' : model;
    return [for (final n in names) TtsVoice('$m:$n', n)];
  }
  if (host.contains('bigmodel.cn')) {
    return const [
      TtsVoice('tongtong', '彤彤'),
      TtsVoice('chuichui', '锤锤'),
      TtsVoice('xiaochen', '小陈'),
      TtsVoice('jam', 'jam'),
      TtsVoice('kazi', 'kazi'),
      TtsVoice('douji', 'douji'),
      TtsVoice('luodo', 'luodo'),
    ];
  }
  // Realtime / gpt-audio 没有 fable、onyx、nova;tts-1 没有后来加的几个
  const legacy = ['fable', 'onyx', 'nova'];
  const newer = ['ballad', 'verse', 'marin', 'cedar'];
  const all = [
    'marin',
    'cedar',
    'alloy',
    'ash',
    'ballad',
    'coral',
    'echo',
    'fable',
    'nova',
    'onyx',
    'sage',
    'shimmer',
    'verse',
  ];
  final chatty =
      model.startsWith('gpt-realtime') ||
      (model.contains('audio') && !model.contains('tts'));
  return [
    for (final v in all)
      if (!(chatty && legacy.contains(v)) &&
          !(model.startsWith('tts-1') && newer.contains(v)))
        TtsVoice(v, v),
  ];
}

const _geminiVoices = [
  TtsVoice('Kore', 'Kore', note: 'Firm'),
  TtsVoice('Zephyr', 'Zephyr', note: 'Bright'),
  TtsVoice('Puck', 'Puck', note: 'Upbeat'),
  TtsVoice('Charon', 'Charon', note: 'Informative'),
  TtsVoice('Fenrir', 'Fenrir', note: 'Excitable'),
  TtsVoice('Leda', 'Leda', note: 'Youthful'),
  TtsVoice('Orus', 'Orus', note: 'Firm'),
  TtsVoice('Aoede', 'Aoede', note: 'Breezy'),
  TtsVoice('Callirrhoe', 'Callirrhoe', note: 'Easy-going'),
  TtsVoice('Autonoe', 'Autonoe', note: 'Bright'),
  TtsVoice('Enceladus', 'Enceladus', note: 'Breathy'),
  TtsVoice('Iapetus', 'Iapetus', note: 'Clear'),
  TtsVoice('Umbriel', 'Umbriel', note: 'Easy-going'),
  TtsVoice('Algieba', 'Algieba', note: 'Smooth'),
  TtsVoice('Despina', 'Despina', note: 'Smooth'),
  TtsVoice('Erinome', 'Erinome', note: 'Clear'),
  TtsVoice('Algenib', 'Algenib', note: 'Gravelly'),
  TtsVoice('Rasalgethi', 'Rasalgethi', note: 'Informative'),
  TtsVoice('Laomedeia', 'Laomedeia', note: 'Upbeat'),
  TtsVoice('Achernar', 'Achernar', note: 'Soft'),
  TtsVoice('Alnilam', 'Alnilam', note: 'Firm'),
  TtsVoice('Schedar', 'Schedar', note: 'Even'),
  TtsVoice('Gacrux', 'Gacrux', note: 'Mature'),
  TtsVoice('Pulcherrima', 'Pulcherrima', note: 'Forward'),
  TtsVoice('Achird', 'Achird', note: 'Friendly'),
  TtsVoice('Zubenelgenubi', 'Zubenelgenubi', note: 'Casual'),
  TtsVoice('Vindemiatrix', 'Vindemiatrix', note: 'Gentle'),
  TtsVoice('Sadachbia', 'Sadachbia', note: 'Lively'),
  TtsVoice('Sadaltager', 'Sadaltager', note: 'Knowledgeable'),
  TtsVoice('Sulafat', 'Sulafat', note: 'Warm'),
];

const _volcVoices = [
  TtsVoice('zh_female_vv_uranus_bigtts', 'Vivi 2.0', note: 'seed-tts-2.0'),
  TtsVoice('zh_female_shuangkuaisisi_moon_bigtts', '爽快思思'),
  TtsVoice('zh_female_tianmeixiaoyuan_moon_bigtts', '甜美小源'),
  TtsVoice('zh_female_wanwanxiaohe_moon_bigtts', '湾湾小何'),
  TtsVoice('zh_female_cancan_mars_bigtts', '灿灿'),
  TtsVoice('zh_male_wennuanahu_moon_bigtts', '温暖阿虎'),
  TtsVoice('zh_male_jingqiangkanye_moon_bigtts', '京腔侃爷'),
];

const _qwenVoices = [
  TtsVoice('Cherry', '芊悦'),
  TtsVoice('Serena', '苏瑶'),
  TtsVoice('Chelsie', '千雪'),
  TtsVoice('Ethan', '晨煦'),
  TtsVoice('Jennifer', 'Jennifer'),
  TtsVoice('Ryan', 'Ryan'),
  TtsVoice('Katerina', 'Katerina'),
  TtsVoice('Dylan', 'Dylan', note: '北京话'),
  TtsVoice('Sunny', 'Sunny', note: '四川话'),
  TtsVoice('Rocky', 'Rocky', note: '粤语'),
];

const _cosyVoices = [TtsVoice('longanyang', '龙安洋')];

const _xunfeiVoices = [
  TtsVoice('xiaoyan', '小燕'),
  TtsVoice('aisjiuxu', '许久'),
  TtsVoice('aisxping', '小萍'),
  TtsVoice('aisjinger', '小婧'),
  TtsVoice('aisbabyxu', '许小宝'),
];

const _tencentVoices = [
  TtsVoice('501004', '月华', note: '聊天女声'),
  TtsVoice('501001', '智兰'),
  TtsVoice('501002', '智菊'),
  TtsVoice('501007', '浅草'),
  TtsVoice('502001', '智小柔'),
  TtsVoice('502003', '智小敏'),
  TtsVoice('101016', '智甜'),
  TtsVoice('101001', '智瑜'),
  TtsVoice('501000', '智斌'),
  TtsVoice('501003', '智宇'),
  TtsVoice('501005', '飞镜'),
  TtsVoice('501006', '千嶂'),
  TtsVoice('501008', 'WeJames', note: 'English'),
  TtsVoice('501009', 'WeWinny', note: 'English'),
];

Future<List<TtsVoice>> _azureVoices(TtsService s, http.Client c) async {
  final r = await _get(
    c,
    Uri.parse('${_azureBase(s)}/cognitiveservices/voices/list'),
    {'Ocp-Apim-Subscription-Key': s.apiKey.trim()},
  );
  final j = _json(r);
  if (!_ok(r) || j is! List) _fail(r);
  return [
    for (final v in j)
      if (v is Map && v['ShortName'] is String)
        TtsVoice(
          v['ShortName'] as String,
          '${v['LocalName'] ?? v['DisplayName'] ?? v['ShortName']}',
          note: [
            v['LocaleName'] ?? v['Locale'],
            v['Gender'],
          ].whereType<Object>().join(' · '),
        ),
  ];
}

Future<List<TtsVoice>> _googleVoices(TtsService s, http.Client c) async {
  final r = await _get(c, _join(s.effectiveBase, '/voices'), {
    'X-Goog-Api-Key': s.apiKey.trim(),
  });
  final j = _jsonBody(r);
  return [
    if (j['voices'] case final List l)
      for (final v in l)
        if (v is Map && v['name'] is String)
          TtsVoice(
            v['name'] as String,
            v['name'] as String,
            note: [
              if (v['languageCodes'] case final List codes) codes.join(', '),
              ?v['ssmlGender'],
            ].join(' · '),
          ),
  ];
}

Future<List<TtsVoice>> _elevenVoices(TtsService s, http.Client c) async {
  final r = await _get(c, _join(s.effectiveBase, '/voices'), {
    'xi-api-key': s.apiKey.trim(),
  });
  final j = _jsonBody(r);
  return [
    if (j['voices'] case final List l)
      for (final v in l)
        if (v is Map && v['voice_id'] is String)
          TtsVoice(
            v['voice_id'] as String,
            '${v['name'] ?? v['voice_id']}',
            note: [
              ?v['category'],
              if (v['labels'] case final Map lb) ...[
                ?lb['gender'],
                ?lb['accent'],
              ],
            ].join(' · '),
          ),
  ];
}

Future<List<TtsVoice>> _minimaxVoices(TtsService s, http.Client c) async {
  final r = await _post(
    c,
    _join(s.effectiveBase, '/v1/get_voice'),
    _bearer(s),
    {'voice_type': 'all'},
  );
  final j = _json(r);
  if (!_ok(r) || j is! Map) _fail(r);
  if (j['base_resp'] case {'status_code': final num code} when code != 0) {
    throw TtsException(_errorOf(j) ?? 'MiniMax $code');
  }
  String note(Object? d) => d is List ? d.join(' ') : '${d ?? ''}';
  return [
    for (final k in ['voice_cloning', 'voice_generation', 'system_voice'])
      if (j[k] case final List l)
        for (final v in l)
          if (v is Map && v['voice_id'] is String)
            TtsVoice(
              v['voice_id'] as String,
              '${v['voice_name'] ?? v['voice_id']}',
              note: note(v['description']),
            ),
  ];
}

Future<List<TtsVoice>> _fishVoices(
  TtsService s,
  http.Client c,
  String query,
) async {
  Future<List<TtsVoice>> page(Map<String, String> q) async {
    final r = await _get(
      c,
      _join(
        s.effectiveBase,
        '/model',
      ).replace(queryParameters: {'page_size': '40', 'page_number': '1', ...q}),
      {'Authorization': 'Bearer ${s.apiKey.trim()}'},
    );
    final j = _jsonBody(r);
    return [
      if (j['items'] case final List l)
        for (final v in l)
          if (v is Map && v['_id'] is String)
            TtsVoice(
              v['_id'] as String,
              '${v['title'] ?? v['_id']}',
              note: switch (v['languages']) {
                final List langs => langs.join(', '),
                _ => '',
              },
            ),
    ];
  }

  final q = query.trim();
  if (q.isNotEmpty) return page({'title': q, 'sort_by': 'task_count'});
  // 不搜时:先列自己的(克隆的声音),再列热门
  final mine = await page({'self': 'true'});
  final hot = await page({'sort_by': 'task_count'});
  final seen = {for (final v in mine) v.id};
  return [...mine, ...hot.where((v) => seen.add(v.id))];
}
