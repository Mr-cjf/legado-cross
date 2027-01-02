/// Legado `java.refreshBookInfo` / `refreshToc` / `refreshContent` /
/// `refreshBookUrl` 宿主刷新回调桥。
///
/// 契约（当前实现策略，非上游源码复制）：
/// - 四个成员始终注入 `java` 对象：未注入宿主刷新回调 [host] 时，调用上报
///   `E_CAPABILITY_UNSUPPORTED`（成员名固定为对应方法名）并返回 null，不
///   伪造刷新成功、不触碰任何存储。
/// - 注入 [host] 时，调用只把刷新目标（[JsRefreshTarget]）交给宿主，脚本侧
///   固定返回 null；宿主回调同步抛出的异常与返回的异步失败都被吞掉，不把
///   宿主异常文本带入 JS，也不改变本次求值结果。
/// - 回调在本次求值的执行上下文中同步触发（不等待宿主异步完成，避免脚本
///   求值因宿主刷新而挂起）；执行已停止时不再触发。
/// - 诊断只通过 `onError` 上报 `(错误码, 固定成员名)`，不含参数或宿主信息。
library;

import 'dart:async';

import '../contracts/rule_engine.dart';
import 'js_execution_context.dart';

/// 宿主刷新目标。
enum JsRefreshTarget {
  /// 刷新当前书籍信息（`refreshBookInfo`）。
  bookInfo,

  /// 刷新当前书籍目录（`refreshToc`）。
  toc,

  /// 刷新当前章节正文（`refreshContent`）。
  content,

  /// 刷新当前书籍地址（`refreshBookUrl`）。
  bookUrl,
}

/// 宿主刷新回调：由宿主（如 AppRuntime / 阅读页）按当前书籍装配注入。
typedef JsRefreshHost = FutureOr<void> Function(JsRefreshTarget target);

/// 构造 `java` 对象上可合并的刷新成员表。
Map<String, dynamic> buildJsRefreshBridge({
  required JsExecutionContext execution,
  required void Function(String code, String member) onError,
  JsRefreshHost? host,
}) {
  final bridge = <String, dynamic>{};

  void register(String member, JsRefreshTarget target) {
    bridge[member] = ([dynamic arg0, dynamic arg1, dynamic arg2, dynamic arg3]) {
      if (!execution.isActive) return null;
      if (host == null) {
        onError(RuleDiagnosticCode.capabilityUnsupported, member);
        return null;
      }
      try {
        final result = host(target);
        if (result is Future<void>) {
          // 宿主刷新异步执行：失败不影响脚本，不把异常文本带入 JS。
          result.catchError((Object _) {});
        }
      } catch (_) {
        // 宿主回调同步异常不影响脚本结果。
      }
      return null;
    };
  }

  register('refreshBookInfo', JsRefreshTarget.bookInfo);
  register('refreshToc', JsRefreshTarget.toc);
  register('refreshContent', JsRefreshTarget.content);
  register('refreshBookUrl', JsRefreshTarget.bookUrl);
  return bridge;
}
