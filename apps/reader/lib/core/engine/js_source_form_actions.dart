/// 书源 `loginUrl` 本地函数库的按钮动作受限会话。
///
/// 背景（已核实的兼容书源形态）：部分书源把登录界面声明为普通 `button`
/// 控件，按钮动作不是用户认证，而是调用 `loginUrl` 字段内**本地脚本函数**
/// （例如 `ipCheck()`）；`loginUi` 自身不含凭据，也不含链接。本模块只实现这
/// 一类「本地声明 + 按钮触发」的动作：不处理输入框、不接收真实登录凭据、
/// 不发起网络请求，也不执行任意脚本文本。
///
/// 三条硬边界：
/// 1. **只接受本地函数声明**：函数库源码必须先通过 [JsLibraryScope.wrap] 的
///    AST 预检（内联、非脚本 URL、有名同步函数声明、有界长度与个数），且
///    函数名不得与宿主对象/危险属性/内建对象同名（复用
///    [JsLibraryScope.hasReservedIdentifiers]）。本模块不解析、不包装任何
///    其它形态的脚本。
/// 2. **只接受字面量调用动作**：按钮动作串先做 AST 判别，必须恰好是一个
///    已声明本地函数名的调用，实参为空或**单个字符串/数字字面量**；变量、
///    成员访问、运算、条件、模板串、展开、`new`、多个语句等一律明确拒绝，
///    原始动作串绝不会被当作脚本原文交给求值器。
/// 3. **只在既有解释器边界内执行**：执行时只把「[JsLibraryScope.wrap] 生成的
///    包装代码 + JSON 编码函数名 + 已校验字面量」拼成本模块自建字符串，再经
///    一次 AST 复查（[JsSourceFormActions.isRestrictedCallExpression]）后才
///    交给既有受限求值器；本模块不改写既有默认注入表，也不放宽求解器
///    自身的长度/预算/诊断边界。会话在 [open] 时基于已校验的受限求值器
///    构造本地执行副本，只追加受限 `java.toast` 桥（见
///    [buildJsSourceFormToastBridge]）；函数体内部若触达未开放的宿主能力，
///    仍由求值器按原有错误码拒绝。
///
/// 注入面（白名单见 [JsSourceFormActions.allowedInjectedGlobals]）：只允许
/// 当前内部来源键分区的 `source` 只读快照、当前 `cache` 内存桥，以及受限
/// 消息 `java.toast`（见 [buildJsSourceFormToastBridge]）。Cookie、凭据、
/// HTTP、WebView、磁盘缓存、书源变量写回与任意 Java 反射都不在本会话能力内：
/// [JsSourceFormActions.open] 在构造期校验求值器实现为
/// [JsInterpreterEvaluator] 且其 `cookieStore` / `httpClient` / `webView` /
/// `diskCache` / `variableStore` 全部未注入，否则整体拒绝，不做降级。
/// 校验通过后只复制其内存缓存分区，并在会话级执行副本上注入受限
/// `java.toast` 回调；默认规则执行路径不会开启该桥。
///
/// 成本上限（构造期只可收紧，不可放宽到默认上限以上）：函数库长度沿用
/// [JsLibraryScope.maxLibraryLength]；动作串、字面量、动作数、触发次数、
/// 自建表达式长度、结果长度、toast 条数与长度全部有界；同一会话内不并发
/// 触发（重复点击直接拒绝）。
library;

import 'dart:convert';

import 'package:js_interpreter/js_interpreter.dart';

import '../contracts/rule_engine.dart';
import 'js_evaluator.dart';
import 'js_interpreter_evaluator.dart';
import 'js_library_scope.dart';

/// 按钮动作会话的拒绝/失败原因（编程判别用，文案仅作调试）。
enum JsSourceFormActionError {
  /// 函数库源码为空（或只有注释/空白，没有可调用声明）。
  emptyLibrary,

  /// 函数库源码未通过 [JsLibraryScope.wrap] 预检。
  libraryRejected,

  /// 函数库声明了宿主对象/危险属性/内建对象名。
  reservedIdentifier,

  /// 函数库源码超出长度上限。
  oversizedLibrary,

  /// 内部来源键为空、过长或含控制字符。
  invalidSourceKey,

  /// 动作数或触发次数上限参数不合法（必须落在 1..默认上限之间）。
  invalidLimit,

