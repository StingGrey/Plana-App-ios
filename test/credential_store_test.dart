import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:plana_app/core/auth/credential_store.dart';

import 'package:plana_app/core/store/prefs_store.dart';

/// 加密存储留不住数据的机型(每次冷启动整份被清)要改存
/// 文件,正常机型照旧走加密存储。两边判错都要命:漏判 = 每次冷启动丢 Key;
/// 误判 = 好好的机器丢了 Keystore 这层保护,还白白提示一次「Key 被清了」。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('plana_cred');
    addTearDown(() => root.deleteSync(recursive: true));
  });

  /// 一次冷启动重新读 `settings.json`(迁移那步不碰加密存储)。
  Future<PrefsStore> boot() => PrefsStore.open(
    root,
    legacyRead: (_) async => null,
    legacyDelete: (_) async {},
  );

  Future<CredentialStore> open(PrefsStore p, {FlutterSecureStorage? secure}) =>
      CredentialStore.open(
        p,
        root: root,
        secure: secure ?? const FlutterSecureStorage(),
      );

  const keystore = FlutterSecureStorage();
  const primed = '{"notifyPrimed":true}';

  /// 用过一阵的老用户:种过暗号、走完过引导、选的直连。
  Future<PrefsStore> veteran() async {
    final p = await boot();
    await p.write(key: CredentialStore.canaryKey, value: 'abc');
    await p.write(key: 'gen_settings', value: primed);
    await p.write(key: 'auth_mode', value: 'token');
    return p;
  }

  test('全新安装:种下暗号,照旧走加密存储', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final p = await boot();
    final c = await open(p);

    expect(c.usesFile, isFalse);
    final mark = p.get(CredentialStore.canaryKey);
    expect(mark, isNotNull);
    expect(await keystore.read(key: CredentialStore.canaryKey), mark);
    await c.write(key: 'nai_access_keys', value: '[1]');
    expect(await keystore.read(key: 'nai_access_keys'), '[1]');
    expect(c.takeLostNotice(), isFalse);
  });

  test('暗号对得上:照旧走加密存储', () async {
    final p = await veteran();
    FlutterSecureStorage.setMockInitialValues({
      CredentialStore.canaryKey: 'abc',
      'nai_access_keys': '[1]',
    });
    final c = await open(p);

    expect(c.usesFile, isFalse);
    expect(await c.read(key: 'nai_access_keys'), '[1]');
    expect(c.takeLostNotice(), isFalse);
  });

  test('加密存储整份被清:改存文件、提示一次,此后一直走文件', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final c = await open(await veteran());

    expect(c.usesFile, isTrue);
    expect(c.takeLostNotice(), isTrue);
    expect(c.takeLostNotice(), isFalse, reason: '只提示一次');
    await c.write(key: 'nai_access_keys', value: '[1]');

    // 下一次冷启动加密存储照样被清,Key 还在,也不再提示
    FlutterSecureStorage.setMockInitialValues({});
    final again = await open(await boot());
    expect(again.usesFile, isTrue);
    expect(await again.read(key: 'nai_access_keys'), '[1]');
    expect(again.takeLostNotice(), isFalse);
  });

  test('升级时凭据已被清除，保留引导完成标记并提示', () async {
    final p = await boot();
    await p.write(key: 'gen_settings', value: primed);
    FlutterSecureStorage.setMockInitialValues({});
    final c = await open(p);

    expect(c.usesFile, isTrue);
    expect(p.get('gen_settings'), primed);
    expect(c.takeLostNotice(), isTrue);
  });

  test('升级清除旧授权并保留直连账号和引导进度', () async {
    final p = await boot();
    await p.write(key: 'gen_settings', value: primed);
    await p.write(key: 'auth_mode', value: 'bot');
    FlutterSecureStorage.setMockInitialValues({
      'bot_session': '{}',
      'nai_keys': 'kept',
    });
    final c = await open(p);

    expect(c.usesFile, isFalse);
    expect(p.get(CredentialStore.canaryKey), isNotNull);
    expect(p.get('auth_mode'), isNull);
    expect(await c.read(key: 'bot_session'), isNull);
    expect(await c.read(key: 'nai_keys'), 'kept');
    expect(p.get('gen_settings'), primed);
  });

  test('自己 deleteAll 不算「被系统清过」:暗号留着,下次照旧走加密存储', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final p = await boot();
    final c = await open(p);
    await c.write(key: 'nai_access_keys', value: '[1]');
    await c.deleteAll();

    expect(await c.readAll(), isEmpty, reason: '暗号不对外露');
    expect(await keystore.read(key: 'nai_access_keys'), isNull);
    final again = await open(await boot());
    expect(again.usesFile, isFalse);
    expect(again.takeLostNotice(), isFalse);
  });

  test('暗号对不上但数据都在(种暗号那次进程被杀):搬进文件,不提示', () async {
    final p = await veteran();
    FlutterSecureStorage.setMockInitialValues({'nai_access_keys': '[1]'});
    final c = await open(p);

    expect(c.usesFile, isTrue);
    expect(await c.read(key: 'nai_access_keys'), '[1]');
    expect(c.takeLostNotice(), isFalse);
  });

  test('加密存储一碰就抛:改存文件,照常读写', () async {
    final c = await open(await veteran(), secure: _Broken());

    expect(c.usesFile, isTrue);
    expect(c.takeLostNotice(), isTrue);
    await c.write(key: 'assistant_endpoints', value: 's');
    expect(await c.read(key: 'assistant_endpoints'), 's');
  });

  test('全新安装就写不进加密存储:直接走文件,不提示', () async {
    final c = await open(await boot(), secure: _Broken());

    expect(c.usesFile, isTrue);
    expect(c.takeLostNotice(), isFalse);
  });

  group('iOS:始终走 Keychain', () {
    Future<CredentialStore> openApple(
      PrefsStore p, {
      FlutterSecureStorage? secure,
    }) => CredentialStore.open(
      p,
      root: root,
      secure: secure ?? const FlutterSecureStorage(),
      apple: true,
    );

    test('Keychain 一时读不出来:不改存文件,也不提示', () async {
      final c = await openApple(await veteran(), secure: _Broken());

      expect(c.usesFile, isFalse);
      expect(c.takeLostNotice(), isFalse);
      expect(
        File('${root.path}/${CredentialStore.fileName}').existsSync(),
        isFalse,
      );
    });

    test('Keychain 被清过(不加密备份恢复):提示一次,照旧走 Keychain、重新种暗号', () async {
      FlutterSecureStorage.setMockInitialValues({});
      final p = await veteran();
      final c = await openApple(p);

      expect(c.usesFile, isFalse);
      expect(c.takeLostNotice(), isTrue);
      final mark = p.get(CredentialStore.canaryKey);
      expect(mark, isNot('abc'));
      expect(await keystore.read(key: CredentialStore.canaryKey), mark);
    });

    test('暗号对不上但数据都在:不提示,补种暗号', () async {
      final p = await veteran();
      FlutterSecureStorage.setMockInitialValues({'nai_access_keys': '[1]'});
      final c = await openApple(p);

      expect(c.usesFile, isFalse);
      expect(c.takeLostNotice(), isFalse);
      expect(await c.read(key: 'nai_access_keys'), '[1]');
      expect(
        await keystore.read(key: CredentialStore.canaryKey),
        p.get(CredentialStore.canaryKey),
      );
    });

    test('老版本已改存文件:搬回 Keychain,删掉文件', () async {
      final p = await veteran();
      await p.write(key: CredentialStore.backendKey, value: 'file');
      final file = File('${root.path}/${CredentialStore.fileName}');
      final old = await PrefsStore.openFile(file);
      await old.write(key: 'nai_access_keys', value: '[1]');
      await old.write(key: 'assistant_endpoints', value: 's');
      FlutterSecureStorage.setMockInitialValues({});

      final c = await openApple(p);

      expect(c.usesFile, isFalse);
      expect(c.takeLostNotice(), isFalse);
      expect(await keystore.read(key: 'nai_access_keys'), '[1]');
      expect(await keystore.read(key: 'assistant_endpoints'), 's');
      expect(p.get(CredentialStore.backendKey), isNull);
      expect(file.existsSync(), isFalse);
    });

    test('搬回 Keychain 写不进去:先接着用文件', () async {
      final p = await veteran();
      await p.write(key: CredentialStore.backendKey, value: 'file');
      final file = File('${root.path}/${CredentialStore.fileName}');
      await (await PrefsStore.openFile(file))
          .write(key: 'assistant_endpoints', value: 's');

      final c = await openApple(p, secure: _Broken());

      expect(c.usesFile, isTrue);
      expect(await c.read(key: 'assistant_endpoints'), 's');
      expect(p.get(CredentialStore.backendKey), 'file');
    });
  });

  test('旧凭据文件只清理停用的会话，不影响其他密钥', () async {
    final prefs = await boot();
    await prefs.write(key: CredentialStore.backendKey, value: 'file');
    final old = await PrefsStore.openFile(
      File('${root.path}/${CredentialStore.fileName}'),
    );
    await old.write(key: 'bot_session', value: 'expired');
    await old.write(key: 'nai_keys', value: 'kept');
    final store = await open(prefs);
    expect(await store.read(key: 'bot_session'), isNull);
    expect(await store.read(key: 'nai_keys'), 'kept');
  });
}

/// Keystore 彻底用不了的机器:读写都抛 KeyStoreException。
class _Broken extends FlutterSecureStorage {
  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => throw StateError('KeyStoreException');

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => throw StateError('KeyStoreException');

  @override
  Future<Map<String, String>> readAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => throw StateError('KeyStoreException');
}
