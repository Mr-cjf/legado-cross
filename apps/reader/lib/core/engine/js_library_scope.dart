/// 内联 JS 函数库的受限局部作用域预检与包装。
///
/// 只使用 `js_interpreter` 的 [JSParser] 与 AST 做静态预检，不执行任何
/// 脚本内容，也不加载外部脚本：
/// - 输入必须是内联源码，外部脚本 URL（`scheme://...`、协议相对 `//host`、
///   `data:` 或 JSON 映射 `{"名称":"https://.../jsLib.js"}`）直接拒绝，并给
///   出「外部 jsLib URL 不支持」专用诊断原因（不回显 URL 原文）；求值器可
///   先用 [JsLibraryScope.externalJsLibUrls] 取出 JSON 映射中的 http(s) URL
///   拉取并内联，再交给本模块预检；
/// - 输入非空、长度不超过 [JsLibraryScope.maxLibraryLength]、顶层函数声明
///   个数不超过 [JsLibraryScope.maxFunctions]、顶层字面量绑定个数与其中字符串
///   总长度不超过 [JsLibraryScope.maxStringBindings] 等上限；
/// - 顶层每个语句必须是有名的同步 `FunctionDeclaration`，或单标识符
///   `let`/`const`/`var` 静态字面量绑定，或单标识符 `ident = <字面量>;`
///   顶层赋值语句。静态字面量允许字符串（含无插值模板）/数字/布尔/null/
///   undefined 基本字面量与仅由它们递归组成的数组/对象字面量（拒绝异步/生成器
///   函数、类、多声明、解构、调用/属性读取/模板插值/函数表达式初始化、展开或
///   计算属性、宿主对象与危险属性名、重名与函数名冲突）；
/// - 顶层孤立分号（空语句）无害，直接忽略；
/// - 内建对象名（`Map`/`Object`/`Date`/`JSON` 等）允许库定义同名函数，由库
///   作用域局部遮蔽内建，不再按保留名拒绝；
/// - 同名函数声明不报错，源码顺序原样保留，维持「后声明覆盖先声明」语义；
/// - 词法或语法错误统一按语法错误拒绝。
///
/// 验证通过后，[JsLibraryScope.wrap] 返回：
/// - [JsLibraryScopeResult.scopedCode]：可交给受限求值器的 IIFE 局部作用域
///   代码，只建立函数声明并返回「函数名 -> 函数」映射对象，不调用任何函数；
/// - [JsLibraryScopeResult.identifiers]：去重后的顶层函数名（按首次声明
///   顺序），均可再次解析为合法 JS 标识符，可作为零参数调用表达式的被调用
///   标识符使用。
///
/// 顶层字面量绑定与顶层字面量赋值只保留在 IIFE 局部作用域内供函数体闭包引用，
/// 不进入返回值映射，也不进入 [JsLibraryScopeResult.identifiers]，因此不能被
/// 模板当作可调用函数导出。
///
/// 函数体在本模块中不会被执行：这里只做 AST 预检与字符串拼接；生成的包装
/// 代码也只引用函数名，不调用函数，因此函数体不会随包装求值被原生执行。
///
/// [JsLibraryScope.resolveTemplateValues] 在 [JsLibraryScope.wrap] 之上解析
/// 模板中实际使用的库函数零参调用：只把经过 AST 校验的受限访问表达式交给
/// 注入的受限求值回调，本模块自身不执行来源原文，也不联网。
library;

import 'dart:convert';

import 'package:js_interpreter/js_interpreter.dart';

import '../contracts/rule_engine.dart';
import 'js_execution_context.dart';
import 'js_execution_evaluator.dart';
import 'js_evaluator.dart';
import 'js_library_await_plan.dart';

/// 内联 JS 函数库预检失败的原因。
enum JsLibraryScopeError {
  /// 输入为空，或没有任何顶层函数声明（只含注释/空白）。
  empty,

  /// 输入是外部脚本 URL（`scheme://...`、协议相对 `//host`、`data:`，或
  /// JSON 映射 `{"名称":"https://.../jsLib.js"}`），不是内联函数声明集合。
  scriptUrl,

  /// 超出长度或顶层函数个数上限。
  tooLarge,

  /// 顶层出现函数声明以外的语句，或出现无名/异步/生成器函数声明。
  unsupportedDeclaration,

  /// 词法或语法错误，或生成的作用域代码无法再次解析。
  syntaxError,

  /// 入口的有限异步传播存在歧义；message 为固定诊断码。
  awaitRewriteRejected,
}

/// 内联 JS 函数库预检与局部作用域包装的结果。
class JsLibraryScopeResult {
  const JsLibraryScopeResult._({
    required this.scopedCode,
    required this.identifiers,
    required this.error,
    required this.message,
    this.asyncNames = const <String>{},
    this.scriptLine,
    this.scriptCol,
  });

  const JsLibraryScopeResult.rejected(
    JsLibraryScopeError error,
    String message, {
    int? scriptLine,
    int? scriptCol,
  }) : this._(
         scopedCode: null,
         identifiers: const <String>[],
         error: error,
         message: message,
         scriptLine: scriptLine,
         scriptCol: scriptCol,
       );