  /// 求值器不是受支持实现，或它已注入 Cookie/HTTP/WebView/磁盘/变量写回。
  unsafeHost,

  /// 传入上下文的内部来源键与会话来源键不一致（防跨源分区错位）。
  sourceMismatch,

  /// 动作串不是「已声明本地函数的零参/单字面量调用」这一唯一受支持形态。
  unsupportedAction,

  /// 动作调用的函数名没有在函数库中声明。
  undeclaredFunction,

  /// 动作实参不是单个字符串/数字字面量（或字面量本身超限）。
  badArgument,

  /// 动作串超出长度上限。
  actionTooLong,

  /// 已登记动作数达到本会话上限。
  tooManyActions,

  /// 自建调用表达式超出求值器单条脚本长度上限。
  expressionTooLong,

  /// 上一次触发尚未结束（同一会话不并发执行）。
  busy,

  /// 触发次数预算已耗尽。
  triggerBudgetExhausted,

  /// 会话已释放。
  disposed,

  /// 动作索引越界或该位置没有登记成功的动作。
  unknownAction,

  /// 求值器返回了错误诊断（含其宿主桥拒绝），或执行抛出异常。
  executionFailed,

  /// 求值结果不合法（多条值、超长或含禁用字符）。
  invalidResult,
}

/// [JsSourceFormActions.open] 的结果：就绪会话或明确拒绝。
sealed class JsSourceFormActionsBuild {
  const JsSourceFormActionsBuild();
}

/// 构造成功：持有可登记/触发动作的会话。
final class JsSourceFormActionsReady extends JsSourceFormActionsBuild {
  const JsSourceFormActionsReady(this.actions);

  final JsSourceFormActions actions;
}

/// 构造被拒绝：只带回固定原因与脱敏文案（不回显函数库原文）。
final class JsSourceFormActionsRejected extends JsSourceFormActionsBuild {
  const JsSourceFormActionsRejected(this.error, this.message);

  final JsSourceFormActionError error;
  final String message;
}

/// [JsSourceFormActions.register] 的结果。
sealed class JsSourceFormActionRegistration {
  const JsSourceFormActionRegistration();
}

/// 登记成功：记录动作序号、函数名与是否带单个字面量实参。
final class JsSourceFormActionAccepted extends JsSourceFormActionRegistration {
  const JsSourceFormActionAccepted({
    required this.index,
    required this.name,
    required this.hasLiteralArgument,
  });

  final int index;
  final String name;
  final bool hasLiteralArgument;
}

/// 登记被拒绝：原因固定，文案不回显原始动作串。
final class JsSourceFormActionRegisterRejected
    extends JsSourceFormActionRegistration {
  const JsSourceFormActionRegisterRejected(this.error, this.message);

  final JsSourceFormActionError error;
  final String message;
}

/// 一次按钮动作触发的执行结果。
class JsSourceFormActionResult {
  const JsSourceFormActionResult._({
    required this.error,
    required this.message,
    required this.value,
  });

  const JsSourceFormActionResult.ok(String value)
    : this._(error: null, message: '动作已完成', value: value);

  const JsSourceFormActionResult.failed(
    JsSourceFormActionError error,
    String message,
  ) : this._(error: error, message: message, value: null);

  /// 失败原因；成功时为 null。
  final JsSourceFormActionError? error;

  /// 脱敏摘要（失败时固定文案，不回显脚本、URL 或异常原文）。
  final String message;

  /// 动作函数的返回值文本（可能为空串）；失败时为 null。
  final String? value;

  /// 是否执行成功。
  bool get ok => error == null;
}

/// 单条已登记动作的不可变计划：函数名 + 已校验字面量文本。
class _PlannedAction {
  const _PlannedAction({required this.name, required this.literal});

  final String name;

  /// 已规范化的字面量文本（字符串为 JSON 双引号串，数字为十进制文本）；
  /// 零参调用为 null。
  final String? literal;
}

