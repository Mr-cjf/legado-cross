import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/logging/log_export_saver.dart';
import 'package:legado_cross/core/platform/platform_capabilities.dart';
import 'package:legado_cross/core/platform/platform_id.dart';

typedef _SaveCall = ({String fileName, Uint8List bytes, String mimeType});

final DateTime tSave = DateTime.utc(2027, 1, 2, 8, 30, 0);

Uint8List sampleBytes() =>
    Uint8List.fromList(utf8.encode('{"schemaVersion":1,"events":[]}'));

PlatformCapabilities capsFor(PlatformId id) =>
    PlatformCapabilities.forPlatform(id);

PlatformCapabilities capsWithSave(
  PlatformCapabilities base,
  CapabilityStatus save,
) {
  return PlatformCapabilities(
    platform: base.platform,
    formFactor: base.formFactor,
    sourceWebView: base.sourceWebView,
    browserAwait: base.browserAwait,
    aiAssistantWebView: base.aiAssistantWebView,
    browserTab: base.browserTab,
    embeddedAgentRuntime: base.embeddedAgentRuntime,
    appUpdateInstall: base.appUpdateInstall,
    sourceLoginExternal: base.sourceLoginExternal,
    systemProxyRead: base.systemProxyRead,
    diagnosticsSave: save,
  );
}