  /// 局部作用域包装代码；失败时为 null。
  final String? scopedCode;

  /// 去重后的顶层函数名（按首次声明顺序）；失败时为空列表。
  final List<String> identifiers;

  /// 失败原因；成功时为 null。
  final JsLibraryScopeError? error;

  /// 成功摘要或失败原因描述（不回显脚本 URL 原文）。
  final String message;
  final int? scriptLine;
  final int? scriptCol;

  /// 仅内部静态规划生成的顶层 async 函数名；原始输入仍只允许同步声明。
  final Set<String> asyncNames;

  /// 是否通过预检并生成了作用域包装代码。
  bool get ok => error == null;
}

/// 内联 JS 函数库的预检与局部作用域包装器。
class JsLibraryScope {
  JsLibraryScope._();

  /// 输入源码的最大长度（字符）。
  ///
  /// 按 256KB 放宽以容纳较大的第三方书源 jsLib；与受限求值器自身的单条
  /// 脚本长度上限（`JsInterpreterEvaluator.maxScriptLength`）解耦：预检只
  /// 保证包装后的零参调用表达式不超过本上限，求值器侧仍有独立长度检查。
  static const int maxLibraryLength = 262144;

  /// 顶层函数声明的最大个数（按 512 放宽以容纳较大的第三方书源 jsLib）。
  static const int maxFunctions = 512;

  /// 顶层允许的单标识符字面量绑定（`let`/`const`/`var`）最大个数（按 64 放宽）。
  static const int maxStringBindings = 64;

  /// 单个顶层字面量绑定中单个字符串值的最大长度（字符，按 2048 放宽）。
  static const int maxBindingValueLength = 2048;

  /// 全部顶层字面量绑定中字符串值的总长度上限（字符，按 16384 放宽）。
  static const int maxBindingTotalLength = 16384;

  /// 单次模板解析最多求值的库函数个数。
  static const int maxTemplateFunctionResolutions = 16;

  /// 规划器及本包装层定义的固定拒绝码；未知值不进入跨层诊断。
  static const Set<String> _awaitRejectionReasonCodes = <String>{
    'JS_LIB_AWAIT_STATIC_ANALYSIS',
    'JS_LIB_AWAIT_ENTRY_ARITY',
    'JS_LIB_AWAIT_SHADOWED_BINDING',
    'JS_LIB_AWAIT_SOURCE_ASYNC',
    'JS_LIB_AWAIT_ALIAS_ESCAPE',
    'JS_LIB_AWAIT_REASSIGNMENT',
    'JS_LIB_AWAIT_DYNAMIC_RECEIVER',
    'JS_LIB_AWAIT_RECURSION',
    'JS_LIB_AWAIT_AMBIGUOUS_LOCATION',
    'JS_LIB_AWAIT_UNSUPPORTED_BINDING',
    'JS_LIB_AWAIT_HOST_ESCAPE',
    'JS_LIB_AWAIT_DYNAMIC_CALLEE',
    'JS_LIB_AWAIT_DYNAMIC_EVAL_OR_ALIAS',
    'JS_LIB_AWAIT_BLOCK_FUNCTION',
    'JS_LIB_AWAIT_DYNAMIC_CLOSURE',
    'JS_LIB_AWAIT_UNSUPPORTED_NODE',
    'JS_LIB_AWAIT_GENERATED_TOO_LARGE',
    'JS_LIB_AWAIT_GENERATED_SYNTAX',
  };

  /// 不允许被库函数声明覆盖的宿主对象与危险属性名。
  ///
  /// 只保留真正会破坏求值器或原型链的名字；内建对象名（`Object`/`Array`/
  /// `Map`/`Date`/`JSON`/`Math` 等）不再禁止，库函数局部遮蔽内建即可。
  static const Set<String> _reservedFunctionNames = <String>{
    // 求值器注入的宿主对象/全局变量（含搜索 / 发现全局 `key` / `page` 与
    // Legado 环境对象 `Env`）。
    'result',
    'baseUrl',
    'sourceKey',
    'key',
    'page',
    'title',
    'src',
    'nextChapterUrl',
    'chapters',
    'rssArticle',
    'fromBookInfo',
    'isFromBookInfo',
    'paraIndex',
    'paraData',
    'book',
    'chapter',
    'Env',
    'java',
    'Packages',
    'cache',
    'source',
    'cookie',
    'getCookie',
    'console',
    'window',
    'document',
    'global',
    'globalThis',
    'self',
    // 危险/原型属性与求值器保留名。
    'eval',
    'arguments',
    'Function',
    '__proto__',
    'prototype',
    'constructor',
  };

  /// 模板中的库函数零参调用：`{{name()}}`（与动态 URL 模板同一形态）。
  static final RegExp _templateFunctionCallPattern = RegExp(
    r'^([A-Za-z_][A-Za-z0-9_]*)\s*\(\s*\)$',
  );

  /// 单个外部脚本 URL 的形态（不含空白）：`scheme://...`、`data:`、`//host`。
  static final RegExp _externalUrlPattern = RegExp(
    r'^(?:[A-Za-z][A-Za-z0-9+.-]*://\S+|data:\S+|//[A-Za-z0-9.-]+\.[A-Za-z]{2,}\S*)$',
  );