/// 书源 `loginUrl` 本地函数的按钮动作受限会话。
///
/// 生命周期：一个会话绑定一个内部来源键与一次函数库声明快照；来源切换时应
/// 释放旧会话并重新 [JsSourceFormActions.open]（[JsSourceFormActions.dispose]），
/// 不允许复用跨源动作计划。
class JsSourceFormActions {
  JsSourceFormActions._({
    required this.sourceKey,
    required this.maxActions,
    required this.maxTriggers,
    required this._evaluator,
    required this._context,
    required this._scopedCode,
    required this._declaredNames,
    this._onToast,
  }) {
    // 表单本地执行副本：只继承已校验求值器的内存缓存分区，并注入受限
    // `java.toast` 桥。Cookie/HTTP/WebView/磁盘缓存/变量写回一律不传（null），
    // 与 [isRestrictedHostEvaluator] 的校验结果保持一致；默认规则执行路径不受影响。
    _executionEvaluator = JsInterpreterEvaluator(
      jsHostCache: _evaluator.jsHostCache,
      sourceFormToast: _emitToast,
    );
  }

  /// 函数库源码的最大长度（与受限求值器单条脚本上限一致）。
  static const int maxLibraryLength = JsLibraryScope.maxLibraryLength;

  /// 单条动作串的最大长度（字符）。
  static const int maxActionLength = 512;

  /// 单个字符串/数字字面量实参的最大长度（字符）。
  static const int maxArgumentLength = 512;

  /// 单次会话默认最多登记的动作个数。
  static const int defaultMaxActions = 16;

  /// 单次会话默认最多触发次数（含失败触发）。
  static const int defaultMaxTriggers = 16;

  /// 内部来源键的最大长度（字符）。
  static const int maxSourceKeyLength = 256;

  /// 动作返回值的最大长度（字符）。
  static const int maxResultLength = 4096;

  /// 单条 toast 消息的最大长度（字符）。
  static const int maxToastLength = 200;

  /// 单次会话最多呈现的 toast 条数。
  static const int maxToasts = 8;

  /// 本会话允许的宿主注入成员白名单（其余一律不注入、不构造）；其中
  /// `toast` 指注入到 `java` 上的受限消息函数，仅在会话级执行副本上存在。
  static const Set<String> allowedInjectedGlobals = <String>{
    'source',
    'cache',
    'toast',
  };

  /// 十进制数字字面量文本（拒绝十六进制、前导零、NaN 与 Infinity）。
  static final RegExp _decimalLiteralPattern = RegExp(
    r'^(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?$',
  );

  /// 绑定会话的内部来源键（与 `cache` 分区、`sourceKey` 全局一致）。
  final String sourceKey;

  /// 本会话允许登记的动作数上限。
  final int maxActions;

  /// 本会话允许的触发次数上限。
  final int maxTriggers;

  final JsInterpreterEvaluator _evaluator;
  final RuleContext _context;
  final String _scopedCode;
  final Set<String> _declaredNames;
  final void Function(String message)? _onToast;
  late final JsInterpreterEvaluator _executionEvaluator;
  final List<_PlannedAction> _actions = <_PlannedAction>[];
  final Set<String> _emittedToasts = <String>{};
  int _triggers = 0;
  bool _busy = false;
  bool _disposed = false;

  /// 已登记成功的动作个数。
  int get actionCount => _actions.length;

  /// 已登记动作的函数名（按登记顺序）。
  List<String> get actionNames =>
      List<String>.unmodifiable(_actions.map((item) => item.name));

  /// 已消耗的触发次数。
  int get triggerCount => _triggers;

  /// 会话是否已释放。
  bool get isDisposed => _disposed;

