import 'dart:async';
import 'dart:collection';
import 'dart:io'
    show
        FileSystemException,
        HttpException,
        OSError,
        Platform,
        SocketException,
        TlsException;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show FlutterError, FlutterErrorDetails, FlutterExceptionHandler;
import 'package:flutter/widgets.dart';

import '../core/logging/app_logger.dart';
import '../core/logging/log_event.dart';

/// `ErrorWidget` 安全占位的固定文案（不含异常文本、堆栈、URL 或路径）。
///
/// 与 `docs/design/modu-ui-handoff/local-diagnostics/README.md`（P0 设计提案）
/// 中的「局部异常」占位一致。
const String safeErrorPlaceholderText = '这部分内容暂时无法显示';

/// 渲染期局部异常的安全占位。
///
/// 不读取主题、媒体查询、路由或异常详情，自带文字方向，只显示固定文案
/// [safeErrorPlaceholderText]；异常原文、堆栈、路径不进入组件树。
class SafeErrorPlaceholder extends StatelessWidget {
  const SafeErrorPlaceholder({super.key});

  @override
  Widget build(BuildContext context) {
    return const Directionality(
      textDirection: TextDirection.ltr,
      child: ColoredBox(
        color: Color(0xFFF6F3EC),
        child: Center(
          child: Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              safeErrorPlaceholderText,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Color(0xFF1F3B2F),
                fontSize: 14,
                fontWeight: FontWeight.w400,
                decoration: TextDecoration.none,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 契约 6.6：全局异常 → `errorCategory`。
///
/// 只依据固定异常类型与结构化错误码（`SocketException.osError` /
/// `FileSystemException.osError` 的 `errorCode`）判定，绝不读取异常 message、
/// `toString()` 或堆栈文本做关键词分类。无法判定或映射失败时为
/// `LogErrorCategory.unknown`。
///
/// [operatingSystem] 仅供按端验证结构化错误码表（`windows` / `macos` / `ios` /
/// `linux` / `android`）；缺省取 [Platform.operatingSystem]。
LogErrorCategory classifyErrorCategory(
  Object? error, {
  String? operatingSystem,
}) {
  if (error == null) return LogErrorCategory.unknown;
  if (error is TimeoutException) return LogErrorCategory.timeout;
  // HandshakeException 是 TlsException 的子类，一并归 tls。
  if (error is TlsException) return LogErrorCategory.tls;
  if (error is HttpException) return LogErrorCategory.http;
  if (error is SocketException) {
    return _classifySocket(error, _osFamily(operatingSystem));
  }
  if (error is FormatException) return LogErrorCategory.parse;
  if (error is FileSystemException) {
    return _classifyFileSystem(error, _osFamily(operatingSystem));
  }
  // StateError / ArgumentError / TypeError / RangeError 及其他未知类型。
  return LogErrorCategory.unknown;
}

enum _OsFamily { windows, darwin, linux, other }

_OsFamily _osFamily(String? operatingSystem) {
  final name = operatingSystem ?? Platform.operatingSystem;
  return switch (name) {
    'windows' => _OsFamily.windows,
    'macos' || 'ios' => _OsFamily.darwin,
    'linux' || 'android' => _OsFamily.linux,
    _ => _OsFamily.other,
  };
}

/// `SocketException`：默认 `connection`；仅当结构化 `osError.errorCode` 命中
/// 内置错误码表时细分 refused / unreachable / reset。
LogErrorCategory _classifySocket(SocketException error, _OsFamily os) {
  final OSError? osError = error.osError;
  final int? code = osError?.errorCode;
  if (code != null) {
    final LogErrorCategory? byCode = switch (os) {
      _OsFamily.windows => switch (code) {
        10061 || 1225 => LogErrorCategory.refused,
        10051 || 10065 => LogErrorCategory.unreachable,
        10054 => LogErrorCategory.reset,
        _ => null,
      },
      _OsFamily.darwin => switch (code) {
        61 => LogErrorCategory.refused,
        51 || 65 => LogErrorCategory.unreachable,
        54 => LogErrorCategory.reset,
        _ => null,
      },
      _OsFamily.linux => switch (code) {
        111 => LogErrorCategory.refused,
        101 || 113 => LogErrorCategory.unreachable,
        104 => LogErrorCategory.reset,
        _ => null,
      },
      _OsFamily.other => null,
    };
    if (byCode != null) return byCode;
  }
  return LogErrorCategory.connection;
}

/// `FileSystemException`：默认 `storage`；仅当结构化错误码判定为权限拒绝时
/// `permission`。
LogErrorCategory _classifyFileSystem(FileSystemException error, _OsFamily os) {
  final OSError? osError = error.osError;
  final int? code = osError?.errorCode;
  if (code != null) {
    final bool permissionDenied = switch (os) {
      _OsFamily.windows => code == 5 || code == 1314,
      _OsFamily.darwin || _OsFamily.linux => code == 1 || code == 13,
      _OsFamily.other => false,
    };
    if (permissionDenied) return LogErrorCategory.permission;
  }
  return LogErrorCategory.storage;
}

/// 最近一次已记录异常的身份信息（仅用于去重，不落盘、不导出）。
class _SeenError {
  const _SeenError(this.error, this.stack, this.stackText);

  final Object? error;
  final StackTrace? stack;
  final String? stackText;
}

/// 全局异常捕获：四个钩子的安装/包装入口（P1 · B7）。
///
/// 契约（`docs/versions/local-diagnostics/event-contract.md` §6.5、§6.6、
/// §14）：
/// - `FlutterError.onError`：记录 `UNHANDLED_ERROR` / `error` 后链式调用原回调；
/// - `PlatformDispatcher.instance.onError`：记录 `UNHANDLED_ERROR` / `fatal` 后
///   链式调用原回调并原样返回其结果（原回调为空时返回 `false`，不吞异常）；
/// - `runZonedGuarded`（[runGuarded]）：记录 `UNHANDLED_ERROR` / `fatal` 后调用
///   调用方传入的原 `onError`；未传入时转发给父 Zone，保持未捕获语义；
/// - `ErrorWidget.builder`：只渲染固定安全占位 [SafeErrorPlaceholder]，
///   **不产生事件**（该错误由 `FlutterError.onError` 记录并去重）。
///
/// 去重：同一错误对象（identity）且同一栈（identity 或文本相同）只记录一条，
/// 去重窗口为最近 [dedupeWindow] 条记录；不同错误对象不会合并。分类只依据
/// 异常类型与结构化错误码，不读取 message/堆栈文本（[classifyErrorCategory]）。
///
/// 防重入与容错：`logger.emit` 期间再次进入任一钩子会被直接忽略；事件构造、
/// 分类与 logger 抛出的任何异常都被吞掉，不改变原错误处理语义（原回调仍按原
/// 约定调用，返回值/异常传播保持原样）。
///
/// 用法（B9 入口改造）：
/// ```dart
/// void main() {
///   final capture = GlobalErrorCapture(); // 首帧后由 logging_bootstrap 注入 logger
///   capture.runGuarded(() {
///     WidgetsFlutterBinding.ensureInitialized();
///     capture.install();
///     runApp(const _BootstrapApp());
///   });
/// }
/// ```
/// 注意：`WidgetsFlutterBinding.ensureInitialized()` 必须与 `runApp` 在同一
/// Zone 内调用（否则 debug 下 `BindingBase.debugCheckZone` 会报 Zone mismatch），
/// 因此把 `ensureInitialized`、[install] 与 `runApp` 都放进 [runGuarded] 的
/// body；钩子在 `ensureInitialized()` 之后、`runApp` 之前安装。安装阶段不读
/// 磁盘、不启用落盘、不写任何文件。[install] 幂等；首帧后可直接替换 [logger]
/// （默认 [NoopLogger.instance]，未注入时所有记录都是空操作）。
class GlobalErrorCapture {
  GlobalErrorCapture({
    this.logger = NoopLogger.instance,
    DateTime Function()? now,
    this.dedupeWindow = defaultDedupeWindow,
  }) : assert(dedupeWindow > 0),
       _now = now ?? DateTime.now;

  /// 去重窗口默认值：保留最近 64 条已记录异常的身份。
  static const int defaultDedupeWindow = 64;

  /// 去重窗口：最近 [dedupeWindow] 条已记录异常参与去重。
  final int dedupeWindow;

  final DateTime Function() _now;

  /// 当前注入的日志记录器；默认 [NoopLogger.instance]。
  ///
  /// 首帧后可由 `logging_bootstrap` 替换为真实记录器（或早期缓存转发器）。
  AppLogger logger;

  bool _installed = false;
  bool _recording = false;
  final ListQueue<_SeenError> _seen = ListQueue<_SeenError>();

  FlutterExceptionHandler? _originalFlutterOnError;
  ui.ErrorCallback? _originalPlatformOnError;
  ErrorWidgetBuilder? _originalErrorWidgetBuilder;

  late final FlutterExceptionHandler _flutterErrorHandler = _onFlutterError;
  late final ui.ErrorCallback _platformErrorHandler = _onPlatformError;
  late final ErrorWidgetBuilder _errorWidgetBuilder = _buildSafeErrorWidget;

  /// 四个钩子是否已由本实例安装。
  bool get isInstalled => _installed;

  /// 安装 `FlutterError.onError`、`PlatformDispatcher.instance.onError` 与
  /// `ErrorWidget.builder` 三个钩子，并保存原回调用于链式转发。
  ///
  /// 只保存/替换内存中的回调，不做任何 I/O。重复调用幂等；与
  /// [runGuarded]（`runZonedGuarded`）合起来即契约第 14 节的四个钩子。
  void install() {
    if (_installed) return;
    _installed = true;
    _originalFlutterOnError = FlutterError.onError;
    FlutterError.onError = _flutterErrorHandler;
    _originalPlatformOnError = ui.PlatformDispatcher.instance.onError;
    ui.PlatformDispatcher.instance.onError = _platformErrorHandler;
    _originalErrorWidgetBuilder = ErrorWidget.builder;
    ErrorWidget.builder = _errorWidgetBuilder;
  }

  /// 撤销本实例安装的钩子并还原安装时的原回调（测试/卸载用）。
  ///
  /// 仅当当前钩子仍是本实例安装的处理器时才还原，不覆盖后来链上的其它处理器。
  void restore() {
    if (!_installed) return;
    _installed = false;
    if (FlutterError.onError == _flutterErrorHandler) {
      FlutterError.onError = _originalFlutterOnError;
    }
    if (ui.PlatformDispatcher.instance.onError == _platformErrorHandler) {
      ui.PlatformDispatcher.instance.onError = _originalPlatformOnError;
    }
    final originalBuilder = _originalErrorWidgetBuilder;
    if (originalBuilder != null && ErrorWidget.builder == _errorWidgetBuilder) {
      ErrorWidget.builder = originalBuilder;
    }
    _originalFlutterOnError = null;
    _originalPlatformOnError = null;
    _originalErrorWidgetBuilder = null;
  }

  /// 在受保护的 Zone 中运行 [body]（包装 `runZonedGuarded`）。
  ///
  /// Zone 内未捕获的异步异常记录为 `UNHANDLED_ERROR` / `fatal`，随后按原约定
  /// 处理：传入 [onError] 时调用它；未传入时通过 `Zone.current` 转发给父 Zone
  /// 的未捕获处理器（不吞异常、不改变退出/上报行为）。返回值与 `runZonedGuarded`
  /// 一致；body 同步抛错同样进入 onError。
  ///
  /// 需要先调用 [install]（或按类注释把 `ensureInitialized`、[install] 与
  /// `runApp` 放进 body）。
  R? runGuarded<R>(
    R Function() body, {
    void Function(Object error, StackTrace stack)? onError,
  }) {
    return runZonedGuarded<R>(
      body,
      (Object error, StackTrace stack) =>
          _handleZoneError(error, stack, onError),
    );
  }

  void _onFlutterError(FlutterErrorDetails details) {
    // 防重入：记录期间（logger.emit 同步重入）直接忽略，不再重复调用原回调。
    if (_recording) return;
    _record(details.exception, details.stack, LogLevel.error);
    // 链式调用原处理（如 FlutterError.presentError）；原回调抛错按原语义传播。
    _originalFlutterOnError?.call(details);
  }

  bool _onPlatformError(Object error, StackTrace stack) {
    // 防重入：记录期间同步重入直接返回 false，不递归调用原回调。
    if (_recording) return false;
    _record(error, stack, LogLevel.fatal);
    final original = _originalPlatformOnError;
    if (original == null) return false;
    // 原样返回原回调的结果，不因记录成功而改变引擎行为。
    return original(error, stack);
  }

  void _handleZoneError(
    Object error,
    StackTrace stack,
    void Function(Object error, StackTrace stack)? originalOnError,
  ) {
    if (_recording) return;
    _record(error, stack, LogLevel.fatal);
    if (originalOnError != null) {
      originalOnError(error, stack);
    } else {
      // 未提供原 onError：转发给父 Zone，保持“未捕获异常”的原有语义。
      Zone.current.handleUncaughtError(error, stack);
    }
  }

  /// 构造并提交一条 `UNHANDLED_ERROR`；失败不外抛，log level 由钩子决定。
  void _record(Object? error, StackTrace? stack, LogLevel level) {
    if (_recording) return;
    final String? stackText = _safeStackText(stack);
    if (_isDuplicate(error, stack, stackText)) return;
    // 先登记身份再去重窗口，保证 logger 失败或重入时同一错误也不会被重复记录。
    _remember(error, stack, stackText);
    _recording = true;
    try {
      final event = LogEvent.unhandledError(
        level: level,
        errorCategory: classifyErrorCategory(error),
        timestamp: _now(),
      );
      logger.emit(event);
    } on Object {
      // 捕获/记录内部任何失败都被吞掉：不影响原错误处理，也不递归上报。
    } finally {
      _recording = false;
    }
  }

  bool _isDuplicate(Object? error, StackTrace? stack, String? stackText) {
    for (final seen in _seen) {
      if (!identical(seen.error, error)) continue;
      if (identical(seen.stack, stack)) return true;
      if (seen.stackText == stackText) return true;
    }
    return false;
  }

  void _remember(Object? error, StackTrace? stack, String? stackText) {
    while (_seen.length >= dedupeWindow) {
      _seen.removeFirst();
    }
    _seen.addLast(_SeenError(error, stack, stackText));
  }

  /// 仅用于身份比较的栈文本；不写入事件。自定义 StackTrace 的 toString 抛错时
  /// 视为空，不影响主流程。
  String? _safeStackText(StackTrace? stack) {
    if (stack == null) return null;
    try {
      return stack.toString();
    } on Object {
      return null;
    }
  }

  /// `ErrorWidget.builder` 的安全占位：忽略 `details`，不产生事件。
  Widget _buildSafeErrorWidget(FlutterErrorDetails details) {
    return const SafeErrorPlaceholder();
  }
}