  /// 输入是否为外部脚本 URL，返回形态描述（不回显 URL 原文）；否则返回 null。
  ///
  /// 覆盖整段的 `scheme://...`、`data:`、`//host`，以及 JSON 映射
  /// `{"名称":"https://.../jsLib.js"}`（值中出现外部 URL）——后者本就不支持。
  static String? _externalScriptUrlForm(String trimmed) {
    if (_externalUrlPattern.hasMatch(trimmed)) {
      return _externalUrlFormOf(trimmed);
    }
    if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (_) {
      return null;
    }
    final forms = <String>{};
    void collect(Object? node) {
      if (node is String) {
        final value = node.trim();
        if (_externalUrlPattern.hasMatch(value)) {
          forms.add(_externalUrlFormOf(value));
        }
        return;
      }
      if (node is Map) {
        for (final value in node.values) {
          collect(value);
        }
        return;
      }
      if (node is List) {
        for (final value in node) {
          collect(value);
        }
      }
    }

    collect(decoded);
    if (forms.isEmpty) return null;
    return 'JSON 映射 URL';
  }

  /// 解析 JSON 映射形态的外部 jsLib URL：`{"名称":"https://.../jsLib.js"}` 与
  /// 数组元素中的外部 URL 值。
  ///
  /// 返回 null 表示输入不是外部 URL 的 JSON 映射（内联源码、整段纯 URL、
  /// `data:`、协议相对 URL，或 JSON 映射中不含外部 URL）；否则返回按出现
  /// 顺序去重的 http(s) URL 列表与是否出现非 http(s) 的外部 URL 形态
  /// （`file:`、`data:`、协议相对 URL 等）：出现时调用方必须整体拒绝、不得
  /// 拉取。不回显 URL 原文。
  static ({List<String> urls, bool unsupported})? externalJsLibUrls(
    String source,
  ) {
    final trimmed = source.trim();
    if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (_) {
      return null;
    }
    final urls = <String>[];
    final seen = <String>{};
    var unsupported = false;
    void collect(Object? node) {
      if (node is String) {
        final value = node.trim();
        if (!_externalUrlPattern.hasMatch(value)) return;
        if (_isHttpUrl(value)) {
          if (seen.add(value)) urls.add(value);
        } else {
          unsupported = true;
        }
        return;
      }
      if (node is Map) {
        for (final value in node.values) {
          collect(value);
        }
        return;
      }
      if (node is List) {
        for (final value in node) {
          collect(value);
        }
      }
    }

    collect(decoded);
    if (!unsupported && urls.isEmpty) return null;
    return (urls: List<String>.unmodifiable(urls), unsupported: unsupported);
  }

  /// 是否 http(s) 脚本地址（只做前缀判断；主机、端口与私网等目标校验由
  /// 调用方的受限 HTTP 桥完成）。
  static bool _isHttpUrl(String url) {
    final lower = url.toLowerCase();
    return lower.startsWith('http://') || lower.startsWith('https://');
  }

  /// 单个外部 URL 的形态描述。
  static String _externalUrlFormOf(String url) {
    if (url.startsWith('//')) return '协议相对 URL';
    if (url.toLowerCase().startsWith('data:')) return 'data: URL';
    return '脚本 URL';
  }