  /// 打开受限动作会话。
  ///
  /// 构造期只做静态校验与 AST 预检，不执行任何脚本、不联网、不读写文件：
  /// 校验内部来源键、求值器注入面、上下文来源一致性、函数库声明集合。
  /// 任一不满足即返回 [JsSourceFormActionsRejected]，不做降级或部分开放。
  /// 通过校验后会构造会话级执行副本，仅追加受限 `java.toast` 桥；传入的
  /// 求值器本身不会被修改，默认规则执行路径不注入该桥。
  static JsSourceFormActionsBuild open({
    required String sourceKey,
    required String librarySource,
    required JsEvaluator evaluator,
    required RuleContext context,
    void Function(String message)? onToast,
    int maxActions = defaultMaxActions,
    int maxTriggers = defaultMaxTriggers,
  }) {
    final key = sourceKey.trim();
    if (key.isEmpty ||
        key.length > maxSourceKeyLength ||
        _hasUnsafeTextCharacter(key)) {
      return const JsSourceFormActionsRejected(
        JsSourceFormActionError.invalidSourceKey,
        '内部来源键不合法，未启用按钮动作',
      );
    }
    if (maxActions <= 0 || maxActions > defaultMaxActions) {
      return const JsSourceFormActionsRejected(
        JsSourceFormActionError.invalidLimit,
        '动作数上限不合法',
      );
    }
    if (maxTriggers <= 0 || maxTriggers > defaultMaxTriggers) {
      return const JsSourceFormActionsRejected(
        JsSourceFormActionError.invalidLimit,
        '触发次数上限不合法',
      );
    }
    if (evaluator is! JsInterpreterEvaluator) {
      return const JsSourceFormActionsRejected(
        JsSourceFormActionError.unsafeHost,
        '求值器实现不可静态证明为受限，未启用按钮动作',
      );
    }
    if (!isRestrictedHostEvaluator(evaluator)) {
      return const JsSourceFormActionsRejected(
        JsSourceFormActionError.unsafeHost,
        '求值器已注入 Cookie/HTTP/WebView/磁盘/变量写回能力，未启用按钮动作',
      );
    }
    if ((context.sourceKey ?? '') != key) {
      return const JsSourceFormActionsRejected(
        JsSourceFormActionError.sourceMismatch,
        '上下文来源键与会话来源键不一致，未启用按钮动作',
      );
    }

    final trimmed = librarySource.trim();
    if (trimmed.isEmpty) {
      return const JsSourceFormActionsRejected(
        JsSourceFormActionError.emptyLibrary,
        '本地函数库为空，没有可触发的按钮动作',
      );
    }
    if (trimmed.length > maxLibraryLength) {
      return const JsSourceFormActionsRejected(
        JsSourceFormActionError.oversizedLibrary,
        '本地函数库超出长度上限，未启用按钮动作',
      );
    }
    final wrapped = JsLibraryScope.wrap(trimmed);
    final scopedCode = wrapped.scopedCode;
    switch (wrapped.error) {
      case null:
        if (scopedCode == null || wrapped.identifiers.isEmpty) {
          return const JsSourceFormActionsRejected(
            JsSourceFormActionError.emptyLibrary,
            '本地函数库没有可调用的函数声明',
          );
        }
      case JsLibraryScopeError.empty:
        return const JsSourceFormActionsRejected(
          JsSourceFormActionError.emptyLibrary,
          '本地函数库为空或没有函数声明',
        );
      case JsLibraryScopeError.tooLarge:
        return const JsSourceFormActionsRejected(
          JsSourceFormActionError.oversizedLibrary,
          '本地函数库超出长度或声明个数上限',
        );
      case JsLibraryScopeError.scriptUrl:
      case JsLibraryScopeError.syntaxError:
      case JsLibraryScopeError.unsupportedDeclaration:
        return const JsSourceFormActionsRejected(
          JsSourceFormActionError.libraryRejected,
          '本地函数库不是允许的内联函数声明集合',
        );
      case JsLibraryScopeError.awaitRewriteRejected:
        return const JsSourceFormActionsRejected(
          JsSourceFormActionError.libraryRejected,
          '本地函数库的异步传播存在歧义，未启用按钮动作',
        );
    }
    if (JsLibraryScope.hasReservedIdentifiers(wrapped)) {
      return const JsSourceFormActionsRejected(
        JsSourceFormActionError.reservedIdentifier,
        '本地函数库声明了宿主对象/危险属性/内建对象名，未启用按钮动作',
      );
    }
    return JsSourceFormActionsReady(
      JsSourceFormActions._(
        sourceKey: key,
        maxActions: maxActions,
        maxTriggers: maxTriggers,
        evaluator: evaluator,
        context: context,
        scopedCode: scopedCode,
        declaredNames: wrapped.identifiers.toSet(),
        onToast: onToast,
      ),
    );
  }

  /// 求值器注入面是否可被静态证明为受限。
  ///
  /// 只接受未注入 Cookie 存储、HTTP 客户端、WebView 适配器、磁盘缓存与
  /// 书源变量写回存储的 [JsInterpreterEvaluator]：此时求值器可注入的宿主
  /// 对象只剩 `result` / `baseUrl` / `sourceKey` / `source` / `cache` 与固定
  /// 白名单纯函数 `java` 桥，没有 Cookie、凭据、网络、WebView、文件与任意
  /// Java 反射通道。传入求值器若自带 `sourceFormToast` 回调，会话也不会
  /// 继承它：执行副本只绑定本会话自己的受限 toast 回调（见 [_emitToast]）。
  static bool isRestrictedHostEvaluator(JsInterpreterEvaluator evaluator) =>
      evaluator.cookieStore == null &&
      evaluator.httpClient == null &&
      evaluator.webView == null &&
      evaluator.diskCache == null &&
      evaluator.variableStore == null;

