import 'package:flutter/foundation.dart';

/// MCP 活动快照：供 App 展示「最近有 Agent 活动／正在调试」。
///
/// 不可变值对象；字段相同的快照视为相等，[McpActivityTracker] 据此去重通知。
@immutable
class McpActivitySnapshot {
  const McpActivitySnapshot({
    this.activeSessions = 0,
    this.activeCalls = 0,
    this.lastToolName,
    this.lastActivity,
    this.debugging = false,
    this.lastToolSucceeded,
    this.lastFailedTool,
  });

  /// 当前活跃会话数。
  final int activeSessions;

  /// 当前进行中的工具调用数。
  final int activeCalls;

  /// 最近一次调用的工具名。
  final String? lastToolName;

  /// 最近一次活动时间。
  final DateTime? lastActivity;

  /// 是否存在调试类工具（`debug_source` 等）正在进行。
  final bool debugging;

  /// 最近一次结束的工具调用是否成功；尚无调用结束时为 null。
  final bool? lastToolSucceeded;

  /// 最近一次以失败结束的工具调用名；尚无失败时为 null。
  final String? lastFailedTool;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is McpActivitySnapshot &&
          other.activeSessions == activeSessions &&
          other.activeCalls == activeCalls &&
          other.lastToolName == lastToolName &&
          other.lastActivity == lastActivity &&
          other.debugging == debugging &&
          other.lastToolSucceeded == lastToolSucceeded &&
          other.lastFailedTool == lastFailedTool;

  @override
  int get hashCode => Object.hash(
    activeSessions,
    activeCalls,
    lastToolName,
    lastActivity,
    debugging,
    lastToolSucceeded,
    lastFailedTool,
  );

  @override
  String toString() =>
      'McpActivitySnapshot(activeSessions: $activeSessions, '
      'activeCalls: $activeCalls, lastToolName: $lastToolName, '
      'lastActivity: $lastActivity, debugging: $debugging, '
      'lastToolSucceeded: $lastToolSucceeded, '
      'lastFailedTool: $lastFailedTool)';
}

/// 工具调用凭据：[McpActivityTracker.beginToolCall] 返回，
/// 调用结束时原样交回 [McpActivityTracker.endToolCall]。
class ToolActivity {
  ToolActivity._(this.toolName);

  /// 工具名。
  final String toolName;

  @override
  String toString() => 'ToolActivity($toolName)';
}

/// 轻量 MCP 活动跟踪器（无第三方依赖）。
///
/// 记录会话与工具调用的生命周期，并以 [ValueListenable] 暴露快照；
/// 状态未变化时不产生通知（依赖 [McpActivitySnapshot] 的值相等）。
class McpActivityTracker {
  McpActivityTracker({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final ValueNotifier<McpActivitySnapshot> _notifier =
      ValueNotifier<McpActivitySnapshot>(const McpActivitySnapshot());
  final Set<String> _sessions = <String>{};
  final Map<ToolActivity, bool> _calls = <ToolActivity, bool>{};
  bool? _lastToolSucceeded;
  String? _lastFailedTool;

  /// 当前快照（只读监听）。
  ValueListenable<McpActivitySnapshot> get snapshot => _notifier;

  /// 当前快照值。
  McpActivitySnapshot get value => _notifier.value;

  /// 标记会话建立；重复 id 不重复计数。
  void sessionOpened(String sessionId) {
    if (!_sessions.add(sessionId)) return;
    _publish(touch: true);
  }

  /// 标记会话关闭；未知 id 不产生通知。
  void sessionClosed(String sessionId) {
    if (!_sessions.remove(sessionId)) return;
    _publish(touch: true);
  }

  /// 开始一次工具调用，返回用于结束的凭据。
  ToolActivity beginToolCall(String toolName) {
    final activity = ToolActivity._(toolName);
    _calls[activity] = _isDebugTool(toolName);
    _publish(toolName: toolName, touch: true);
    return activity;
  }

  /// 结束一次工具调用（成功、失败或取消都应结束）。
  void endToolCall(ToolActivity token, {bool success = true}) {
    if (_calls.remove(token) == null) return;
    _lastToolSucceeded = success;
    if (!success) _lastFailedTool = token.toolName;
    _publish(touch: true);
  }

  /// 释放内部通知器。
  void dispose() => _notifier.dispose();

  static bool _isDebugTool(String name) {
    final normalized = name.trim().toLowerCase();
    return normalized == 'debug_source' || normalized.startsWith('debug');
  }

  void _publish({String? toolName, bool touch = false}) {
    final current = _notifier.value;
    _notifier.value = McpActivitySnapshot(
      activeSessions: _sessions.length,
      activeCalls: _calls.length,
      lastToolName: toolName ?? current.lastToolName,
      lastActivity: touch ? _clock() : current.lastActivity,
      debugging: _calls.values.any((debug) => debug),
      lastToolSucceeded: _lastToolSucceeded,
      lastFailedTool: _lastFailedTool,
    );
  }
}
