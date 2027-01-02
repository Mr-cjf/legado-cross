import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/speech/tts_settings.dart';

class _ThrowingStorage implements ReaderStorage {
  @override
  Future<String?> readString(String key) async => throw StateError('read boom');

  @override
  Future<void> writeString(String key, String value) async =>
      throw StateError('write boom');

  @override
  Future<void> remove(String key) async {}
}

void main() {
  group('TtsServiceSettings', () {
    test('默认值', () {
      const s = TtsServiceSettings();
      expect(s.provider, TtsProvider.system);
      expect(s.onlineConsent, isFalse);
      expect(s.openaiBaseUrl, '');
      expect(s.openaiModel, '');
      expect(s.openaiApiKeyRef, 'TTS_OPENAI_API_KEY');
      expect(s.offlinePackId, isNull);
      expect(TtsSettingsStore.key, 'reader.tts.settings.v1');
    });

    test('copyWith 与相等', () {
      final a = const TtsServiceSettings().copyWith(
        provider: TtsProvider.openaiCompatible,
        onlineConsent: true,
        openaiBaseUrl: 'https://example.com/v1',
        openaiModel: 'tts-1',
        offlinePackId: 'pack-1',
      );
      expect(a.provider, TtsProvider.openaiCompatible);
      expect(a.onlineConsent, isTrue);
      expect(a == a.copyWith(), isTrue);
      expect(a.hashCode, a.copyWith().hashCode);
      expect(a.copyWith(clearOfflinePackId: true).offlinePackId, isNull);
    });

    test('toJson/fromJson 往返所有枚举', () {
      for (final provider in TtsProvider.values) {
        final s = TtsServiceSettings(
          provider: provider,
          onlineConsent: true,
          openaiBaseUrl: 'u',
          openaiModel: 'm',
          openaiApiKeyRef: 'K',
          offlinePackId: 'p',
        );
        final decoded = TtsServiceSettings.fromJson(
          jsonDecode(jsonEncode(s.toJson())),
        );
        expect(decoded, s);
      }
    });

    test('容错：未知枚举/错误类型/非 Map', () {
      final s = TtsServiceSettings.fromJson(<String, Object?>{
        'provider': 'nope',
        'onlineConsent': 'yes',
        'openaiBaseUrl': 123,
        'openaiModel': null,
        'openaiApiKeyRef': '',
        'offlinePackId': 7,
      });
      expect(s, const TtsServiceSettings());
      expect(TtsServiceSettings.fromJson(null), const TtsServiceSettings());
      expect(TtsServiceSettings.fromJson('abc'), const TtsServiceSettings());
      expect(TtsServiceSettings.fromJson(<int>[1, 2]),
          const TtsServiceSettings());
    });
  });

  group('TtsSettingsStore', () {
    test('save/load 往返', () async {
      final store = TtsSettingsStore(InMemoryReaderStorage());
      expect(await store.load(), const TtsServiceSettings());
      final s = const TtsServiceSettings(
        provider: TtsProvider.offline,
        onlineConsent: true,
        offlinePackId: 'zh-1',
      );
      await store.save(s);
      expect(await store.load(), s);
    });

    test('损坏 JSON 回退默认', () async {
      final storage = InMemoryReaderStorage();
      await storage.writeString(TtsSettingsStore.key, '{broken');
      expect(await TtsSettingsStore(storage).load(), const TtsServiceSettings());
    });

    test('读写抛异常时不抛出', () async {
      final store = TtsSettingsStore(_ThrowingStorage());
      expect(await store.load(), const TtsServiceSettings());
      await store.save(const TtsServiceSettings());
    });
  });
}