  /// 表达式是否为「包装器映射 + JSON 名称 + 可选单个字面量」的受限调用。
  ///
  /// 只做 AST 判别，不执行；用于在交给求值器之前复查本模块自建的表达式串。
  static bool isRestrictedCallExpression(
    String expression,
    String name, {
    String? literal,
  }) {
    try {
      final program = JSParser.parseString(expression);
      if (program.body.length != 1) return false;
      final statement = program.body.single;
      if (statement is! ExpressionStatement) return false;
      final call = statement.expression;
      if (call is! CallExpression) return false;
      final arguments = call.arguments;
      if (arguments.length != (literal == null ? 0 : 1)) return false;
      if (literal != null) {
        final argument = arguments.single;
        if (argument is! LiteralExpression) return false;
        if (argument.type != 'string' && argument.type != 'number') {
          return false;
        }
        if (_literalText(argument) != literal) return false;
      }
      final callee = call.callee;
      if (callee is! MemberExpression || !callee.computed) return false;
      final property = callee.property;
      if (property is! LiteralExpression ||
          property.type != 'string' ||
          property.value != name) {
        return false;
      }
      final wrapper = callee.object;
      if (wrapper is! CallExpression || wrapper.arguments.isNotEmpty) {
        return false;
      }
      final wrapperFunction = wrapper.callee;
      return wrapperFunction is FunctionExpression &&
          wrapperFunction is! AsyncFunctionExpression &&
          !wrapperFunction.isGenerator &&
          wrapperFunction.params.isEmpty;
    } catch (_) {
      return false;
    }
  }

  /// 登记一条按钮动作串，返回 [JsSourceFormActionRegistration]。
  ///
  /// 只接受唯一受支持形态：`name()` 或 `name(<字符串|数字字面量>)`（允许
  /// 前后空白与一个结尾分号），且 `name` 必须是本会话函数库已声明的顶层
  /// 函数。原始动作串只被解析一次，之后只保留规范化后的函数名与字面量文本。
  JsSourceFormActionRegistration register(String? rawAction) {
    if (_disposed) {
      return const JsSourceFormActionRegisterRejected(
        JsSourceFormActionError.disposed,
        '会话已释放，不能再登记动作',
      );
    }
    if (_actions.length >= maxActions) {
      return JsSourceFormActionRegisterRejected(
        JsSourceFormActionError.tooManyActions,
        '动作数已达本会话上限（$maxActions）',
      );
    }
    final raw = rawAction?.trim() ?? '';
    if (raw.isEmpty || _hasUnsafeTextCharacter(raw)) {
      return const JsSourceFormActionRegisterRejected(
        JsSourceFormActionError.unsupportedAction,
        '按钮动作不是受支持的本地函数调用，未启用',
      );
    }
    if (raw.length > maxActionLength) {
      return JsSourceFormActionRegisterRejected(
        JsSourceFormActionError.actionTooLong,
        '按钮动作超出长度上限（$maxActionLength）',
      );
    }

    final CallExpression call;
    try {
      final program = JSParser.parseString(raw);
      if (program.body.length != 1) {
        return const JsSourceFormActionRegisterRejected(
          JsSourceFormActionError.unsupportedAction,
          '按钮动作只允许单个调用表达式',
        );
      }
      final statement = program.body.single;
      if (statement is! ExpressionStatement) {
        return const JsSourceFormActionRegisterRejected(
          JsSourceFormActionError.unsupportedAction,
          '按钮动作只允许单个调用表达式',
        );
      }
      final expression = statement.expression;
      if (expression is! CallExpression) {
        return const JsSourceFormActionRegisterRejected(
          JsSourceFormActionError.unsupportedAction,
          '按钮动作只允许调用本地函数',
        );
      }
      call = expression;
    } catch (_) {
      return const JsSourceFormActionRegisterRejected(
        JsSourceFormActionError.unsupportedAction,
        '按钮动作无法解析为单个本地函数调用',
      );
    }

    final callee = call.callee;
    if (callee is! IdentifierExpression) {
      return const JsSourceFormActionRegisterRejected(
        JsSourceFormActionError.unsupportedAction,
        '按钮动作只允许直接调用本地函数名',
      );
    }
    final name = callee.name;
    if (!_declaredNames.contains(name)) {
      return const JsSourceFormActionRegisterRejected(
        JsSourceFormActionError.undeclaredFunction,
        '按钮动作调用的函数未在本地函数库中声明',
      );
    }
    final arguments = call.arguments;
    if (arguments.length > 1) {
      return const JsSourceFormActionRegisterRejected(
        JsSourceFormActionError.unsupportedAction,
        '按钮动作只允许零个或一个字符串/数字字面量实参',
      );
    }
    String? literal;
    if (arguments.length == 1) {
      final argument = arguments.single;
      if (argument is! LiteralExpression ||
          (argument.type != 'string' && argument.type != 'number')) {
        return const JsSourceFormActionRegisterRejected(
          JsSourceFormActionError.badArgument,
          '按钮动作实参只允许字符串或数字字面量',
        );
      }
      final text = _literalText(argument);
      if (text == null || text.length > maxArgumentLength) {
        return const JsSourceFormActionRegisterRejected(
          JsSourceFormActionError.badArgument,
          '按钮动作实参不是受支持的字面量形态',
        );
      }
      literal = text;
    }
    final index = _actions.length;
    _actions.add(_PlannedAction(name: name, literal: literal));
    return JsSourceFormActionAccepted(
      index: index,
      name: name,
      hasLiteralArgument: literal != null,
    );
  }

