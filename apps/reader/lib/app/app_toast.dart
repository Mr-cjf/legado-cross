/// 全局 toast 提示：承载书源脚本 `java.toast` / `java.longToast` 的轻量浮层。
///
/// - 样式沿用深色阅读器的 `ModuPalette.toast` / `onToast` 配色；
/// - 同时最多显示 [maxVisible] 条，超出排队（上限 [maxQueued]），到点自动消失；
/// - 相同文本去重：已在显示中的条目只延长停留时间，不重复追加；
/// - 浮层包裹在 `IgnorePointer` 中，不阻塞任何交互；
/// - 仅展示文本，不写入日志或诊断，也不附加来源、URL 或凭据。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../features/reader/presentation/reader_theme.dart';

/// 一条待显示的全局提示。
class AppToastMessage {
  const AppToastMessage({
    required this.id,
    required this.text,
    required this.long,
  });

  final int id;
  final String text;
  final bool long;
}

/// 全局 toast 控制器：应用根部唯一实例，供 JS 求值器 `onToast` 回调调用。
class AppToast {
  AppToast._();

  /// 全局单例；JS 回调与 [AppToastHost] 共用同一实例。
  static final AppToast instance = AppToast._();

  /// 同时显示的最大条数。
  static const int maxVisible = 3;

  /// 排队中的最大条数（超出时丢弃最早排队的条目）。
  static const int maxQueued = 8;

  /// 单条消息最大长度（超出截断）。
  static const int maxMessageLength = 240;

  /// `java.toast` 的停留时长。
  static const Duration shortDuration = Duration(seconds: 2);

  /// `java.longToast` 的停留时长。
  static const Duration longDuration = Duration(milliseconds: 3500);

  final ValueNotifier<List<AppToastMessage>> _messages =
      ValueNotifier<List<AppToastMessage>>(const <AppToastMessage>[]);

  /// 当前显示的提示列表（不可变快照）。
  ValueListenable<List<AppToastMessage>> get messages => _messages;

  /// 当前显示的提示列表快照（同步读取）。
  List<AppToastMessage> get current => _messages.value;

  final Map<int, Timer> _timers = <int, Timer>{};
  final List<AppToastMessage> _pending = <AppToastMessage>[];
  int _nextId = 0;

  /// 供 JS 求值器 `onToast` 回调直接使用：`(message, {bool? long})`。
  static void show(String message, {bool? long}) =>
      instance.push(message, long: long == true);

  /// 追加一条提示。
  void push(String raw, {bool long = false}) {
    final text = _normalize(raw);
    if (text == null) return;

    // 去重：正在显示的同一文本只延长停留时间（长提示升级并保留 long 标记，
    // 后续短提示重复时不会把停留时长降回 shortDuration）；排队中的同一文本
    // 若本次为长提示则升级其标记，并忽略重复追加。
    for (var index = 0; index < _messages.value.length; index++) {
      final existing = _messages.value[index];
      if (existing.text == text) {
        final effectiveLong = existing.long || long;
        var target = existing;
        if (effectiveLong != existing.long) {
          target = AppToastMessage(
            id: existing.id,
            text: existing.text,
            long: effectiveLong,
          );
          final updated = <AppToastMessage>[..._messages.value];
          updated[index] = target;
          _messages.value = updated;
        }
        _restartTimer(target);
        return;
      }
    }
    for (var index = 0; index < _pending.length; index++) {
      final queued = _pending[index];
      if (queued.text != text) continue;
      if (long && !queued.long) {
        _pending[index] = AppToastMessage(
          id: queued.id,
          text: queued.text,
          long: true,
        );
      }
      return;
    }

    final message = AppToastMessage(id: _nextId++, text: text, long: long);
    if (_messages.value.length >= maxVisible) {
      if (_pending.length >= maxQueued) _pending.removeAt(0);
      _pending.add(message);
      return;
    }
    _show(message);
  }

  void _show(AppToastMessage message) {
    _messages.value = <AppToastMessage>[..._messages.value, message];
    _restartTimer(message);
  }

  void _restartTimer(AppToastMessage message, {bool? long}) {
    _timers.remove(message.id)?.cancel();
    final duration = (long ?? message.long) ? longDuration : shortDuration;
    _timers[message.id] = Timer(duration, () => _dismiss(message.id));
  }

  void _dismiss(int id) {
    _timers.remove(id)?.cancel();
    final next = _messages.value
        .where((item) => item.id != id)
        .toList(growable: false);
    if (next.length == _messages.value.length) return;
    _messages.value = next;
    if (_pending.isNotEmpty && next.length < maxVisible) {
      final promoted = _pending.removeAt(0);
      _show(promoted);
    }
  }

  /// 清空所有提示与计时器（测试或运行时重置用）。
  void clear() {
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    _pending.clear();
    _nextId = 0;
    _messages.value = const <AppToastMessage>[];
  }

  /// 全局单例的完整重置：取消全部计时器、清空提示并重置编号。
  void reset() => clear();

  static String? _normalize(String raw) {
    var text = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.isEmpty) return null;
    // 按 Unicode 码点截断，避免在 UTF-16 代理对中间切开 emoji。
    final runes = text.runes.toList(growable: false);
    if (runes.length > maxMessageLength) {
      text = '${String.fromCharCodes(runes.take(maxMessageLength - 1))}…';
    }
    return text;
  }
}

/// 全局 toast 浮层：包住整棵应用子树，在底部居中显示提示，不拦截交互。
class AppToastHost extends StatefulWidget {
  const AppToastHost({super.key, required this.child});

  final Widget child;

  @override
  State<AppToastHost> createState() => _AppToastHostState();
}

class _AppToastHostState extends State<AppToastHost> {
  final AppToast _toast = AppToast.instance;

  @override
  void initState() {
    super.initState();
    _toast.messages.addListener(_onChanged);
  }

  @override
  void dispose() {
    _toast.messages.removeListener(_onChanged);
    // 全局单例在宿主卸载时取消全部在途计时器，避免测试 / 热重启残留定时器。
    _toast.clear();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final messages = _toast.current;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (messages.isNotEmpty)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: IgnorePointer(
              child: SafeArea(
                top: false,
                minimum: const EdgeInsets.fromLTRB(24, 0, 24, 32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    for (final message in messages)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: _AppToastBubble(message: message),
                      ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _AppToastBubble extends StatelessWidget {
  const _AppToastBubble({required this.message});

  final AppToastMessage message;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      label: message.text,
      child: Material(
        color: ModuPalette.toast,
        elevation: 6,
        shadowColor: const Color(0x55000000),
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Text(
              message.text,
              textAlign: TextAlign.center,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: ModuPalette.onToast,
                fontSize: 14,
                height: 1.35,
                fontFamilyFallback: kShelfSansFallback,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