  /// 预检 [source] 并在通过后生成局部作用域包装代码与可解析标识符。
  ///
  /// 不执行 [source] 或其中任何函数体；只调用 [JSParser] 做语法解析与 AST
  /// 检查，并再次解析生成的包装代码以确保可被同一求值器解析。
  static JsLibraryScopeResult wrap(String source) {
    final trimmed = source.trim();
    if (trimmed.isEmpty) {
      return const JsLibraryScopeResult.rejected(
        JsLibraryScopeError.empty,
        'JS 库为空',
      );
    }
    if (trimmed.length > maxLibraryLength) {
      return JsLibraryScopeResult.rejected(
        JsLibraryScopeError.tooLarge,
        'JS 库超出长度上限（$maxLibraryLength）',
      );
    }
    final externalForm = _externalScriptUrlForm(trimmed);
    if (externalForm != null) {
      return JsLibraryScopeResult.rejected(
        JsLibraryScopeError.scriptUrl,
        '外部 jsLib URL 不支持：$externalForm（仅支持内联函数声明集合）',
      );
    }

    final Program program;
    try {
      program = JSParser.parseString(trimmed);
    } catch (_) {
      return const JsLibraryScopeResult.rejected(
        JsLibraryScopeError.syntaxError,
        'JS 库语法错误（详情已脱敏）',
      );
    }
    if (program.body.isEmpty) {
      return const JsLibraryScopeResult.rejected(
        JsLibraryScopeError.empty,
        'JS 库没有顶层函数声明',
      );
    }

    final identifiers = <String>[];
    final seen = <String>{};
    final bindingNames = <String>{};
    var functionCount = 0;
    var bindingCount = 0;
    var bindingTotalLength = 0;
    for (var index = 0; index < program.body.length; index++) {
      final statement = program.body[index];
      if (statement is EmptyStatement) {
        // 顶层孤立分号（如 `function f() {};` 之后的多余分号）无害。
        continue;
      }
      if (statement is VariableDeclaration) {
        final checked = _checkLiteralBinding(
          statement,
          index,
          seen,
          bindingNames,
        );
        final error = checked.error;
        if (error != null) {
          return error;
        }
        bindingCount++;
        if (bindingCount > maxStringBindings) {
          return JsLibraryScopeResult.rejected(
            JsLibraryScopeError.tooLarge,
            'JS 库顶层字面量绑定个数超出上限（$maxStringBindings）',
          );
        }
        bindingTotalLength += checked.length;
        if (bindingTotalLength > maxBindingTotalLength) {
          return JsLibraryScopeResult.rejected(
            JsLibraryScopeError.tooLarge,
            'JS 库顶层字面量绑定总长度超出上限（$maxBindingTotalLength）',
          );
        }
        continue;
      }
      if (statement is ExpressionStatement) {
        final error = _checkTopAssignment(statement, index, seen);
        if (error != null) return error;
        continue;
      }
      if (statement is! FunctionDeclaration ||
          statement is AsyncFunctionDeclaration ||
          statement.isGenerator) {
        return JsLibraryScopeResult.rejected(
          JsLibraryScopeError.unsupportedDeclaration,
          'JS 库顶层第 ${index + 1} 项不是允许的有名同步函数声明、'
          '字面量绑定或字面量赋值',
        );
      }
      final name = statement.id.name;
      if (name.isEmpty || !_isResolvableIdentifier(name)) {
        return const JsLibraryScopeResult.rejected(
          JsLibraryScopeError.unsupportedDeclaration,
          'JS 库顶层函数名不是可解析标识符',
        );
      }
      if (bindingNames.contains(name)) {
        return JsLibraryScopeResult.rejected(
          JsLibraryScopeError.unsupportedDeclaration,
          'JS 库顶层函数名与字面量绑定名冲突',
        );
      }
      functionCount++;
      if (functionCount > maxFunctions) {
        return JsLibraryScopeResult.rejected(
          JsLibraryScopeError.tooLarge,
          'JS 库顶层函数声明个数超出上限（$maxFunctions）',
        );
      }
      // 同名声明保留覆盖：源码顺序不变（后声明覆盖先声明），标识符列表去重。
      if (seen.add(name)) {
        identifiers.add(name);
      }
    }

    final scopedCode = _buildScopedCode(trimmed, identifiers);
    // 包装后的最终零参调用表达式同样受求值器单条脚本长度上限约束；
    // 在预检阶段就拒绝，保证与 [resolveTemplateValues] 的判定一致。
    for (final name in identifiers) {
      if (_buildCallExpression(scopedCode, name).length > maxLibraryLength) {
        return JsLibraryScopeResult.rejected(
          JsLibraryScopeError.tooLarge,
          'JS 库包装后的函数调用表达式超出求值器长度上限（$maxLibraryLength）',
        );
      }
    }
    try {
      JSParser.parseString(scopedCode);
    } catch (_) {
      return const JsLibraryScopeResult.rejected(
        JsLibraryScopeError.syntaxError,
        '生成的局部作用域代码无法解析（详情已脱敏）',
      );
    }
    return JsLibraryScopeResult._(
      scopedCode: scopedCode,
      identifiers: List<String>.unmodifiable(identifiers),
      error: null,
      message:
          '已包装 $functionCount 个顶层函数声明'
          '（${identifiers.length} 个可解析标识符，'
          '$bindingCount 个顶层字面量绑定）',
    );
  }

  /// 原同步预检通过后，按实际零参入口规划有限异步传播。
  ///
  /// 调用方必须将 [JsLibraryScopeError.awaitRewriteRejected] 向上传递，
  /// 不得降级执行原码、重放脚本或以空映射伪装成功。
  static JsLibraryScopeResult wrapForEntries(
    String source,
    Iterable<String> entryNames,
  ) {
    final checked = wrap(source);
    if (!checked.ok) return checked;
    return _applyAwaitPlan(source, checked, entryNames);
  }

  static JsLibraryScopeResult _applyAwaitPlan(
    String source,
    JsLibraryScopeResult checked,
    Iterable<String> entryNames,
  ) {
    final plan = planLibraryAwait(source.trim(), entryNames);
    if (plan.status == LibraryAwaitStatus.rejected) {
      // 规划输入仍保持原有 trim 语义；只将诊断位置还原到未包装的原库。
      final prefix = source.substring(
        0,
        source.length - source.trimLeft().length,
      );
      final breaks = RegExp(r'\r\n|[\r\n\u2028\u2029]')
          .allMatches(prefix)
          .toList();
      final prefixCol = prefix.length - (breaks.isEmpty ? 0 : breaks.last.end);
      return JsLibraryScopeResult.rejected(
        JsLibraryScopeError.awaitRewriteRejected,
        plan.diagnostic ?? 'JS_LIB_AWAIT_STATIC_ANALYSIS',
        scriptLine: plan.scriptLine == null
            ? null
            : plan.scriptLine! + breaks.length,
        scriptCol: plan.scriptCol == null
            ? null
            : plan.scriptCol! + (plan.scriptLine == 1 ? prefixCol : 0),
      );
    }
    if (plan.status == LibraryAwaitStatus.unchanged) return checked;
    final code = plan.code;
    if (code == null) {
      return const JsLibraryScopeResult.rejected(
        JsLibraryScopeError.awaitRewriteRejected,
        'JS_LIB_AWAIT_STATIC_ANALYSIS',
      );
    }
    final scopedCode = _buildScopedCode(code, checked.identifiers);
    for (final name in checked.identifiers) {
      if (_buildCallExpression(scopedCode, name).length > maxLibraryLength) {
        return const JsLibraryScopeResult.rejected(
          JsLibraryScopeError.awaitRewriteRejected,
          'JS_LIB_AWAIT_GENERATED_TOO_LARGE',
        );
      }
    }
    try {
      JSParser.parseString(scopedCode);
    } catch (_) {
      return const JsLibraryScopeResult.rejected(
        JsLibraryScopeError.awaitRewriteRejected,
        'JS_LIB_AWAIT_GENERATED_SYNTAX',
      );
    }
    return JsLibraryScopeResult._(
      scopedCode: scopedCode,
      identifiers: checked.identifiers,
      error: null,
      message: 'JS_LIB_AWAIT_REWRITTEN',
      asyncNames: plan.asyncNames,
    );
  }

