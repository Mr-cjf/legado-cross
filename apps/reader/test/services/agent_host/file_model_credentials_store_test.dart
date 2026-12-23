import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/persistence/atomic_json_store.dart';
import 'package:legado_cross/services/agent_host/agent_host_errors.dart';
import 'package:legado_cross/services/agent_host/file_model_credentials_store.dart';

Matcher _throwsCredentialsInvalid() => throwsA(
      isA<ModelCredentialsException>().having(
        (error) => error.code,
        'code',
        AgentHostErrorCode.credentialsInvalid,
      ),
    );

Matcher _throwsStoreFailure() => throwsA(
      isA<ModelCredentialsException>().having(
        (error) => error.code,
        'code',
        AgentHostErrorCode.storeFailure,
      ),
    );

void main() {
  late Directory tempDir;
  late String credentialsPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('agent_credentials_');
    credentialsPath =
        '${tempDir.path}${Platform.pathSeparator}model-credentials.v1.json';
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  FileModelCredentialsStore newStore() =>
      FileModelCredentialsStore(store: AtomicJsonStore(credentialsPath));

  test('文件缺失时 read 返回 null', () async {
    final store = newStore();
    expect(await store.read('DEEPSEEK_API_KEY'), isNull);
    await store.close();
  });

  test('写入后读回 value 与 updatedAt', () async {
    final store = newStore();
    final now = DateTime.utc(2026, 1, 2, 3, 4, 5);
    await store.write('DEEPSEEK_API_KEY', '  sk-abc123  ', now: now);

    final entry = await store.read('DEEPSEEK_API_KEY');
    expect(entry, isNotNull);
    expect(entry!.value, 'sk-abc123');
    expect(entry.updatedAt, now);
    await store.close();
  });

  test('写入保留其他 ref 的条目', () async {
    final store = newStore();
    final first = DateTime.utc(2026, 1, 1);
    final second = DateTime.utc(2026, 2, 2);
    await store.write('REF_A', 'value-a', now: first);
    await store.write('REF_B', 'value-b', now: second);
    await store.write('REF_A', 'value-a2', now: second);

    expect((await store.read('REF_A'))!.value, 'value-a2');
    expect((await store.read('REF_A'))!.updatedAt, second);
    expect((await store.read('REF_B'))!.value, 'value-b');
    await store.close();
  });

  test('delete 存在的 ref 后读回 null，缺省 ref 为 no-op', () async {
    final store = newStore();
    await store.write('REF_A', 'value-a');
    await store.write('REF_B', 'value-b');

    await store.delete('REF_A');
    expect(await store.read('REF_A'), isNull);
    expect((await store.read('REF_B'))!.value, 'value-b');

    await store.delete('REF_MISSING');
    expect((await store.read('REF_B'))!.value, 'value-b');

    // 删除后文件仍保持 schemaVersion 1 的合法 envelope。
    final raw = jsonDecode(await File(credentialsPath).readAsString()) as Map;
    expect(raw['schemaVersion'], 1);
    await store.close();
  });

  test('删除最后一条后文件仍可读写', () async {
    final store = newStore();
    await store.write('REF_A', 'value-a');
    await store.delete('REF_A');
    expect(await store.read('REF_A'), isNull);

    await store.write('REF_B', 'value-b');
    expect((await store.read('REF_B'))!.value, 'value-b');
    await store.close();
  });

  test('非法 ref 抛 credentialsInvalid', () async {
    final store = newStore();
    await expectLater(
      store.write('lower-case', 'value'),
      _throwsCredentialsInvalid(),
    );
    await expectLater(
      store.write('1LEADING_DIGIT', 'value'),
      _throwsCredentialsInvalid(),
    );
    await store.close();
  });

  test('空 value 抛 credentialsInvalid', () async {
    final store = newStore();
    await expectLater(
      store.write('REF_A', '   '),
      _throwsCredentialsInvalid(),
    );
    await store.close();
  });

  test('含换行/控制字符的 value 抛 credentialsInvalid', () async {
    final store = newStore();
    await expectLater(
      store.write('REF_A', 'abc\ndef'),
      _throwsCredentialsInvalid(),
    );
    await expectLater(
      store.write('REF_A', 'abc\u0007def'),
      _throwsCredentialsInvalid(),
    );
    // 校验失败不落盘。
    expect(await store.read('REF_A'), isNull);
    await store.close();
  });

  test('损坏文件抛 storeFailure', () async {
    await File(credentialsPath).writeAsString('{oops', flush: true);
    final store = newStore();
    await expectLater(store.read('REF_A'), _throwsStoreFailure());
    await expectLater(store.write('REF_A', 'value'), _throwsStoreFailure());
    await store.close();
  });

  test('schemaVersion 不符抛 storeFailure', () async {
    await File(credentialsPath).writeAsString(
      '{"schemaVersion":2,"credentials":{}}',
      flush: true,
    );
    final store = newStore();
    await expectLater(store.read('REF_A'), _throwsStoreFailure());
    await store.close();
  });

  test('并发写不丢条目', () async {
    final store = newStore();
    await Future.wait<void>([
      for (var index = 0; index < 16; index++)
        store.write('REF_$index', 'value-$index'),
    ]);

    for (var index = 0; index < 16; index++) {
      expect((await store.read('REF_$index'))!.value, 'value-$index');
    }
    await store.close();
  });

  test('toString 与异常消息不回显 value', () async {
    final store = newStore();
    await store.write('REF_A', 'super-secret-value');
    expect(store.toString(), isNot(contains('super-secret-value')));

    final entry = await store.read('REF_A');
    expect(entry.toString(), isNot(contains('super-secret-value')));

    Object? error;
    try {
      await store.write('REF_B', 'secret-with\nnewline');
    } catch (caught) {
      error = caught;
    }
    expect(error, isNotNull);
    expect(error.toString(), isNot(contains('secret-with')));
    await store.close();
  });

  test('close 幂等', () async {
    final store = newStore();
    await store.write('REF_A', 'value');
    await store.close();
    await store.close();
  });
}