  /// 触发已登记动作，返回 [JsSourceFormActionResult]。
  ///
  /// 执行只发生一次、不重放；表达式在交给求值器之前再做一次 AST 复查，
  /// 保证送出的字符串恒为本模块自建的「包装映射 + JSON 名称 + 字面量」形态。
  /// 返回值长度与字符受限，且只在满足 toast 约束时以一条受限消息呈现。
  Future<JsSourceFormActionResult> trigger(int index) async {
    if (_disposed) {
      return const JsSourceFormActionResult.failed(
        JsSourceFormActionError.disposed,
        '会话已释放，不能触发动作',
      );
    }
    if (index < 0 || index >= _actions.length) {
      return const JsSourceFormActionResult.failed(
        JsSourceFormActionError.unknownAction,
        '该按钮没有可执行的本地动作',
      );
    }
    if (_busy) {
      return const JsSourceFormActionResult.failed(
        JsSourceFormActionError.busy,
        '上一个动作尚未结束',
      );
    }
    if (_triggers >= maxTriggers) {
      return JsSourceFormActionResult.failed(
        JsSourceFormActionError.triggerBudgetExhausted,
        '本次会话的触发次数已用完（上限 $maxTriggers）',
      );
    }
    final action = _actions[index];
    final expression = _buildExpression(action);
    if (expression.length > JsInterpreterEvaluator.maxScriptLength) {
      return const JsSourceFormActionResult.failed(
        JsSourceFormActionError.expressionTooLong,
        '动作表达式超出求值器长度上限',
      );
    }
    if (!isRestrictedCallExpression(
      expression,
      action.name,
      literal: action.literal,
    )) {
      return const JsSourceFormActionResult.failed(
        JsSourceFormActionError.unsupportedAction,
        '动作表达式未通过受限形态复查',
      );
    }

    _triggers++;
    _busy = true;
    final JsEvaluationResult result;
    try {
      result = await _executionEvaluator.evaluate(
        expression,
        context: _context,
      );
    } catch (_) {
      return const JsSourceFormActionResult.failed(
        JsSourceFormActionError.executionFailed,
        '动作执行失败（详情已脱敏）',
      );
    } finally {
      _busy = false;
    }

    for (final diagnostic in result.diagnostics) {
      if (diagnostic.isError) {
        return const JsSourceFormActionResult.failed(
          JsSourceFormActionError.executionFailed,
          '动作被宿主边界拒绝（详情已脱敏）',
        );
      }
    }
    if (result.values.length > 1) {
      return const JsSourceFormActionResult.failed(
        JsSourceFormActionError.invalidResult,
        '动作返回了多条结果，已拒绝',
      );
    }
    final value = result.values.isEmpty ? '' : result.values.single;
    if (value.length > maxResultLength || _hasForbiddenResultCharacter(value)) {
      return const JsSourceFormActionResult.failed(
        JsSourceFormActionError.invalidResult,
        '动作结果超出受限形态，已拒绝',
      );
    }
    _emitToast(value);
    return JsSourceFormActionResult.ok(value);
  }