  /// 校验顶层字面量赋值语句 `ident = <字面量>;`（无声明）。
  ///
  /// 只允许单标识符目标与静态字面量右值：`x.y = ...`、复合赋值、函数调用与
  /// 非字面量右值仍被拒绝。赋值不登记为字面量绑定，不占用绑定个数、单值或
  /// 总长度上限，仅受整库长度 [maxLibraryLength] 约束；右值中的字符串仍做
  /// 控制字符检查。
  static JsLibraryScopeResult? _checkTopAssignment(
    ExpressionStatement statement,
    int index,
    Set<String> functionNames,
  ) {
    final expression = statement.expression;
    if (expression is! AssignmentExpression || expression.operator != '=') {
      return JsLibraryScopeResult.rejected(
        JsLibraryScopeError.unsupportedDeclaration,
        'JS 库顶层第 ${index + 1} 项不是允许的有名同步函数声明、'
        '字面量绑定或字面量赋值',
      );
    }
    final target = expression.left;
    if (target is! IdentifierExpression) {
      return const JsLibraryScopeResult.rejected(
        JsLibraryScopeError.unsupportedDeclaration,
        'JS 库顶层赋值语句只允许单标识符目标',
      );
    }
    final name = target.name;
    if (name.isEmpty || !_isResolvableIdentifier(name)) {
      return const JsLibraryScopeResult.rejected(
        JsLibraryScopeError.unsupportedDeclaration,
        'JS 库顶层赋值目标不是可解析标识符',
      );
    }
    if (_reservedFunctionNames.contains(name)) {
      return const JsLibraryScopeResult.rejected(
        JsLibraryScopeError.unsupportedDeclaration,
        'JS 库顶层赋值目标与宿主对象/危险属性同名',
      );
    }
    if (functionNames.contains(name)) {
      return const JsLibraryScopeResult.rejected(
        JsLibraryScopeError.unsupportedDeclaration,
        'JS 库顶层赋值目标与已声明函数名重复',
      );
    }
    final checked = _checkLiteralValue(expression.right, enforceLength: false);
    if (checked.error != null) {
      return JsLibraryScopeResult.rejected(checked.error!, checked.message!);
    }
    return null;
  }

  /// 校验单个顶层字面量绑定（`let`/`const`/`var` 单标识符）。
  ///
  /// 通过时返回绑定名与其字符串值总长度；失败时返回 [JsLibraryScopeResult]（同时
  /// 不写入 [bindingNames]，只有全部检查通过后才登记）。
  static ({String? name, int length, JsLibraryScopeResult? error})
  _checkLiteralBinding(
    VariableDeclaration statement,
    int index,
    Set<String> functionNames,
    Set<String> bindingNames,
  ) {
    ({String? name, int length, JsLibraryScopeResult? error}) reject(
      JsLibraryScopeError error,
      String message,
    ) => (
      name: null,
      length: 0,
      error: JsLibraryScopeResult.rejected(error, message),
    );

    final kind = statement.kind;
    if (kind != 'var' && kind != 'let' && kind != 'const') {
      return reject(
        JsLibraryScopeError.unsupportedDeclaration,
        'JS 库顶层第 ${index + 1} 项只允许 let/const/var 单标识符字面量绑定',
      );
    }
    final declarations = statement.declarations;
    if (declarations.length != 1) {
      return reject(
        JsLibraryScopeError.unsupportedDeclaration,
        'JS 库顶层字面量绑定只允许单个标识符',
      );
    }
    final declarator = declarations.single;
    final id = declarator.id;
    if (id is! IdentifierPattern) {
      return reject(
        JsLibraryScopeError.unsupportedDeclaration,
        'JS 库顶层字面量绑定不允许解构模式',
      );
    }
    final name = id.name;
    if (name.isEmpty || !_isResolvableIdentifier(name)) {
      return reject(
        JsLibraryScopeError.unsupportedDeclaration,
        'JS 库顶层字面量绑定名不是可解析标识符',
      );
    }
    if (_reservedFunctionNames.contains(name)) {
      return reject(
        JsLibraryScopeError.unsupportedDeclaration,
        'JS 库顶层字面量绑定名与宿主对象/危险属性同名',
      );
    }
    final init = declarator.init;
    if (init == null) {
      return reject(
        JsLibraryScopeError.unsupportedDeclaration,
        'JS 库顶层字面量绑定必须带静态字面量初始化',
      );
    }
    final checked = _checkLiteralValue(init, enforceLength: true);
    if (checked.error != null) {
      return reject(checked.error!, checked.message!);
    }
    if (functionNames.contains(name) || bindingNames.contains(name)) {
      return reject(
        JsLibraryScopeError.unsupportedDeclaration,
        'JS 库顶层字面量绑定名与已声明函数名或绑定名重复',
      );
    }
    bindingNames.add(name);
    return (name: name, length: checked.length, error: null);
  }

