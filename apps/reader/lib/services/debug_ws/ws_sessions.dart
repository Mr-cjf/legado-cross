/// 调试 WebSocket 会话：首消息认证、书源调试、订阅源调试与搜索（兼容规范第 3 节）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import '../../core/legado_core.dart';
import 'debug_ws_config.dart';
import 'ws_protocol.dart';

/// 单个 WebSocket 连接的公共生命周期：认证超时、首消息解析、消息大小限制、
/// 心跳设置与关闭清理。
///
/// 子类只需实现 [onFirstMessage]；连接断开或关闭时 [onRelease] 会被调用，
/// 用于中断调试流 / 释放通道。
abstract class WsSession {
  WsSession({required this.socket, required this.config}) {
    _authTimer = Timer(config.authTimeout, () {
      if (!_authenticated && !_closed) {
        close(WebSocketStatus.policyViolation, wsCloseReasonAuthTimeout);
      }
    });
    socket.listen(
      _handleMessage,
      onDone: _handleRemoteDone,
      onError: (Object _) => _handleRemoteDone(),
    );
  }

  final WebSocket socket;
  final DebugWsConfig config;

  Timer? _authTimer;
  bool _authenticated = false;
  bool _closed = false;

  /// 连接是否已关闭（本地关闭或远端断开）。
  bool get isClosed => _closed;

  /// 发送文本消息；连接已关闭时忽略。
  bool sendText(String text) {
    if (_closed) return false;
    try {
      socket.add(text);
      return true;
    } catch (_) {
      close(
        WebSocketStatus.internalServerError,
        wsCloseReasonDebugConnectionError,
      );
      return false;
    }
  }

  /// 发送一条文本后以 1000 正常关闭。
  void sendAndClose(String text, String reason) {
    if (_closed) return;
    sendText(text);
    close(WebSocketStatus.normalClosure, reason);
  }

  /// 以指定关闭码关闭连接并释放资源（幂等）。
  void close(int code, String reason) {
    if (_closed) return;
    _closed = true;
    _release();
    try {
      unawaited(socket.close(code, reason));
    } catch (_) {
      // 连接可能已被远端关闭。
    }
  }

  void _release() {
    _authTimer?.cancel();
    _authTimer = null;
    try {
      socket.pingInterval = null;
    } catch (_) {
      // 连接可能已被远端关闭。
    }
    onRelease();
  }

  void _handleRemoteDone() {
    if (_closed) return;
    _closed = true;
    _release();
    try {
      // 对端发起关闭时补完关闭握手，确保底层 sink 的 done 完成以释放服务端名额。
      unawaited(socket.close(WebSocketStatus.normalClosure));
    } catch (_) {
      // 连接可能已完全关闭。
    }
  }

  void _handleMessage(dynamic data) {
    if (_closed) return;
    if (_exceedsMaxMessageBytes(data)) {
      close(WebSocketStatus.messageTooBig, wsCloseReasonMessageTooLarge);
      return;
    }
    if (_authenticated) return;
    if (data is! String) {
      close(WebSocketStatus.policyViolation, wsCloseReasonAuthFormatError);
      return;
    }
    final message = parseWsMessageObject(data);
    if (message == null) {
      close(WebSocketStatus.policyViolation, wsCloseReasonAuthFormatError);
      return;
    }
    _authTimer?.cancel();
    _authTimer = null;
    _authenticated = true;
    _applyHeartbeat();
    onFirstMessage(message);
  }

  /// 认证/首消息成功后为所有路由统一启用服务端 ping 保活。
  void _applyHeartbeat() {
    try {
      socket.pingInterval = config.heartbeatInterval;
    } catch (_) {
      // 连接可能已被远端关闭。
    }
  }

  bool _exceedsMaxMessageBytes(dynamic data) {
    final max = config.maxMessageBytes;
    if (data is String) return utf8.encode(data).length > max;
    if (data is List<int>) return data.length > max;
    return false;
  }

  /// 首条消息通过 JSON 格式校验后调用（每条连接仅调用一次）。
  void onFirstMessage(Map<String, String?> message);

  /// 释放会话持有的资源；连接关闭或远端断开时调用。
  void onRelease() {}
}

/// `/bookSourceDebug` 会话：消费 [SourceDebugger.debug] 事件流并逐行推送日志。
class BookSourceDebugSession extends WsSession {
  BookSourceDebugSession({
    required super.socket,
    required super.config,
    required this.services,
  });

  final AppServices services;

  StreamSubscription<DebugEvent>? _debugSubscription;
  Completer<void>? _debugDone;

  @override
  void onFirstMessage(Map<String, String?> message) {
    final tag = message['tag'];
    final key = message['key'];
    if (isBlank(tag) || isBlank(key)) {
      sendAndClose(wsInputEmptyMessage, wsCloseReasonDebugFinished);
      return;
    }
    unawaited(_startDebug(tag!, key!));
  }

