import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/app/agent_credentials.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';

void main() {
  late Directory dir;
  late String tokensPath;

  AtomicJsonStore newStore({AtomicStoreHooks? hooks}) =>
      AtomicJsonStore(tokensPath, hooks: hooks);

  Future<Map<String, Object?>> readEnvelope() async =>
      Map<String, Object?>.from(
        jsonDecode(await File(tokensPath).readAsString()) as Map,
      );

  List<File> sidecars() => dir
      .listSync()
      .whereType<File>()
      .where((file) => file.path.contains('.corrupt-'))
      .toList();

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('legado_tokens_');
    tokensPath =
        '${dir.path}${Platform.pathSeparator}${AgentCredentialsStore.fileName}';
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('文件缺失时生成令牌并写盘（43 字符 base64Url、两者不同）', () async {
    final store = await AgentCredentialsStore.open(newStore());
    addTearDown(store.close);

    expect(File(tokensPath).existsSync(), isTrue);
    final current = store.current;
    expect(current.mcpToken, hasLength(43));
    expect(current.wsToken, hasLength(43));
    expect(current.mcpToken, isNot(current.wsToken));
    expect(current.mcpToken.contains('='), isFalse);
    expect(
      base64Url.decode(base64Url.normalize(current.mcpToken)),
      hasLength(32),
    );

    final envelope = await readEnvelope();
    expect(envelope['schemaVersion'], AgentCredentialsStore.schemaVersion);
    expect(envelope['mcpToken'], current.mcpToken);
    expect(envelope['wsToken'], current.wsToken);
  });

  test('往返：重新打开后令牌保持一致', () async {
    final first = await AgentCredentialsStore.open(newStore());
    final tokens = first.current;
    await first.close();

    final second = await AgentCredentialsStore.open(newStore());
    addTearDown(second.close);
    expect(second.current.mcpToken, tokens.mcpToken);
    expect(second.current.wsToken, tokens.wsToken);
  });

  test('rotate 生成新令牌并落盘，旧值失效', () async {
    final store = await AgentCredentialsStore.open(newStore());
    addTearDown(store.close);
    final before = store.current;

    final next = await store.rotate();
    expect(next.mcpToken, isNot(before.mcpToken));
    expect(next.wsToken, isNot(before.wsToken));
    expect(store.current.mcpToken, next.mcpToken);

    final envelope = await readEnvelope();
    expect(envelope['mcpToken'], next.mcpToken);
    expect(envelope['wsToken'], next.wsToken);

    await store.close();
    final reopened = await AgentCredentialsStore.open(newStore());
    addTearDown(reopened.close);
    expect(reopened.current.mcpToken, next.mcpToken);
    expect(reopened.current.mcpToken, isNot(before.mcpToken));
  });

  test('坏文件重建并旁路保留为 .corrupt-*', () async {
    const garbage = '{ 这不是 JSON';
    await File(tokensPath).writeAsString(garbage);

    final store = await AgentCredentialsStore.open(newStore());
    addTearDown(store.close);

    expect(store.current.mcpToken, hasLength(43));
    final kept = sidecars();
    expect(kept, hasLength(1));
    expect(await kept.single.readAsString(), garbage);
    expect((await readEnvelope())['schemaVersion'], 1);
  });

  test('未知 schemaVersion 重新生成', () async {
    await File(tokensPath).writeAsString(
      jsonEncode(<String, Object?>{
        'schemaVersion': 99,
        'mcpToken': 'old-mcp',
        'wsToken': 'old-ws',
      }),
    );

    final store = await AgentCredentialsStore.open(newStore());
    addTearDown(store.close);

    expect(store.current.mcpToken, isNot('old-mcp'));
    expect(sidecars(), hasLength(1));

    final envelope = await readEnvelope();
    expect(envelope['schemaVersion'], 1);
    expect(envelope['mcpToken'], store.current.mcpToken);
  });

  test('空字符串令牌视为无效', () async {
    await File(tokensPath).writeAsString(
      jsonEncode(<String, Object?>{
        'schemaVersion': 1,
        'mcpToken': '   ',
        'wsToken': '',
      }),
    );

    final store = await AgentCredentialsStore.open(newStore());
    addTearDown(store.close);

    expect(store.current.mcpToken.trim(), isNotEmpty);
    expect(store.current.wsToken.trim(), isNotEmpty);
    expect(store.current.mcpToken, isNot('   '));
  });

  test('首次写盘失败时 open 上抛', () async {
    final hooks = AtomicStoreHooks(
      writeFile: (file, contents) async =>
          throw const FileSystemException('模拟写盘失败'),
    );

    await expectLater(
      AgentCredentialsStore.open(newStore(hooks: hooks)),
      throwsA(isA<FileSystemException>()),
    );
    expect(File(tokensPath).existsSync(), isFalse);
  });

  test('rotate 后旧令牌不残留在任何存储文件（含备份）中', () async {
    final store = await AgentCredentialsStore.open(newStore());
    addTearDown(store.close);
    final before = store.current;

    final next = await store.rotate();

    final files = dir.listSync().whereType<File>().toList();
    expect(files, isNotEmpty);
    for (final file in files) {
      final text = file.readAsStringSync();
      expect(text, isNot(contains(before.mcpToken)), reason: file.path);
      expect(text, isNot(contains(before.wsToken)), reason: file.path);
    }
    expect(files.where((file) => file.path.endsWith('.bak')), isEmpty);
    final contents = File(tokensPath).readAsStringSync();
    expect(contents, contains(next.mcpToken));
    expect(contents, contains(next.wsToken));
  });

  test('rotate 写盘失败时保留旧令牌', () async {
    var failWrites = false;
    final hooks = AtomicStoreHooks(
      writeFile: (file, contents) async {
        if (failWrites) {
          throw const FileSystemException('模拟写盘失败');
        }
        await file.writeAsString(contents, flush: true);
      },
    );
    final store = await AgentCredentialsStore.open(newStore(hooks: hooks));
    final before = store.current;

    failWrites = true;
    await expectLater(store.rotate(), throwsA(isA<FileSystemException>()));

    expect(store.current.mcpToken, before.mcpToken);
    expect(store.current.wsToken, before.wsToken);
    final envelope = await readEnvelope();
    expect(envelope['mcpToken'], before.mcpToken);

    // 写失败已被存储记为 sticky 错误，close 时重抛；此处只做清理。
    try {
      await store.close();
    } on FileSystemException {
      // 预期：close 重抛首个写错误。
    }
  });
}