  /// 校验顶层允许的静态字面量。
  ///
  /// 允许基本字面量（字符串、无插值模板、数字、布尔、null、undefined）与仅由
  /// 它们递归组成的数组/对象字面量；不允许函数调用、成员访问、eval、函数/箭头
  /// 表达式、展开、计算属性、模板插值与正则字面量。通过时返回其中字符串值总
  /// 长度；[enforceLength] 为 true 时同时套用单值与控制字符限制。
  static ({int length, JsLibraryScopeError? error, String? message})
  _checkLiteralValue(Expression node, {required bool enforceLength}) {
    ({int length, JsLibraryScopeError? error, String? message}) fail(
      JsLibraryScopeError error,
      String message,
    ) => (length: 0, error: error, message: message);

    var total = 0;
    ({int length, JsLibraryScopeError? error, String? message}) visit(
      Expression value,
    ) {
      if (value is LiteralExpression) {
        switch (value.type) {
          case 'string':
          case 'template':
            final text = value.value;
            if (text is! String) {
              return fail(
                JsLibraryScopeError.unsupportedDeclaration,
                'JS 库顶层字面量中的字符串值不合法',
              );
            }
            if (_hasControlCharacter(text)) {
              return fail(
                JsLibraryScopeError.unsupportedDeclaration,
                'JS 库顶层字面量中的字符串值含控制字符',
              );
            }
            if (enforceLength && text.length > maxBindingValueLength) {
              return fail(
                JsLibraryScopeError.tooLarge,
                'JS 库顶层字面量中的字符串值超出长度上限'
                '（$maxBindingValueLength）',
              );
            }
            total += text.length;
            return (length: total, error: null, message: null);
          case 'number':
          case 'boolean':
          case 'null':
          case 'undefined':
            return (length: total, error: null, message: null);
          default:
            return fail(
              JsLibraryScopeError.unsupportedDeclaration,
              'JS 库顶层字面量只允许字符串/数字/布尔/null/undefined 基本字面量',
            );
        }
      }
      if (value is ArrayExpression) {
        for (final element in value.elements) {
          if (element == null) {
            return fail(
              JsLibraryScopeError.unsupportedDeclaration,
              'JS 库顶层数组字面量不允许空位',
            );
          }
          final result = visit(element);
          if (result.error != null) return result;
        }
        return (length: total, error: null, message: null);
      }
      if (value is ObjectExpression) {
        for (final property in value.properties) {
          if (property is! ObjectProperty ||
              property.computed ||
              property.kind != null) {
            return fail(
              JsLibraryScopeError.unsupportedDeclaration,
              'JS 库顶层对象字面量只允许普通静态属性',
            );
          }
          final key = property.key;
          final staticKey =
              key is IdentifierExpression ||
              (key is LiteralExpression &&
                  (key.type == 'string' || key.type == 'number'));
          if (!staticKey) {
            return fail(
              JsLibraryScopeError.unsupportedDeclaration,
              'JS 库顶层对象字面量的属性名只允许标识符或字符串/数字字面量',
            );
          }
          final result = visit(property.value);
          if (result.error != null) return result;
        }
        return (length: total, error: null, message: null);
      }
      return fail(
        JsLibraryScopeError.unsupportedDeclaration,
        'JS 库顶层字面量的值只允许基本字面量与嵌套数组/对象字面量',
      );
    }

    final result = visit(node);
    if (result.error != null) return result;
    return (length: total, error: null, message: null);
  }

  /// 提供与 [resolveTemplateValues] 一致的保留名预检：
  /// 只要预检结果中声明了宿主对象/危险属性名，即视为库整体不合法，
  /// 供纯静态调用方在不执行脚本的前提下复用同一判定。
  ///
  /// 内建对象名（`Object`/`Map`/`Date` 等）不在保留集内，允许库定义同名函数
  /// 局部遮蔽内建。
  static bool hasReservedIdentifiers(JsLibraryScopeResult result) =>
      result.identifiers.any(_reservedFunctionNames.contains);

  /// 拒绝是否来自「外部脚本 URL」（`scheme://`、`//host`、`data:` 或 JSON
  /// 映射）；调用方据此给出专用提示，专用文案见 [JsLibraryScopeResult.message]。
  static bool isExternalScriptUrl(JsLibraryScopeResult result) =>
      result.error == JsLibraryScopeError.scriptUrl;