  Future<void> _startDebug(String tag, String key) async {
    try {
      final source = await services.repository.getByUrl(tag);
      if (isClosed) return;
      if (source == null) {
        sendAndClose(wsBookSourceNotFoundMessage, wsCloseReasonDebugFinished);
        return;
      }
      final Stream<DebugEvent> stream;
      try {
        stream = services.debugger.debug(bookSourceUrl: tag, key: key);
      } on DebugChannelBusyException {
        sendAndClose(debugChannelBusyMessage, wsCloseReasonDebugFinished);
        return;
      }
      if (isClosed) {
        // 连接在开始调试后立即断开：订阅后立刻取消以释放通道。
        final subscription = stream.listen((_) {});
        unawaited(subscription.cancel());
        return;
      }
      final done = Completer<void>();
      _debugDone = done;
      _debugSubscription = stream.listen(
        _handleDebugEvent,
        onError: (Object _, StackTrace _) {
          close(WebSocketStatus.internalServerError, wsCloseReasonDebugFailed);
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
        cancelOnError: false,
      );
      await done.future;
      if (!isClosed) {
        close(WebSocketStatus.normalClosure, wsCloseReasonDebugFinished);
      }
    } catch (_) {
      if (!isClosed) {
        close(WebSocketStatus.internalServerError, wsCloseReasonDebugFailed);
      }
    }
  }

  void _handleDebugEvent(DebugEvent event) {
    if (isClosed) return;
    final state = event.state;
    if (state != null) {
      // 中间态 10/20/30/40 不发送；终态 1000 / -1 发送对应日志后关闭。
      if (state == SourceDebugger.stateDone ||
          state == SourceDebugger.stateError) {
        close(WebSocketStatus.normalClosure, wsCloseReasonDebugFinished);
      }
      return;
    }
    final text = event.text;
    if (text == null) return;
    sendText(HttpLogSanitizer.redactBody(text));
  }

  @override
  void onRelease() {
    final subscription = _debugSubscription;
    _debugSubscription = null;
    if (subscription != null) {
      unawaited(subscription.cancel());
    }
    final done = _debugDone;
    _debugDone = null;
    if (done != null && !done.isCompleted) done.complete();
  }
}

/// `/rssSourceDebug` 会话。
///
/// 核心层暂未提供订阅源仓库，认证与首消息校验后统一按“订阅源不存在”结束。
class RssSourceDebugSession extends WsSession {
  RssSourceDebugSession({required super.socket, required super.config});

  @override
  void onFirstMessage(Map<String, String?> message) {
    final tag = message['tag'];
    if (isBlank(tag)) {
      sendAndClose(wsInputEmptyMessage, wsCloseReasonDebugFinished);
      return;
    }
    sendAndClose(wsRssSourceNotFoundMessage, wsCloseReasonDebugFinished);
  }
}

/// `/searchBook` 会话：对全部启用书源执行搜索并返回 SearchBook 数组 JSON。
///
/// 多书源搜索按 [DebugWsConfig.searchConcurrency] 限流并发，单源受
/// [DebugWsConfig.searchSourceTimeout] 约束；单源失败或超时只跳过该源。
class BookSearchSession extends WsSession {
  BookSearchSession({
    required super.socket,
    required super.config,
    required this.services,
  });

  final AppServices services;

  @override
  void onFirstMessage(Map<String, String?> message) {
    final key = message['key'];
    if (isBlank(key)) {
      sendAndClose(wsInputEmptyMessage, wsCloseReasonSearchFinished);
      return;
    }
    unawaited(_startSearch(key!));
  }

  Future<void> _startSearch(String key) async {
    try {
      final sources = await services.repository.getAll();
      final enabled = sources.where((s) => s.enabled).toList(growable: false);
      final perSource = List<List<Map<String, String>>>.filled(
        enabled.length,
        const <Map<String, String>>[],
      );
      var nextIndex = 0;

      Future<void> worker() async {
        while (!isClosed) {
          final index = nextIndex++;
          if (index >= enabled.length) return;
          final source = enabled[index];
          try {
            final books = await services.parser
                .search(source, key)
                .timeout(config.searchSourceTimeout);
            perSource[index] = books
                .map(
                  (book) =>
                      searchBookToJson(book, originUrl: source.bookSourceUrl),
                )
                .toList(growable: false);
          } catch (_) {
            // 单个书源失败或超时不影响其他书源。
            perSource[index] = const <Map<String, String>>[];
          }
        }
      }

      final concurrency = enabled.length < config.searchConcurrency
          ? enabled.length
          : config.searchConcurrency;
      await Future.wait<void>(<Future<void>>[
        for (var i = 0; i < concurrency; i++) worker(),
      ]);
      if (isClosed) return;
      final results = <Map<String, String>>[
        for (final entries in perSource) ...entries,
      ];
      sendAndClose(jsonEncode(results), wsCloseReasonSearchFinished);
    } catch (error) {
      developer.log(
        '调试 WebSocket /searchBook 异常',
        name: 'debug_ws',
        error: error,
      );
      if (!isClosed) {
        close(WebSocketStatus.internalServerError, wsCloseReasonSearchFailed);
      }
    }
  }
}

/// 将 [SearchBook] 转为 WebSocket 搜索结果的 JSON 字段。
///
/// [SearchBook.origin] 为书源唯一键（同址异名书源为内部键），对外协议字段
/// `origin` 应为书源地址；提供 [originUrl] 时覆盖输出，`originName` 原样保留。
Map<String, String> searchBookToJson(SearchBook book, {String? originUrl}) =>
    <String, String>{
      'name': book.name,
      'author': book.author,
      'bookUrl': book.bookUrl,
      'intro': book.intro,
      'kind': book.kind,
      'lastChapter': book.lastChapter,
      'updateTime': book.updateTime,
      'coverUrl': book.coverUrl,
      'wordCount': book.wordCount,
      'origin': originUrl ?? book.origin,
      'originName': book.originName,
    };