  /// 释放会话：清空动作计划与 toast 去重表，之后的登记/触发一律拒绝。
  void dispose() {
    _disposed = true;
    _actions.clear();
    _emittedToasts.clear();
  }

  /// 把动作返回值作为一条受限消息呈现（去重、有界、拒绝控制字符）。
  void _emitToast(String value) {
    final message = value.trim();
    if (message.isEmpty ||
        message.length > maxToastLength ||
        _hasUnsafeTextCharacter(message) ||
        _emittedToasts.length >= maxToasts ||
        !_emittedToasts.add(message)) {
      return;
    }
    // 只作为普通脚本消息回调：不写入日志/诊断，不附带来源、URL、凭据，
    // 也不加系统前缀或冒充系统提示。
    _onToast?.call(message);
  }

  /// 构造交给求值器的受限调用表达式：
  /// `(<scopedCode>)[<json 函数名>](<字面量?>)`。
  String _buildExpression(_PlannedAction action) {
    final buffer = StringBuffer('(')
      ..write(_scopedCode)
      ..write(')[')
      ..write(jsonEncode(action.name))
      ..write('](');
    final literal = action.literal;
    if (literal != null) buffer.write(literal);
    buffer.write(')');
    return buffer.toString();
  }

  /// 字面量的规范化文本：字符串用 JSON 双引号，数字校验为十进制形态。
  static String? _literalText(LiteralExpression literal) {
    final value = literal.value;
    switch (literal.type) {
      case 'string':
        if (value is! String) return null;
        if (_hasUnsafeTextCharacter(value)) return null;
        return jsonEncode(value);
      case 'number':
        final text = _numberText(value);
        if (text == null || text.length > 32) return null;
        return text;
      default:
        return null;
    }
  }

  static String? _numberText(Object? value) {
    if (value is int) return value.toString();
    if (value is! double || !value.isFinite) return null;
    if (value == value.truncateToDouble() && value.abs() <= 1e15) {
      return value.toInt().toString();
    }
    final text = value.toString();
    return _decimalLiteralPattern.hasMatch(text) ? text : null;
  }

  /// 是否含控制字符或 JS 行/段分隔符（拼接进表达式前必须拒绝）。
  static bool _hasUnsafeTextCharacter(String value) {
    for (final unit in value.codeUnits) {
      if (unit < 0x20 || unit == 0x7f || unit == 0x2028 || unit == 0x2029) {
        return true;
      }
    }
    return false;
  }

  /// 动作结果是否含禁用字符（只拒绝 NUL 与 DEL，允许正常换行文本）。
  static bool _hasForbiddenResultCharacter(String value) {
    for (final unit in value.codeUnits) {
      if (unit == 0x00 || unit == 0x7f) return true;
    }
    return false;
  }
}

/// 构造受限消息 toast 桥：`toast(message)` 只接受单个字符串。
///
/// 仅由 [JsSourceFormActions] 在表单本地会话执行副本上注入为
/// `java.toast`；默认规则执行路径不注入，也不改写既有默认注入表。约束：
/// 单条消息长度不超过 [JsSourceFormActions.maxToastLength]、不含控制字符、
/// 每条消息只呈现一次、单次求值最多 [JsSourceFormActions.maxToasts] 条，且
/// 会话层再按 [JsSourceFormActions.maxToasts] 去重限流；任何越界调用都被
/// 静默拒绝（返回 null），不回显消息原文，也不上报到日志或诊断通道，避免
/// 脚本用 toast 制造无界输出或泄露原站信息。消息只作为普通脚本提示回调，
/// 不附加来源、URL、凭据或系统前缀。
Map<String, dynamic> buildJsSourceFormToastBridge({
  required void Function(String message) onToast,
  void Function()? onLimitReached,
}) {
  final emitted = <String>{};
  dynamic toast([dynamic message]) {
    if (message is! String) return null;
    final text = message.trim();
    if (text.isEmpty || text.length > JsSourceFormActions.maxToastLength) {
      return null;
    }
    for (final unit in text.codeUnits) {
      if (unit < 0x20 || unit == 0x7f) return null;
    }
    if (emitted.length >= JsSourceFormActions.maxToasts) {
      onLimitReached?.call();
      return null;
    }
    if (!emitted.add(text)) return null;
    onToast(text);
    return null;
  }

  return <String, dynamic>{'toast': toast};
}