  /// 同一模板的全部库入口共享一个预算；借用的 [execution] 不续期、不释放，
  /// 由调用方（持有者）负责 dispose。支持两种求值来源：
  /// - [evaluator]：受限求值器直接执行；未传 [execution] 时由本方法创建并
  ///   释放一份预算（旧调用行为不变）；
  /// - [evaluateRule]：原规则引擎回调，保留 `@js:` 路由、RuleContext、变量、
  ///   book/source 与诊断；[execution] 为 null 时走旧同步路径、不创建预算，
  ///   库函数异步规划等受影响路径仍会固定拒绝。
  ///
  /// [allowAsync] 省略时按本次实际持有的预算（[execution] 或 [evaluator]
  /// 创建的预算）决定；显式传入只在预算存在时生效。规划出异步入口但无预算
  /// 时，执行前固定拒绝，不把异步代码交给旧同步求值路径。
  static Future<Map<String, String>> evaluateFunctions(
    String librarySource,
    String template, {
    JsExecutionEvaluator? evaluator,
    Future<JsEvaluationResult> Function(
      String script,
      JsExecutionContext? execution,
    )?
    evaluateRule,
    required RuleContext context,
    Object? content,
    JsExecutionContext? execution,
    bool? allowAsync,
  }) async {
    final active = execution ?? evaluator?.beginExecution();
    final canRunAsync = active != null && (allowAsync ?? true);
    Future<JsEvaluationResult> invoke(String expression) async {
      final callback = evaluateRule;
      if (callback != null) {
        return callback(expression, active);
      }
      final direct = evaluator;
      if (direct != null && active != null) {
        return direct.evaluateWithExecution(
          expression,
          content: content,
          context: context,
          execution: active,
        );
      }
      throw const JsLibraryEvaluationFailed(<JsDiagnostic>[
        JsDiagnostic(
          code: RuleDiagnosticCode.capabilityUnsupported,
          message: '[js] 缺少可用的 JS 执行预算，库函数模板已拒绝',
          capability: 'js',
        ),
      ]);
    }

    Future<Map<String, String>> run() => resolveTemplateValues(
      librarySource,
      template,
      allowAsync: canRunAsync,
      evaluate: (expression) async {
        active?.checkActive();
        final result = await invoke(expression);
        active?.checkActive();
        if (result.diagnostics.isNotEmpty) {
          throw JsLibraryEvaluationFailed(result.diagnostics);
        }
        if (result.values.isEmpty) {
          // 原引擎回调保持旧的空值语义（null 使整个模板解析返回空映射）；
          // 直接求值器路径维持既有的空字符串语义。
          return evaluateRule != null ? null : '';
        }
        return result.values.first;
      },
    );

    try {
      if (active == null) {
        return await run();
      }
      active.checkActive();
      return await active.guard(run);
    } on LibraryAwaitRejected catch (error) {
      throw JsLibraryEvaluationFailed(<JsDiagnostic>[
        JsDiagnostic(
          code: RuleDiagnosticCode.jsException,
          message: '[js] 库函数异步规划被安全拒绝',
          capability: 'js',
          errorType: 'ASYNC_UNSAFE',
          reasonCode: _awaitRejectionReasonCodes.contains(error.diagnostic)
              ? error.diagnostic
              : null,
          scriptLine: error.scriptLine,
          scriptCol: error.scriptCol,
        ),
      ]);
    } finally {
      if (execution == null) active?.dispose();
    }
  }

  /// 解析模板中实际使用的内联 JS 库零参函数取值。
  ///
  /// [librarySource] 先经 [wrap] 预检；预检失败，或任何顶层函数名与宿主
  /// 对象/危险属性同名时整体拒绝。仅处理 [template] 中 `{{name()}}` 形态
  /// 且已在声明中存在的普通 JS 标识符零参调用，按首次出现顺序去重后逐个
  /// 求值，最多 [maxTemplateFunctionResolutions] 次；模板含控制字符、调用
  /// 数超限、[evaluate] 返回 null/抛错、取值含控制字符或模板定界符
  /// （`{{` / `}}`，防止递归插值）时整体拒绝并返回空映射。
  ///
  /// 不执行 [librarySource] 原文，也不联网：每次只把「[wrap] 的包装代码 +
  /// JSON 编码函数名」构造并经过 AST 校验的受限访问表达式交给 [evaluate]
  /// 既有受限求值回调执行。
  ///
  /// [allowAsync] 默认 false，保持旧同步入口兼容；为 false 且规划出异步入口
  /// 时在执行前固定抛 [LibraryAwaitRejected]（诊断码 `ASYNC_UNSAFE`），不会
  /// 降级执行或吞成空映射。只有持有共享执行预算的调用方才传 true。
  static Future<Map<String, String>> resolveTemplateValues(
    String librarySource,
    String template, {
    required Future<String?> Function(String expression) evaluate,
    bool allowAsync = false,
  }) async {
    if (_hasControlCharacter(template)) {
      return const <String, String>{};
    }
    final wrapped = wrap(librarySource);
    if (!wrapped.ok || wrapped.scopedCode == null) {
      return const <String, String>{};
    }
    final declared = wrapped.identifiers.toSet();
    if (declared.any(_reservedFunctionNames.contains)) {
      return const <String, String>{};
    }
    final names = _templateFunctionNames(template, declared);
    if (names == null || names.isEmpty) {
      return const <String, String>{};
    }
    final planned = _applyAwaitPlan(librarySource, wrapped, names);
    if (planned.error == JsLibraryScopeError.awaitRewriteRejected) {
      throw LibraryAwaitRejected(
        planned.message,
        scriptLine: planned.scriptLine,
        scriptCol: planned.scriptCol,
      );
    }
    final scopedCode = planned.scopedCode;
    if (!planned.ok || scopedCode == null) {
      throw const LibraryAwaitRejected('JS_LIB_AWAIT_STATIC_ANALYSIS');
    }
    if (planned.asyncNames.isNotEmpty && !allowAsync) {
      throw const LibraryAwaitRejected('ASYNC_UNSAFE');
    }
    final values = <String, String>{};
    for (final name in names) {
      final expression = _buildCallExpression(scopedCode, name);
      if (expression.length > maxLibraryLength ||
          !_isSafeZeroArgAccessExpression(expression, name)) {
        return const <String, String>{};
      }
      final String? value;
      try {
        value = await evaluate(expression);
      } on LibraryAwaitRejected {
        rethrow;
      } on JsLibraryEvaluationFailed {
        rethrow;
      } on JsExecutionStopped {
        rethrow;
      } catch (_) {
        return const <String, String>{};
      }
      if (value == null ||
          _hasControlCharacter(value) ||
          value.contains('{{') ||
          value.contains('}}')) {
        return const <String, String>{};
      }
      values[name] = value;
    }
    return Map<String, String>.unmodifiable(values);
  }

