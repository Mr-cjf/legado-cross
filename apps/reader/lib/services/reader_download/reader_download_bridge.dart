/// 整本下载的原生平台桥：`MethodChannel('legado/reader_download')` 封装。
///
/// Android 侧用于启动 / 更新 / 停止前台服务通知（保活 + 进度展示），下载调度
/// 与缓存写入仍在 Dart 侧完成；其它平台一律空操作，Android 上原生未接入、
/// 插件缺失或平台报错时也只做容错，不抛异常、不影响下载任务。
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 与原生侧约定的通道名。
const String kReaderDownloadChannelName = 'legado/reader_download';

/// 启动（或更新）前台服务通知的方法名，入参
/// `{bookId, title, total}`。
const String kReaderDownloadStartForegroundMethod = 'startForeground';

/// 更新通知进度的方法名，入参 `{bookId, title, total, done}`。
const String kReaderDownloadUpdateProgressMethod = 'updateProgress';

/// 停止前台服务通知的方法名，入参 `{bookId}`。
const String kReaderDownloadStopMethod = 'stop';

/// 整本下载平台桥。
class ReaderDownloadBridge {
  ReaderDownloadBridge({this._platform, MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(kReaderDownloadChannelName);

  /// 平台覆盖（测试注入）；省略时按 [defaultTargetPlatform] 判断。
  final TargetPlatform? _platform;
  final MethodChannel _channel;

  TargetPlatform get _targetPlatform => _platform ?? defaultTargetPlatform;

  /// 当前平台是否支持前台服务保活（仅 Android；其它平台没有原生长驻服务）。
  bool get isSupported => _targetPlatform == TargetPlatform.android;

  /// 启动前台服务通知（Android）；其它平台空操作。
  Future<void> startForeground({
    required String bookId,
    required String title,
    required int total,
  }) {
    return _invoke(kReaderDownloadStartForegroundMethod, <String, Object?>{
      'bookId': bookId,
      'title': title,
      'total': total,
    });
  }

  /// 更新通知里的下载进度（Android）；其它平台空操作。
  Future<void> updateProgress({
    required String bookId,
    required String title,
    required int total,
    required int done,
  }) {
    return _invoke(kReaderDownloadUpdateProgressMethod, <String, Object?>{
      'bookId': bookId,
      'title': title,
      'total': total,
      'done': done,
    });
  }

  /// 停止前台服务通知（Android）；其它平台空操作。
  Future<void> stop({required String bookId}) {
    return _invoke(kReaderDownloadStopMethod, <String, Object?>{
      'bookId': bookId,
    });
  }

  /// 统一的通道调用：非 Android 直接返回；Android 上吞掉所有错误（含原生
  /// 未实现导致的 [MissingPluginException]），只影响通知展示，不影响下载。
  Future<void> _invoke(String method, Map<String, Object?> arguments) async {
    if (!isSupported) return;
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } catch (_) {
      // 原生未接入、通道不可用或平台报错：通知能力缺失不影响下载调度。
    }
  }
}
