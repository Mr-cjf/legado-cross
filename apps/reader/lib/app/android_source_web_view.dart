/// Android WebView 渲染能力实现：通过 MethodChannel `legado/source_webview`
/// 的 `render` 方法调用原生 WebView，`cancel` 方法终止本实例进行中的渲染。
///
/// 页面 HTML 由调用方经现有传输层预先获取后传入，本适配器不发起任何网络请求。
/// 非 Android 平台、原生插件缺失、超时、超限或平台返回异常时一律抛出
/// [SourceWebViewException]，不返回原始 HTML 冒充成功。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/contracts/source_web_view.dart';

/// 与 Android 原生侧约定的通道名。
const String kSourceWebViewChannelName = 'legado/source_webview';

/// 与 Android 原生侧约定的方法名。
const String kSourceWebViewRenderMethod = 'render';

/// 关闭时使用的方法名：携带 requestId 只取消对应的活跃请求，原生侧销毁其
/// WebView 并以错误回复挂起请求；不关闭原生通道，避免旧实例误伤新任务。
const String kSourceWebViewCancelMethod = 'cancel';

/// 本地兜底超时相对请求超时的宽限，让原生侧先返回自己的超时错误。
const Duration _nativeTimeoutGrace = Duration(milliseconds: 500);

/// Android 原生 WebView 渲染实现。
class AndroidSourceWebView implements SourceWebView {
  AndroidSourceWebView({this._platform, MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(kSourceWebViewChannelName);

  /// 平台覆盖（测试注入）；省略时使用 [defaultTargetPlatform]。
  final TargetPlatform? _platform;
  final MethodChannel _channel;

  TargetPlatform get _targetPlatform => _platform ?? defaultTargetPlatform;

  /// [close] 是否已执行；置位后不再发起任何原生调用，也不再渲染。
  bool _closed = false;

  /// 跨实例单调的请求标识来源，用于让 cancel 精确匹配本实例发起的请求。
  static int _requestSequence = 0;

  /// 本实例尚未完成的渲染请求标识；[close] 只取消这些请求。
  final Set<String> _pendingRequestIds = <String>{};

  @override
  bool get isSupported => _targetPlatform == TargetPlatform.android;

  @override
  Future<SourceWebViewResult> render(SourceWebViewRequest request) async {
    if (!isSupported) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.capabilityUnavailable,
        '当前平台不支持网页渲染',
      );
    }
    if (_closed) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.capabilityUnavailable,
        '网页渲染能力已关闭',
      );
    }
    final validated = _validateRequest(request);
    final requestId =
        '${DateTime.now().microsecondsSinceEpoch}-${++_requestSequence}';
    _pendingRequestIds.add(requestId);
    final payload = <String, Object?>{
      'html': request.html,
      'baseUrl': validated.baseUrl,
      'script': request.script,
      'timeoutMs': validated.timeout.inMilliseconds,
      'requestId': requestId,
    };
    final Object? raw;
    try {
      raw = await _channel
          .invokeMethod<Object?>(kSourceWebViewRenderMethod, payload)
          .timeout(validated.timeout + _nativeTimeoutGrace);
    } on TimeoutException {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.timeout,
        '网页渲染超时',
      );
    } on MissingPluginException {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.capabilityUnavailable,
        '网页渲染能力不可用',
      );
    } on PlatformException catch (error) {
      throw _mapPlatformException(error.code);
    } catch (_) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.renderFailed,
        '网页渲染失败',
      );
    } finally {
      _pendingRequestIds.remove(requestId);
    }
    return _parseResult(raw);
  }

  /// 终止本实例进行中的渲染并释放原生页面。
  ///
  /// 幂等：只有首次调用会发出一次 `cancel`（原生侧据此销毁 WebView 并以
  /// `cancelled` 回复挂起的 [render]），此后 [render] 直接抛
  /// [SourceWebViewErrorCode.capabilityUnavailable]，不再触发原生渲染。
  /// 仅取消本实例仍在等待的请求，不关闭原生通道；同一 Activity 上新创建的
  /// 适配器实例仍可正常渲染。
  /// 通道缺失或已随引擎销毁时静默忽略，[close] 自身不抛错。
  @override
  void close() {
    if (_closed) return;
    _closed = true;
    if (!isSupported) return;
    for (final requestId in _pendingRequestIds.toList(growable: false)) {
      unawaited(_cancelNative(requestId));
    }
  }

  /// 尽力通知原生侧终止渲染；任何失败都不向调用方传播。
  Future<void> _cancelNative(String requestId) async {
    try {
      await _channel.invokeMethod<void>(kSourceWebViewCancelMethod, {
        'requestId': requestId,
      });
    } catch (_) {
      // 插件缺失、引擎已销毁或原生拒绝时忽略：close 只是尽力终止。
    }
  }

  /// 校验请求并返回规范化后的基准地址与超时时间；失败抛出脱敏异常。
  ({String baseUrl, Duration timeout}) _validateRequest(
    SourceWebViewRequest request,
  ) {
    final baseUrl = request.baseUrl.trim();
    final uri = Uri.tryParse(baseUrl);
    if (baseUrl.isEmpty ||
        uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.invalidRequest,
        '网页渲染地址无效',
      );
    }
    if (request.html.isEmpty) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.invalidRequest,
        '网页内容为空',
      );
    }
    if (sourceWebViewUtf8Bytes(request.html) >
        SourceWebViewLimits.maxHtmlBytes) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.payloadTooLarge,
        '网页内容超过大小限制',
      );
    }
    final script = request.script;
    if (script != null &&
        sourceWebViewUtf8Bytes(script) > SourceWebViewLimits.maxScriptBytes) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.payloadTooLarge,
        '网页脚本超过大小限制',
      );
    }
    final timeout = request.timeout;
    if (timeout <= Duration.zero) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.invalidRequest,
        '网页渲染超时时间无效',
      );
    }
    final clamped = timeout < SourceWebViewLimits.minTimeout
        ? SourceWebViewLimits.minTimeout
        : (timeout > SourceWebViewLimits.maxTimeout
              ? SourceWebViewLimits.maxTimeout
              : timeout);
    return (baseUrl: baseUrl, timeout: clamped);
  }

  /// 解析原生返回值并校验类型与体积；不符合约定时抛出脱敏异常。
  SourceWebViewResult _parseResult(Object? raw) {
    if (raw is! Map<Object?, Object?>) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.invalidResponse,
        '网页渲染返回无效结果',
      );
    }
    final rawHtml = raw['html'];
    final rawResult = raw['result'];
    if (rawHtml is! String) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.invalidResponse,
        '网页渲染返回无效结果',
      );
    }
    final String? result;
    if (rawResult == null) {
      result = null;
    } else if (rawResult is String) {
      result = rawResult;
    } else {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.invalidResponse,
        '网页渲染返回无效结果',
      );
    }
    if (sourceWebViewUtf8Bytes(rawHtml) > SourceWebViewLimits.maxHtmlBytes) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.payloadTooLarge,
        '网页渲染结果超过大小限制',
      );
    }
    if (result != null &&
        sourceWebViewUtf8Bytes(result) > SourceWebViewLimits.maxResultBytes) {
      throw const SourceWebViewException(
        SourceWebViewErrorCode.payloadTooLarge,
        '网页脚本结果超过大小限制',
      );
    }
    return SourceWebViewResult(html: rawHtml, result: result);
  }

  /// 把平台错误码映射为固定中文消息；忽略平台原始 message 与 details。
  SourceWebViewException _mapPlatformException(String code) {
    switch (code) {
      case 'timeout':
        return const SourceWebViewException(
          SourceWebViewErrorCode.timeout,
          '网页渲染超时',
        );
      case 'payloadTooLarge':
      case 'tooLarge':
        return const SourceWebViewException(
          SourceWebViewErrorCode.payloadTooLarge,
          '网页内容超过大小限制',
        );
      case 'unavailable':
      case 'capabilityUnavailable':
        return const SourceWebViewException(
          SourceWebViewErrorCode.capabilityUnavailable,
          '网页渲染能力不可用',
        );
      case 'invalidRequest':
        return const SourceWebViewException(
          SourceWebViewErrorCode.invalidRequest,
          '网页渲染请求无效',
        );
      case 'invalidResponse':
        return const SourceWebViewException(
          SourceWebViewErrorCode.invalidResponse,
          '网页渲染返回无效结果',
        );
      case 'cancelled':
      case 'disposed':
        return const SourceWebViewException(
          SourceWebViewErrorCode.capabilityUnavailable,
          '网页渲染能力已关闭',
        );
      default:
        return const SourceWebViewException(
          SourceWebViewErrorCode.renderFailed,
          '网页渲染失败',
        );
    }
  }
}