  /// 模板中真正使用且已声明的库函数名（按首次出现顺序去重）；超限返回 null。
  static List<String>? _templateFunctionNames(
    String template,
    Set<String> declared,
  ) {
    final names = <String>[];
    final seen = <String>{};
    var cursor = 0;
    while (true) {
      final open = template.indexOf('{{', cursor);
      if (open < 0) break;
      final close = template.indexOf('}}', open + 2);
      if (close < 0) break;
      final inner = template.substring(open + 2, close).trim();
      cursor = close + 2;
      final match = _templateFunctionCallPattern.firstMatch(inner);
      if (match == null) continue;
      final name = match.group(1)!;
      if (!declared.contains(name) || !seen.add(name)) continue;
      if (names.length >= maxTemplateFunctionResolutions) return null;
      names.add(name);
    }
    return names;
  }

  /// 构造交给受限求值器的零参访问调用表达式：`(<scopedCode>)[<json 函数名>]()`。
  static String _buildCallExpression(String scopedCode, String name) =>
      '($scopedCode)[${jsonEncode(name)}]()';

  /// 表达式是否只做「包装器映射 + JSON 字符串名称」的零参访问调用。
  static bool _isSafeZeroArgAccessExpression(String expression, String name) {
    try {
      final program = JSParser.parseString(expression);
      if (program.body.length != 1) return false;
      final statement = program.body.single;
      if (statement is! ExpressionStatement) return false;
      final call = statement.expression;
      if (call is! CallExpression || call.arguments.isNotEmpty) return false;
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

  /// 是否含 ASCII 控制字符（含换行、制表符与 DEL）。
  static bool _hasControlCharacter(String value) {
    for (final unit in value.codeUnits) {
      if (unit < 0x20 || unit == 0x7f) {
        return true;
      }
    }
    return false;
  }

  /// 函数名能否再次解析为同一个标识符（用于安全拼入包装代码）。
  static bool _isResolvableIdentifier(String name) {
    try {
      final expression = JSParser.parseExpression(name);
      return expression is IdentifierExpression && expression.name == name;
    } catch (_) {
      return false;
    }
  }

  /// 生成局部作用域包装代码：内层零参 IIFE 保留原函数声明顺序并返回函数名映射；
  /// 外层再对原映射做原型继承，使库内命名 `Object`/`globalThis` 的声明提升
  /// 不会遮蔽继承操作所用的受控全局。映射只引用函数值，不调用任何函数；
  /// 同名函数取最后一次声明。
  /// 原型仅继承求值器现有的受控全局对象，使 this 可访问已注入宿主；
  /// 函数仍为映射的自有属性，优先于原型同名属性，并保留 this 上的库内互调。
  static String _buildScopedCode(String source, List<String> identifiers) {
    final buffer = StringBuffer()
      ..writeln('(function () {')
      ..writeln('return Object.setPrototypeOf((function () {')
      ..writeln(source)
      ..writeln('return {');
    for (final name in identifiers) {
      buffer
        ..write('  ')
        ..write(jsonEncode(name))
        ..write(': ')
        ..write(name)
        ..writeln(',');
    }
    buffer
      ..writeln('};')
      ..writeln('})(), globalThis);')
      ..write('})()');
    return buffer.toString();
  }
}

/// 只携带求值器已脱敏的诊断；不复制来源文本或底层异常。
class JsLibraryEvaluationFailed implements Exception {
  const JsLibraryEvaluationFailed(this.diagnostics);

  final List<JsDiagnostic> diagnostics;

  @override
  String toString() => 'JsLibraryEvaluationFailed';
}
