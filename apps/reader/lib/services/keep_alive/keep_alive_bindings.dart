/// 后台保活租约绑定器：把若干外部状态源映射为 [KeepAliveController] 的租约。
///
/// 每个来源在 `isActive` 为真时持有对应租约，为假时释放；来源通知变化时
/// 重新计算。绑定器不直接操作原生通道，全部经由控制器完成。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'keep_alive_controller.dart';

/// 一个租约来源：当 [isActive] 为真时持有 [lease]，并在 [listenable] 变化时重算。
class KeepAliveLeaseSource {
  const KeepAliveLeaseSource({
    required this.lease,
    required this.listenable,
    required this.isActive,
  });

  /// 租约所有者标识。
  final String lease;

  /// 变化时重新计算 [isActive] 的通知源。
  final Listenable listenable;

  /// 当前是否应当持有租约。
  final bool Function() isActive;
}

/// 把多个 [KeepAliveLeaseSource] 绑定到 [KeepAliveController]。
class KeepAliveBindings {
  KeepAliveBindings({
    required this._controller,
    required List<KeepAliveLeaseSource> sources,
  }) : _sources = List<KeepAliveLeaseSource>.unmodifiable(sources);

  final KeepAliveController _controller;
  final List<KeepAliveLeaseSource> _sources;
  final List<VoidCallback> _listeners = <VoidCallback>[];
  bool _attached = false;

  /// 是否已绑定。
  bool get attached => _attached;

  /// 绑定全部来源并立即同步一次；重复调用幂等。
  void attach() {
    if (_attached) return;
    _attached = true;
    for (final source in _sources) {
      void listener() => _sync(source);
      _listeners.add(listener);
      source.listenable.addListener(listener);
    }
    for (final source in _sources) {
      _sync(source);
    }
  }

  /// 解绑全部来源并释放对应租约；重复调用幂等。
  void detach() {
    if (!_attached) return;
    _attached = false;
    for (var i = 0; i < _sources.length; i++) {
      _sources[i].listenable.removeListener(_listeners[i]);
    }
    _listeners.clear();
    for (final source in _sources) {
      unawaited(_controller.releaseLease(source.lease));
    }
  }

  void _sync(KeepAliveLeaseSource source) {
    if (source.isActive()) {
      unawaited(_controller.acquireLease(source.lease));
    } else {
      unawaited(_controller.releaseLease(source.lease));
    }
  }
}