void main() {
  test('available 平台（Android/iOS/Windows/Linux）调用保存回调并传入 .json 文件名、bytes、application/json', () async {
    for (final id in <PlatformId>[
      PlatformId.android,
      PlatformId.ios,
      PlatformId.windows,
      PlatformId.linux,
    ]) {
      final calls = <_SaveCall>[];
      Future<Uri?> fakeSave({
        required String fileName,
        required Uint8List bytes,
        required String mimeType,
      }) async {
        calls.add((fileName: fileName, bytes: bytes, mimeType: mimeType));
        return Uri.parse('file:///tmp/diagnostics.json');
      }

      final saver = LogExportSaver(
        capabilities: capsFor(id),
        saveFile: fakeSave,
        clock: () => tSave,
      );
      expect(saver.saveCapability, CapabilityStatus.available);
      expect(saver.isEnabled, isTrue);
      expect(saver.disabledMessage, isNull);

      final bytes = sampleBytes();
      final result = await saver.save(bytes);

      expect(result.status, LogExportSaveStatus.saved);
      expect(result.isSaved, isTrue);
      expect(result.errorCode, isNull);
      expect(result.message, isNull);
      expect(calls.length, 1);
      expect(calls.single.fileName, 'diagnostics-20270102-083000.json');
      expect(calls.single.fileName.endsWith('.json'), isTrue);
      expect(calls.single.mimeType, 'application/json');
      expect(calls.single.bytes, bytes);
    }
  });

  test('macOS planned：默认禁用导出、不调用保存回调、给固定说明', () async {
    final calls = <_SaveCall>[];
    Future<Uri?> fakeSave({
      required String fileName,
      required Uint8List bytes,
      required String mimeType,
    }) async {
      calls.add((fileName: fileName, bytes: bytes, mimeType: mimeType));
      return Uri.parse('file:///tmp/should_not_happen.json');
    }

    final saver = LogExportSaver(
      capabilities: capsFor(PlatformId.macos),
      saveFile: fakeSave,
      clock: () => tSave,
    );
    expect(saver.saveCapability, CapabilityStatus.planned);
    expect(saver.isEnabled, isFalse);
    expect(saver.disabledMessage, logExportDisabledMessage);

    final result = await saver.save(sampleBytes());
    expect(result.status, LogExportSaveStatus.disabled);
    expect(result.isDisabled, isTrue);
    expect(result.message, '当前平台暂不支持导出诊断包');
    expect(result.message, logExportDisabledMessage);
    expect(result.errorCode, isNull);
    expect(calls, isEmpty);
  });

  test('HarmonyOS / unknown unavailable：禁用导出、不调用保存回调、给固定说明', () async {
    for (final id in <PlatformId>[PlatformId.ohos, PlatformId.unknown]) {
      final calls = <_SaveCall>[];
      Future<Uri?> fakeSave({
        required String fileName,
        required Uint8List bytes,
        required String mimeType,
      }) async {
        calls.add((fileName: fileName, bytes: bytes, mimeType: mimeType));
        return Uri.parse('file:///tmp/should_not_happen.json');
      }

      final saver = LogExportSaver(
        capabilities: capsFor(id),
        saveFile: fakeSave,
        clock: () => tSave,
      );
      expect(saver.saveCapability, CapabilityStatus.unavailable);
      expect(saver.isEnabled, isFalse);
      expect(saver.disabledMessage, logExportDisabledMessage);

      final result = await saver.save(sampleBytes());
      expect(result.status, LogExportSaveStatus.disabled);
      expect(result.isDisabled, isTrue);
      expect(result.message, logExportDisabledMessage);
      expect(result.errorCode, isNull);
      expect(calls, isEmpty);
    }
  });

  test('门禁唯一读 PlatformCapabilities.diagnosticsSave，不看平台名', () async {
    // Windows 平台但能力位 unavailable → 禁用（不能按平台名绕过）。
    final calls = <_SaveCall>[];
    Future<Uri?> fakeSave({
      required String fileName,
      required Uint8List bytes,
      required String mimeType,
    }) async {
      calls.add((fileName: fileName, bytes: bytes, mimeType: mimeType));
      return Uri.parse('file:///tmp/out.json');
    }

    final windowsDisabled = LogExportSaver(
      capabilities: capsWithSave(
        capsFor(PlatformId.windows),
        CapabilityStatus.unavailable,
      ),
      saveFile: fakeSave,
    );
    expect(windowsDisabled.isEnabled, isFalse);
    expect(
      (await windowsDisabled.save(sampleBytes())).status,
      LogExportSaveStatus.disabled,
    );
    expect(calls, isEmpty);

    // macOS 平台但能力位 available（未来解禁后）→ 可用。
    final macosEnabled = LogExportSaver(
      capabilities: capsWithSave(
        capsFor(PlatformId.macos),
        CapabilityStatus.available,
      ),
      saveFile: fakeSave,
      clock: () => tSave,
    );
    expect(macosEnabled.isEnabled, isTrue);
    expect(
      (await macosEnabled.save(sampleBytes())).status,
      LogExportSaveStatus.saved,
    );
    expect(calls.length, 1);
  });

  test('保存取消（回调返回 null）：返回 cancelled，无错误码/说明/副作用', () async {
    var called = 0;
    Future<Uri?> cancelSave({
      required String fileName,
      required Uint8List bytes,
      required String mimeType,
    }) async {
      called++;
      return null;
    }

    final saver = LogExportSaver(
      capabilities: capsFor(PlatformId.windows),
      saveFile: cancelSave,
      clock: () => tSave,
    );
    final result = await saver.save(sampleBytes());
    expect(called, 1);
    expect(result.status, LogExportSaveStatus.cancelled);
    expect(result.isCancelled, isTrue);
    expect(result.isFailed, isFalse);
    expect(result.isDisabled, isFalse);
    expect(result.errorCode, isNull);
    expect(result.message, isNull);
  });

  test('保存失败（回调抛错）：固定错误码 EXPORT_FAILED、不泄漏系统错误文本、可重试成功', () async {
    var calls = 0;
    Future<Uri?> flakySave({
      required String fileName,
      required Uint8List bytes,
      required String mimeType,
    }) async {
      calls++;
      if (calls == 1) {
        throw const FileSystemException(
          'C:\\sentinel-dir\\sentinel-file.json permission denied',
        );
      }
      return Uri.parse('file:///tmp/out.json');
    }

    final saver = LogExportSaver(
      capabilities: capsFor(PlatformId.windows),
      saveFile: flakySave,
      clock: () => tSave,
    );
    final failed = await saver.save(sampleBytes());
    expect(failed.status, LogExportSaveStatus.failed);
    expect(failed.isFailed, isTrue);
    expect(failed.errorCode, 'EXPORT_FAILED');
    expect(failed.errorCode, logExportFailedCode);
    expect(failed.message, isNull);
    expect(failed.toString().contains('sentinel'), isFalse);
    expect(failed.toString().contains('permission'), isFalse);

    // 可重试并成功。
    final retried = await saver.save(sampleBytes());
    expect(retried.status, LogExportSaveStatus.saved);
    expect(retried.isSaved, isTrue);
    expect(retried.errorCode, isNull);
    expect(calls, 2);
  });

  test('空字节：返回 failed 且不调用保存回调', () async {
    var called = 0;
    Future<Uri?> fakeSave({
      required String fileName,
      required Uint8List bytes,
      required String mimeType,
    }) async {
      called++;
      return Uri.parse('file:///tmp/out.json');
    }

    final saver = LogExportSaver(
      capabilities: capsFor(PlatformId.windows),
      saveFile: fakeSave,
    );
    final result = await saver.save(Uint8List(0));
    expect(result.status, LogExportSaveStatus.failed);
    expect(result.errorCode, logExportFailedCode);
    expect(called, 0);
  });

  test('fileName 归一化：始终带 .json、去掉路径、空白回落默认名', () async {
    final names = <String>[];
    Future<Uri?> fakeSave({
      required String fileName,
      required Uint8List bytes,
      required String mimeType,
    }) async {
      names.add(fileName);
      return Uri.parse('file:///tmp/out.json');
    }

    final saver = LogExportSaver(
      capabilities: capsFor(PlatformId.windows),
      saveFile: fakeSave,
      clock: () => tSave,
    );
    final bytes = sampleBytes();
    await saver.save(bytes, fileName: 'report');
    await saver.save(bytes, fileName: 'report.json');
    await saver.save(bytes, fileName: r'C:\sentinel-dir\sentinel-file');
    await saver.save(bytes, fileName: 'sub/dir/out.JSON');
    await saver.save(bytes, fileName: '   ');

    expect(names, <String>[
      'report.json',
      'report.json',
      'sentinel-file.json',
      'out.JSON',
      'diagnostics-20270102-083000.json',
    ]);
  });

  test('默认文件名使用注入时钟（UTC）', () {
    final saver = LogExportSaver(
      capabilities: capsFor(PlatformId.windows),
      clock: () => DateTime.utc(2027, 12, 31, 23, 59, 58),
    );
    expect(saver.buildDefaultFileName(), 'diagnostics-20271231-235958.json');
  });
}
