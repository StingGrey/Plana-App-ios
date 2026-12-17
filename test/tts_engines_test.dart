import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:plana_app/features/assistant/tts/tts_config.dart';
import 'package:plana_app/features/assistant/tts/tts_engines.dart';

/// 假 MP3:ID3 开头。
final _mp3 = Uint8List.fromList([0x49, 0x44, 0x33, 4, 0, 0, 1, 2, 3]);

http.Response _bytes(List<int> b, {String type = 'audio/mpeg'}) =>
    http.Response.bytes(b, 200, headers: {'content-type': type});

http.Response _json(Object j, {int status = 200}) => http.Response(
  jsonEncode(j),
  status,
  headers: {'content-type': 'application/json'},
);

void main() {
  late List<http.Request> sent;
  MockClient mock(http.Response Function(http.Request r) reply) =>
      MockClient((r) async {
        sent.add(r);
        return reply(r);
      });

  setUp(() => sent = []);

  group('OpenAI 兼容', () {
    test('/audio/speech:风格只在支持的模型上带', () async {
      final c = mock((_) => _bytes(_mp3));
      const s = TtsService(
        id: 'a',
        format: TtsFormat.openai,
        baseUrl: 'https://api.openai.com/v1/',
        apiKey: ' sk-1 ',
        model: 'gpt-4o-mini-tts',
        voice: 'coral',
        style: '温柔',
      );
      final a = await synthesize(s, '你好', client: c);
      expect(a.bytes, _mp3);
      expect(a.type, 'mp3');
      final r = sent.single;
      expect('${r.url}', 'https://api.openai.com/v1/audio/speech');
      expect(r.headers['Authorization'], 'Bearer sk-1');
      expect(jsonDecode(r.body), {
        'model': 'gpt-4o-mini-tts',
        'input': '你好',
        'voice': 'coral',
        'response_format': 'mp3',
        'instructions': '温柔',
      });

      await synthesize(s.copyWith(model: 'tts-1'), '你好', client: c);
      expect(
        (jsonDecode(sent.last.body) as Map).containsKey('instructions'),
        isFalse,
      );
    });

    test('gpt-audio 走对话接口,取 message.audio.data', () async {
      final c = mock(
        (_) => _json({
          'choices': [
            {
              'message': {
                'audio': {'data': base64.encode(_mp3)},
              },
            },
          ],
        }),
      );
      const s = TtsService(
        id: 'a',
        format: TtsFormat.openai,
        apiKey: 'k',
        model: 'gpt-audio-1.5',
        voice: 'marin',
      );
      final a = await synthesize(s, 'hi', client: c);
      expect(a.bytes, _mp3);
      final body = jsonDecode(sent.single.body) as Map;
      expect(
        '${sent.single.url}',
        'https://api.openai.com/v1/chat/completions',
      );
      expect(body['modalities'], ['text', 'audio']);
      expect(body['audio'], {'voice': 'marin', 'format': 'mp3'});
      expect((body['messages'] as List).last, {
        'role': 'user',
        'content': 'hi',
      });
    });

    test('报错取接口原文', () async {
      final c = mock(
        (_) => _json({
          'error': {'message': 'Incorrect API key provided'},
        }, status: 401),
      );
      const s = TtsService(
        id: 'a',
        format: TtsFormat.openai,
        apiKey: 'k',
        model: 'tts-1',
        voice: 'alloy',
      );
      await expectLater(
        synthesize(s, 'hi', client: c),
        throwsA(
          isA<TtsException>().having(
            (e) => e.message,
            'message',
            'HTTP 401: Incorrect API key provided',
          ),
        ),
      );
    });

    test('200 却回了 JSON 不当音频', () async {
      final c = mock((_) => _json({'error': 'quota exceeded'}));
      const s = TtsService(
        id: 'a',
        format: TtsFormat.openai,
        apiKey: 'k',
        model: 'tts-1',
        voice: 'alloy',
      );
      await expectLater(
        synthesize(s, 'hi', client: c),
        throwsA(isA<TtsException>()),
      );
    });
  });

  group('Gemini', () {
    const s = TtsService(
      id: 'g',
      format: TtsFormat.gemini,
      apiKey: 'gk',
      model: 'gemini-3.8-flash-tts',
      voice: 'Kore',
      style: 'cheerfully',
    );

    test('interactions:带 RIFF 的原样用', () async {
      final wav = wavFromPcm16(List.filled(8, 1));
      final c = mock(
        (_) => _json({
          'steps': [
            {
              'type': 'model_output',
              'content': [
                {'type': 'audio', 'data': base64.encode(wav)},
              ],
            },
          ],
        }),
      );
      final a = await synthesize(s, '你好', client: c);
      expect(a.type, 'wav');
      expect(a.bytes, wav);
      final r = sent.single;
      expect(
        '${r.url}',
        'https://generativelanguage.googleapis.com/v1beta/interactions',
      );
      expect(r.headers['x-goog-api-key'], 'gk');
      final body = jsonDecode(r.body) as Map;
      expect(body['model'], 'gemini-3.8-flash-tts');
      expect(body['response_format'], {'type': 'audio'});
      expect(body['generation_config'], {
        'speech_config': [
          {'voice': 'Kore'},
        ],
      });
      final text = ((body['input'] as List).single['content'] as List).single;
      expect(text['text'], '你好');
      expect(text['annotations'], [
        {'type': 'speech_metadata', 'style': 'cheerfully'},
      ]);
    });

    test('404 回落 generateContent,裸 PCM 补 WAV 头', () async {
      final pcm = List<int>.filled(10, 7);
      final c = mock(
        (r) => r.url.path.endsWith('/interactions')
            ? http.Response('not found', 404)
            : _json({
                'candidates': [
                  {
                    'content': {
                      'parts': [
                        {
                          'inlineData': {
                            'mimeType': 'audio/L16;codec=pcm;rate=24000',
                            'data': base64.encode(pcm),
                          },
                        },
                      ],
                    },
                  },
                ],
              }),
      );
      final a = await synthesize(s, '你好', client: c);
      expect(a.type, 'wav');
      expect(a.bytes.length, 44 + pcm.length);
      expect(ascii.decode(a.bytes.sublist(0, 4)), 'RIFF');
      expect(
        sent.last.url.path,
        '/v1beta/models/gemini-3.8-flash-tts:generateContent',
      );
    });
  });

  test('Azure:区域拼地址,SSML 转义,语言取自音色名', () async {
    final c = mock((_) => _bytes(_mp3));
    const s = TtsService(
      id: 'z',
      format: TtsFormat.azure,
      region: 'eastasia',
      apiKey: 'ak',
      voice: 'zh-CN-XiaoxiaoMultilingualNeural',
    );
    await synthesize(s, 'a < b & "c"', client: c);
    final r = sent.single;
    expect(
      '${r.url}',
      'https://eastasia.tts.speech.microsoft.com/cognitiveservices/v1',
    );
    expect(r.headers['Ocp-Apim-Subscription-Key'], 'ak');
    expect(
      r.headers['X-Microsoft-OutputFormat'],
      'audio-24khz-48kbitrate-mono-mp3',
    );
    expect(
      r.body,
      "<speak version='1.0' xml:lang='zh-CN'>"
      "<voice name='zh-CN-XiaoxiaoMultilingualNeural'>"
      'a &lt; b &amp; &quot;c&quot;</voice></speak>',
    );
  });

  test('Google Cloud:languageCode 取自音色名', () async {
    final c = mock((_) => _json({'audioContent': base64.encode(_mp3)}));
    const s = TtsService(
      id: 'gc',
      format: TtsFormat.googleCloud,
      apiKey: 'k',
      voice: 'cmn-CN-Chirp3-HD-Aoede',
    );
    final a = await synthesize(s, '你好', client: c);
    expect(a.bytes, _mp3);
    expect(
      '${sent.single.url}',
      'https://texttospeech.googleapis.com/v1/text:synthesize',
    );
    expect((jsonDecode(sent.single.body) as Map)['voice'], {
      'languageCode': 'cmn-CN',
      'name': 'cmn-CN-Chirp3-HD-Aoede',
    });
  });

  test('ElevenLabs / Fish Audio 的地址和头', () async {
    final c = mock((_) => _bytes(_mp3));
    await synthesize(
      const TtsService(
        id: 'e',
        format: TtsFormat.elevenlabs,
        apiKey: 'xi',
        model: 'eleven_flash_v2_5',
        voice: 'JBFqnCBsd6RMkjVDRZzb',
      ),
      'hi',
      client: c,
    );
    expect(
      '${sent.last.url}',
      'https://api.elevenlabs.io/v1/text-to-speech/JBFqnCBsd6RMkjVDRZzb'
          '?output_format=mp3_44100_128',
    );
    expect(sent.last.headers['xi-api-key'], 'xi');

    await synthesize(
      const TtsService(
        id: 'f',
        format: TtsFormat.fish,
        baseUrl: 'https://api.fish.audio/v1',
        apiKey: 'fk',
        model: 's2.1-pro',
        voice: 'abc',
      ),
      'hi',
      client: c,
    );
    expect('${sent.last.url}', 'https://api.fish.audio/v1/tts');
    expect(sent.last.headers['model'], 's2.1-pro');
    expect(jsonDecode(sent.last.body), {
      'text': 'hi',
      'reference_id': 'abc',
      'format': 'mp3',
    });
  });

  group('MiniMax', () {
    const s = TtsService(
      id: 'm',
      format: TtsFormat.minimax,
      apiKey: 'mk',
      model: 'speech-2.8-hd',
      voice: 'female-shaonv',
    );

    test('hex 解码', () async {
      final hex = _mp3.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      final c = mock(
        (_) => _json({
          'data': {'audio': hex},
          'base_resp': {'status_code': 0, 'status_msg': 'success'},
        }),
      );
      final a = await synthesize(s, '你好', client: c);
      expect(a.bytes, _mp3);
      expect('${sent.single.url}', 'https://api.minimax.cn/v1/t2a_v2');
      final body = jsonDecode(sent.single.body) as Map;
      expect(body['voice_setting']['voice_id'], 'female-shaonv');
      expect(body['output_format'], 'hex');
    });

    test('200 里的 base_resp 报错', () async {
      final c = mock(
        (_) => _json({
          'base_resp': {'status_code': 1004, 'status_msg': 'auth failed'},
        }),
      );
      await expectLater(
        synthesize(s, '你好', client: c),
        throwsA(
          isA<TtsException>().having(
            (e) => e.message,
            'message',
            'auth failed (1004)',
          ),
        ),
      );
    });
  });

  group('豆包语音', () {
    test('首尾相接的 JSON 拼成一段音频;新旧两种鉴权头', () async {
      final a1 = base64.encode(_mp3.sublist(0, 4));
      final a2 = base64.encode(_mp3.sublist(4));
      final body =
          '{"code":0,"message":"","data":"$a1"}'
          '{"code":0,"message":"","data":"$a2"}\n'
          '{"code":20000000,"message":"OK","data":null}';
      final c = mock((_) => http.Response(body, 200));
      const s = TtsService(
        id: 'v',
        format: TtsFormat.volcengine,
        apiKey: 'vk',
        model: 'seed-tts-2.0',
        voice: 'zh_female_vv_uranus_bigtts',
        style: '开心地',
      );
      final a = await synthesize(s, '你好', client: c);
      expect(a.bytes, _mp3);
      final r = sent.single;
      expect(
        '${r.url}',
        'https://openspeech.bytedance.com/api/v3/tts/unidirectional',
      );
      expect(r.headers['X-Api-Key'], 'vk');
      expect(r.headers['X-Api-Resource-Id'], 'seed-tts-2.0');
      expect(r.headers.containsKey('X-Api-App-Id'), isFalse);
      final req = (jsonDecode(r.body) as Map)['req_params'] as Map;
      expect(req['speaker'], 'zh_female_vv_uranus_bigtts');
      expect(jsonDecode(req['additions'] as String), {
        'context_texts': ['开心地'],
      });

      await synthesize(
        s.copyWith(appId: '123', model: 'seed-tts-1.0'),
        '你好',
        client: c,
      );
      expect(sent.last.headers['X-Api-App-Id'], '123');
      expect(sent.last.headers['X-Api-Access-Key'], 'vk');
      expect(
        ((jsonDecode(sent.last.body) as Map)['req_params'] as Map).containsKey(
          'additions',
        ),
        isFalse,
      );
    });

    test('中途报错', () {
      expect(
        () => volcengineAudio(
          utf8.encode('{"code":45000001,"message":"bad speaker"}'),
        ),
        throwsA(isA<TtsException>()),
      );
    });

    test('字符串里的括号不打乱切分', () {
      expect(splitJsonObjects('{"a":"}{\\""}{"b":{"c":1}} {"d":2}'), [
        '{"a":"}{\\""}',
        '{"b":{"c":1}}',
        '{"d":2}',
      ]);
    });
  });

  group('阿里云百炼', () {
    test('千问 TTS 给的是下载地址', () async {
      final wav = wavFromPcm16(List.filled(4, 1));
      final c = mock(
        (r) => r.url.host == 'oss.example.com'
            ? _bytes(wav, type: 'audio/wav')
            : _json({
                'output': {
                  'audio': {'url': 'https://oss.example.com/a.wav', 'data': ''},
                },
              }),
      );
      const s = TtsService(
        id: 'd',
        format: TtsFormat.dashscope,
        apiKey: 'dk',
        model: 'qwen3-tts-flash',
        voice: 'Cherry',
      );
      final a = await synthesize(s, '你好', client: c);
      expect(a.type, 'wav');
      expect(
        '${sent.first.url}',
        'https://dashscope.aliyuncs.com/api/v1/services/aigc/'
            'multimodal-generation/generation',
      );
      expect(jsonDecode(sent.first.body), {
        'model': 'qwen3-tts-flash',
        'input': {'text': '你好', 'voice': 'Cherry'},
      });
    });

    test('CosyVoice 走 SpeechSynthesizer', () async {
      final c = mock(
        (_) => _json({
          'output': {
            'audio': {'data': base64.encode(_mp3)},
          },
        }),
      );
      const s = TtsService(
        id: 'd',
        format: TtsFormat.dashscope,
        apiKey: 'dk',
        model: 'cosyvoice-v3-flash',
        voice: 'longanyang',
      );
      final a = await synthesize(s, '你好', client: c);
      expect(a.bytes, _mp3);
      expect(
        sent.single.url.path,
        endsWith('/services/audio/tts/SpeechSynthesizer'),
      );
      expect(
        ((jsonDecode(sent.single.body) as Map)['input'] as Map)['format'],
        'mp3',
      );
    });
  });

  group('腾讯云', () {
    const s = TtsService(
      id: 't',
      format: TtsFormat.tencent,
      appId: 'AKIDtest',
      apiKey: 'secret',
      voice: '501004',
    );

    test('TC3 签名头', () {
      final h = tencentHeaders(
        s,
        utf8.encode('{}'),
        now: DateTime.utc(2026, 12, 17, 1, 2, 3),
      );
      final ts =
          DateTime.utc(2026, 12, 17, 1, 2, 3).millisecondsSinceEpoch ~/ 1000;
      expect(h['X-TC-Timestamp'], '$ts');
      expect(h['X-TC-Action'], 'TextToVoice');
      expect(h['X-TC-Version'], '2019-08-23');
      expect(h.containsKey('X-TC-Region'), isFalse);
      expect(
        h['Authorization'],
        matches(
          RegExp(
            r'^TC3-HMAC-SHA256 Credential=AKIDtest/2026-12-17/tts/tc3_request, '
            r'SignedHeaders=content-type;host, Signature=[0-9a-f]{64}$',
          ),
        ),
      );
    });

    test('音色要是数字;报错取 Response.Error', () async {
      final c = mock(
        (_) => _json({
          'Response': {
            'Error': {'Code': 'AuthFailure', 'Message': 'bad sig'},
          },
        }),
      );
      await expectLater(
        synthesize(s.copyWith(voice: 'abc'), '你好', client: c),
        throwsA(isA<TtsException>()),
      );
      expect(sent, isEmpty);
      await expectLater(
        synthesize(s, '你好', client: c),
        throwsA(
          isA<TtsException>().having(
            (e) => e.message,
            'message',
            'bad sig (AuthFailure)',
          ),
        ),
      );
      final body = jsonDecode(sent.single.body) as Map;
      expect(body['VoiceType'], 501004);
      expect(body['PrimaryLanguage'], 1);
    });
  });

  test('讯飞:签名放进查询串', () {
    const s = TtsService(
      id: 'x',
      format: TtsFormat.xunfei,
      baseUrl: 'wss://tts-api.xfyun.cn/v2/tts',
      appId: 'app',
      apiKey: 'key',
      secret: 'sec',
      voice: 'xiaoyan',
    );
    final u = xunfeiUrl(s, now: DateTime.utc(2026, 12, 17, 8));
    expect(u.host, 'tts-api.xfyun.cn');
    expect(u.queryParameters['host'], 'tts-api.xfyun.cn');
    expect(u.queryParameters['date'], 'Thu, 17 Dec 2026 08:00:00 GMT');
    final auth = utf8.decode(
      base64.decode(u.queryParameters['authorization']!),
    );
    expect(
      auth,
      matches(
        RegExp(
          r'^api_key="key", algorithm="hmac-sha256", '
          r'headers="host date request-line", signature="[A-Za-z0-9+/=]+"$',
        ),
      ),
    );
  });

  group('音色列表', () {
    final c = MockClient((_) async => http.Response('', 500));

    test('OpenAI:Realtime 没有 fable,tts-1 没有 marin', () async {
      Future<List<String>> ids(String model) async => [
        for (final v in await listVoices(
          TtsService(id: 'o', format: TtsFormat.openai, model: model),
          client: c,
        ))
          v.id,
      ];
      expect(await ids('gpt-realtime-2.1-mini'), isNot(contains('fable')));
      expect(await ids('gpt-realtime-2.1-mini'), contains('marin'));
      expect(await ids('tts-1'), isNot(contains('marin')));
      expect(await ids('tts-1'), contains('fable'));
    });

    test('硅基流动的音色带模型前缀', () async {
      final v = await listVoices(
        const TtsService(
          id: 's',
          format: TtsFormat.openai,
          baseUrl: 'https://api.siliconflow.cn/v1',
          model: 'FunAudioLLM/CosyVoice2-0.5B',
        ),
        client: c,
      );
      expect(v.first.id, 'FunAudioLLM/CosyVoice2-0.5B:alex');
    });

    test('ElevenLabs 现拉', () async {
      final c = mock(
        (_) => _json({
          'voices': [
            {
              'voice_id': 'v1',
              'name': 'Rachel',
              'category': 'premade',
              'labels': {'gender': 'female'},
            },
          ],
        }),
      );
      final v = await listVoices(
        const TtsService(id: 'e', format: TtsFormat.elevenlabs, apiKey: 'k'),
        client: c,
      );
      expect(v.single.id, 'v1');
      expect(v.single.name, 'Rachel');
      expect(v.single.note, 'premade · female');
      expect('${sent.single.url}', 'https://api.elevenlabs.io/v1/voices');
    });
  });

  test('配置存取:Key 跟着走,系统语音只存音色', () {
    const svc = TtsService(
      id: 'a',
      format: TtsFormat.minimax,
      apiKey: 'k',
      model: 'speech-2.8-hd',
      voice: 'v',
    );
    final cfg = TtsConfig(
      enabled: true,
      autoPlay: true,
      rate: 1.3,
      selected: 'a',
      services: const [svc],
      system: TtsService.system.copyWith(voice: 'com.apple.x'),
    );
    final back = TtsConfig.fromJson(
      jsonDecode(jsonEncode(cfg.toJson())) as Map<String, dynamic>,
    );
    expect(back.enabled, isTrue);
    expect(back.autoPlay, isTrue);
    expect(back.rate, 1.3);
    expect(back.active.apiKey, 'k');
    expect(back.ready, isTrue);
    expect(back.system.voice, 'com.apple.x');
    // 选着的被删了退回系统语音
    final gone = TtsConfig.fromJson({...cfg.toJson(), 'services': []});
    expect(gone.active.isSystem, isTrue);
    expect(svc.copyWith(voice: '').usable, isFalse);
  });
}
