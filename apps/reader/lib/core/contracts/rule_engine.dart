import '../engine/js_execution_context.dart' show JsExecutionContext;

/// 规则求值诊断错误码（字符串常量，供跨层传递与序列化）。
///
/// 调用方通过 [RuleDiagnosticCode] 的分类辅助方法（或 [JsDiagnostic.isError]）
/// 进行编程判别，不要匹配 [JsDiagnostic.message] 文案。
abstract final class RuleDiagnosticCode {
  // ---------------------------------------------------------- 能力未接入
  /// 通用能力未接入（如 JS 引擎、WebView）。
  static const String capabilityUnsupported = 'E_CAPABILITY_UNSUPPORTED';

  /// 宿主类未接入（如 `Packages.java.*`）。
  static const String classUnsupported = 'E_CLASS_UNSUPPORTED';

  /// 宿主类成员未接入。
  static const String memberUnsupported = 'E_MEMBER_UNSUPPORTED';

  /// 同成员的重载不存在。
  static const String overloadNotFound = 'E_OVERLOAD_NOT_FOUND';

  /// 权限不足（文件、网络、存储等宿主能力被拒绝）。
  static const String permissionDenied = 'E_PERMISSION_DENIED';

  // ---------------------------------------------------------- 执行失败
  /// JS 脚本执行异常（语法错误、运行时抛出等）。
  static const String jsException = 'E_JS_EXCEPTION';

  /// 规则内 HTTP 请求失败。
  static const String http = 'E_HTTP';

  /// 书源触发风控（HTTP 状态码 403 / 429）。
  ///
  /// 只按 HTTP 状态码判定（见 [isRiskControlStatus]），不解析响应正文或
  /// 自定义响应头；只影响诊断与重试决策。
  static const String riskControl = 'E_RISK_CONTROL';

  /// 风控细分原因码（与 [riskControl] 配套，供日志原因码白名单识别）。
  static const String riskControlReason = 'risk_control';

  /// 挑战页细分原因码（与 [riskControl] 配套，供日志原因码白名单识别）。
  ///
  /// 由挑战页识别器（`core/parser/challenge_detector.dart`）命中后写入，
  /// 与按 HTTP 状态码判定的 [riskControlReason] 区分，便于排查
  /// 「站点要求人机验证」类拦截。
  static const String riskControlChallengeReason = 'challenge';

  /// 加解密能力执行失败。
  static const String crypto = 'E_CRYPTO';

  /// 存储能力执行失败。
  static const String storage = 'E_STORAGE';

  /// 资源超限（内存、调用次数、结果大小等）。
  static const String resourceLimit = 'E_RESOURCE_LIMIT';

  // ---------------------------------------------------------- 超时与取消
  /// 求值超时。
  static const String timeout = 'E_TIMEOUT';

  /// 脚本预算（时间/步数）耗尽。
  static const String budgetExceeded = 'E_BUDGET_EXCEEDED';

  /// 宿主调用超时。
  static const String hostTimeout = 'E_HOST_TIMEOUT';

  /// 求值被取消。
  static const String cancelled = 'E_CANCELLED';

  // ---------------------------------------------------------- 规则层
  /// 缺少规则配置（配置里没有该规则字段）。
  static const String ruleMissing = 'E_RULE_MISSING';

  /// 规则执行成功但没有匹配结果（正常无匹配，不算错误）。
  static const String noMatch = 'E_NO_MATCH';

  /// 能力未接入类错误码集合。
  static const Set<String> unsupportedCodes = <String>{
    capabilityUnsupported,
    classUnsupported,
    memberUnsupported,
    overloadNotFound,
    permissionDenied,
  };

  /// 执行失败类错误码集合。
  static const Set<String> executionFailureCodes = <String>{
    jsException,
    http,
    riskControl,
    crypto,
    storage,
    resourceLimit,
  };

  /// 超时与取消类错误码集合。
  static const Set<String> timeoutOrCancelledCodes = <String>{
    timeout,
    budgetExceeded,
    hostTimeout,
    cancelled,
  };

  /// 该错误码是否属于「能力未接入」。
  static bool isUnsupported(String code) => unsupportedCodes.contains(code);

  /// 该错误码是否属于「执行失败」。
  static bool isExecutionFailure(String code) =>
      executionFailureCodes.contains(code);

  /// 该 HTTP 状态码是否属于风控（仅按状态码判定：403 / 429）。
  ///
  /// 不解析响应正文、不读自定义响应头，避免把「正文含 403/验证」误判为风控。
  static bool isRiskControlStatus(int? statusCode) =>
      statusCode == 403 || statusCode == 429;

  /// 该错误码是否属于「超时与取消」。
  static bool isTimeoutOrCancelled(String code) =>
      timeoutOrCancelledCodes.contains(code);

  /// 该错误码是否属于「缺规则」。
  static bool isRuleMissing(String code) => code == ruleMissing;

  /// 该错误码是否属于「正常无匹配」（不算错误）。
  static bool isNoMatch(String code) => code == noMatch;

  /// 该错误码是否代表一种错误（[noMatch] 不算错误）。
  static bool isError(String code) => code != noMatch;
}

/// 规则求值五态（外加成功态 [matched]）的编程判别枚举。
///
/// 五态：缺规则 [ruleMissing]、正常无匹配 [noMatch]、能力缺失
/// [capabilityUnsupported]、执行错误 [executionError]、超时 [timeout]。
enum RuleOutcome {
  /// 规则执行成功且有结果。
  matched,

  /// 规则执行成功但结果为空（正常无匹配，不算错误）。
  noMatch,

  /// 配置里没有该规则字段。
  ruleMissing,

  /// 所需能力未接入（JS 引擎、宿主类/成员、权限等）。
  capabilityUnsupported,

  /// 规则执行失败（HTTP、JS 异常、格式非法、正则异常等）。
  executionError,

  /// 求值超预算或被中断（超时、取消等）。
  timeout,
}

/// 根据诊断与结果值判别求值五态。
///
/// 优先级：超时 > 能力缺失 > 执行错误 > 缺规则 > 有值成功 > 正常无匹配。
/// [hasValues] 为 true 且没有错误类诊断时返回 [RuleOutcome.matched]。
RuleOutcome classifyRuleOutcome({
  required bool hasValues,
  Iterable<JsDiagnostic> diagnostics = const <JsDiagnostic>[],
}) {
  var unsupported = false;
  var failed = false;
  var missing = false;
  var timedOut = false;
  for (final diagnostic in diagnostics) {
    final code = diagnostic.code;
    if (RuleDiagnosticCode.isTimeoutOrCancelled(code)) {
      timedOut = true;
    } else if (RuleDiagnosticCode.isUnsupported(code)) {
      unsupported = true;
    } else if (RuleDiagnosticCode.isExecutionFailure(code)) {
      failed = true;
    } else if (RuleDiagnosticCode.isRuleMissing(code)) {
      missing = true;
    }
    // E_NO_MATCH 不算错误：不改变下面的成功/空结果判定。
  }
  if (timedOut) return RuleOutcome.timeout;
  if (unsupported) return RuleOutcome.capabilityUnsupported;
  if (failed) return RuleOutcome.executionError;
  if (missing) return RuleOutcome.ruleMissing;
  if (hasValues) return RuleOutcome.matched;
  // 显式 E_NO_MATCH 或未产生任何诊断的空结果，都归为正常无匹配。
  return RuleOutcome.noMatch;
}

/// 结构化求值诊断：跨规则引擎、JS 求值器与解析层传递。
class JsDiagnostic {
  const JsDiagnostic({
    required this.code,
    required this.message,
    this.capability,
    this.className,
    this.member,
    this.ruleField,
    this.scriptLine,
    this.scriptCol,
    this.elapsedMs,
    this.jsStack,
    this.errorType,
    this.reasonCode,
  });

  /// 错误码，取值见 [RuleDiagnosticCode]。
  final String code;

  /// 面向调试通道/日志的说明文案（调用方不应据文案判别）。
  final String message;

  /// 涉及的能力标识（如 `js`、`http`、`storage`、`webview`）。
  final String? capability;

  /// 涉及的宿主类名（如 `Packages.java.*` 的类名）。
  final String? className;

  /// 涉及的宿主类成员名。
  final String? member;

  /// 书源规则字段路径，如 `ruleSearch.bookList`。
  final String? ruleField;

  /// JS 脚本行号（1 起）。
  final int? scriptLine;

  /// JS 脚本列号（1 起）。
  final int? scriptCol;

  /// 本次求值耗时（毫秒）。
  final int? elapsedMs;

  /// JS 栈帧（如有）。
  final List<String>? jsStack;

  /// 脱敏异常类型（如有）：仅 Error、EvalError、RangeError、ReferenceError、
  /// SyntaxError、TypeError、URIError、TimeoutException 或 other，不含异常原文。
  final String? errorType;

  /// 可选的固定细分原因码；仅传递源码定义的枚举值，不承载脚本或异常原文。
  final String? reasonCode;

  /// 是否代表错误（[RuleDiagnosticCode.noMatch] 不算错误）。
  bool get isError => RuleDiagnosticCode.isError(code);

  /// 该诊断单独对应的求值结果态（无结果值上下文）。
  RuleOutcome get outcome =>
      classifyRuleOutcome(hasValues: false, diagnostics: <JsDiagnostic>[this]);

  @override
  String toString() {
    final buffer = StringBuffer('JsDiagnostic($code)');
    if (capability != null) buffer.write(' capability=$capability');
    if (className != null) buffer.write(' class=$className');
    if (member != null) buffer.write(' member=$member');
    if (ruleField != null) buffer.write(' field=$ruleField');
    if (scriptLine != null) {
      buffer.write(' line=$scriptLine');
      if (scriptCol != null) buffer.write(':$scriptCol');
    }
    if (elapsedMs != null) buffer.write(' elapsed=${elapsedMs}ms');
    buffer.write(': $message');
    return buffer.toString();
  }
}

/// 规则求值阶段标识（与解析器阶段一致）。
enum RulePhase { search, explore, bookInfo, toc, content }

/// 会话内共享的可变变量作用域。
///
/// 为后续 `@put:` / `@get:` 的会话传递与隔离预留：每个求值会话持有独立的
/// 作用域实例，会话之间不共享写入；初始值由 [RuleContext.variables] 复制而来。
abstract interface class RuleVariableScope {
  /// 读取变量，不存在时返回 null。
  Object? read(String key);

  /// 变量是否存在。
  bool contains(String key);

  /// 写入变量（`@put:` 等使用）。
  void write(String key, Object? value);

  /// 当前作用域快照（只读视图，供调试与结果回传）。
  Map<String, Object?> snapshot();
}

/// 规则求值会话契约：阶段标识、可变变量作用域与诊断收集入口。
///
/// 后续 Wave A2.5 接入时，求值调用方为每个阶段创建会话，将 [RuleRequest.session]
/// 透传给规则引擎与 JS 求值器；`@put:` 写入 [variables]，`@get:` 从 [variables]
/// 读取，诊断经 [addDiagnostic] 汇集。
abstract interface class RuleEvaluationSession {
  /// 当前阶段标识。
  RulePhase get phase;

  /// 当前会话独享的可变变量作用域。
  RuleVariableScope get variables;

  /// 会话内已收集的诊断（按产生顺序）。
  List<JsDiagnostic> get diagnostics;

  /// 追加一条诊断。
  void addDiagnostic(JsDiagnostic diagnostic);

  /// 追加多条诊断。
  void addDiagnostics(Iterable<JsDiagnostic> diagnostics);
}

/// 规则求值上下文：一次规则求值所需的页面与书源运行环境。
///
/// 仅定义契约，具体求值由后续 Wave 3B/3C 实现（XPath / CSS / JSONPath / 正则 / JS）。
class RuleContext {
  const RuleContext({
    this.baseUrl = '',
    this.sourceKey,
    this.variables = const <String, Object?>{},
    this.headers,
    this.sourceUrl,
    this.sourceVariable,
    this.bookKey,
    this.bookVariable,
    this.sourceHeaders = const <String, String>{},
    this.sourceEnabledCookieJar = false,
    this.sourceLoginUrl,
    this.sourceName,
    this.sourceLoginHeader,
    this.sourceLoginInfo,
    this.charset,
    this.xpathElementAsXml = false,
    this.cssElementAsHtml = false,
    this.rootElementAttributes = false,
    this.legadoUrlExtractor = false,
    this.book,
    this.chapter,
    this.title,
    this.src,
    this.nextChapterUrl,
    this.chapters = const <Map<String, dynamic>>[],
    this.rssArticle = false,
    this.fromBookInfo = false,
    this.paraIndex = 0,
    this.paraData,
    this.jsLib,
  });

  /// 当前页面 URL，用于相对 URL 解析。
  final String baseUrl;

  /// 所属书源的内部唯一键（旧书源默认等于 `bookSourceUrl`）。
  ///
  /// 同址异名书源的内部键各不相同，用于 `cache.*` 分区与 `sourceKey` 全局
  /// 隔离；真实书源 URL 见 [sourceUrl]，两者互不替代。
  final String? sourceKey;

  /// 书源变量（对应 JS 桥接的 source.get/put）。
  final Map<String, Object?> variables;

  /// 当前请求头（供 JS 规则读取）。
  final Map<String, String>? headers;

  /// 书源快照：书源持久字段 `bookSourceUrl`。
  ///
  /// 与内部 [sourceKey] 不同：同址异名条目的 [sourceKey] 可能是内部键，
  /// 而本字段始终是书源自身记录的原始地址，供 JS 规则 `source.getKey()` /
  /// 书源级脚本按 Legado 语义读取。
  final String? sourceUrl;

  /// 书源快照：书源持久字段 `variable`（书源级变量脚本文本）。
  ///
  /// 仅来自真实书源持久字段；书源未配置（或配置为空）时为 null。单次规则
  /// 求值的临时 [variables] 不会填充到这里。
  final String? sourceVariable;

  /// 书级变量分区键（`<内部 sourceKey>|<bookUrl>`）。
  ///
  /// 供 JS 桥 `book.putVariable` / `book.variableMap` 定位当前书的分区；
  /// 书籍不存在或地址缺失时为 null。与 [sourceKey] 不同：书级变量按书隔离，
  /// 同一书源下不同书各有分区。
  final String? bookKey;

  /// 书籍快照：书级变量持久列 `variable` 的 JSON 文本。
  ///
  /// 仅来自真实书籍持久字段；书籍未配置（或配置为空）时为 null。求值器
  /// 从 `JsBookVariableStore` 覆盖注入时优先读覆盖值，无覆盖时回退本值。
  final String? bookVariable;

  /// 书源快照：书源 `header` 中的公开请求头配置。
  ///
  /// 只包含 User-Agent、Accept、Accept-Language、Content-Type 等公开配置项，
  /// Cookie / Authorization 等敏感头不出现在快照中。默认空映射。
  final Map<String, String> sourceHeaders;

  /// 书源快照：书源持久字段 `enabledCookieJar`。
  ///
  /// true 时桥接层（`java.connect` / `java.ajax` / `java.get` / `java.post`）
  /// 把响应 `Set-Cookie` 写入共享 Cookie 存储；false 时不写入但既有 Cookie
  /// 仍随请求附带。默认 false：未显式声明时保持桥接层不写 Cookie 的既有行为。
  final bool sourceEnabledCookieJar;

  /// 书源快照：书源持久字段 `loginUrl`（登录地址 / 登录脚本文本）。
  ///
  /// 仅来自真实书源持久字段；书源未配置时为 null。供 JS 规则按 Legado
  /// 语义读取 `source.loginUrl`（部分书源会 `eval(String(source.loginUrl))`
  /// 执行登录脚本，或用它拼登录地址）。
  final String? sourceLoginUrl;

  /// 书源快照：书源名称（`bookSourceName`）。
  ///
  /// 供 JS 规则按 Legado 语义读取 `source.getTag()`；书源未配置或空白时
  /// 为 null，求值器注入空串。
  final String? sourceName;

  /// 书源登录请求头（`source.getLoginHeader()` 的初始快照）。
  ///
  /// 默认 null；由求值器从登录态存储覆盖注入，存储无覆盖条目时回退本值。
  final String? sourceLoginHeader;

  /// 书源登录信息（`source.getLoginInfo()` 的初始快照）。
  ///
  /// 默认 null；由求值器从登录态存储覆盖注入，存储无覆盖条目时回退本值。
  final String? sourceLoginInfo;

  /// 页面字符集（null 表示自动检测）。
  final String? charset;

  /// XPath 选中元素节点时是否返回序列化 XML。
  ///
  /// 列表/容器字段（如 bookList、chapterList、init）为 true，供后续字段
  /// 规则继续解析子元素；标量字段（默认 false）取元素文本，避免把标签
  /// 当作取值。
  final bool xpathElementAsXml;

  /// CSS 默认规则（含 `@css:`）在列表/容器字段上下文（如 bookList、
  /// chapterList、init）中，是否把命中的元素以 outerHtml 原样保留，交给
  /// 后续条目字段规则继续解析子元素（对应 [xpathElementAsXml] 的 CSS 路径）。
  final bool cssElementAsHtml;

  /// 当前 content 是否是列表条目元素 HTML（outerHtml）：CSS 默认规则中的
  /// 单段属性名（如 `title`、`href`）按条目根元素的同名属性取值。
  final bool rootElementAttributes;

  /// 默认 HTML 规则的末段按提取器求值，用于 Legado 目录地址标量。
  final bool legadoUrlExtractor;

  /// 当前书籍投影（供求值器向 JS 规则暴露 `book.*`）。
  ///
  /// 原样透传解析器产物，保留内部主键，不用 URL 替代；不包含敏感上下文。
  final Map<String, dynamic>? book;

  /// 当前章节投影（供求值器向 JS 规则暴露 `chapter.*`）。
  ///
  /// 原样透传解析器产物，保留内部主键，不用 URL 替代；不包含敏感上下文。
  final Map<String, dynamic>? chapter;

  /// Legado 全局 `title`：当前正文 / 目录标题。
  ///
  /// 默认 null，求值器注入空串；只取真实解析结果或只读快照里的标题，
  /// 不按 URL 或其它字段伪造。
  final String? title;

  /// Legado 全局 `src`：当前规则的上一步结果（规则输入内容）。
  ///
  /// 默认 null，求值器注入空串；解析器在已知上一步内容时传入。
  final String? src;

  /// Legado 全局 `nextChapterUrl`：正文下一页地址。
  ///
  /// 默认 null，求值器注入空串；由正文分页 `nextContentUrl` 的解析结果提供。
  final String? nextChapterUrl;

  /// Legado 全局 `chapters`：当前目录的章节只读投影。
  ///
  /// 默认空列表；每项只含公开的 `index` / `title` / `url`，由解析器经
  /// `buildJsChaptersBridge` 做规模上限与 URL 凭据剥离后传入。求值器按 JS
  /// 数组注入，脚本写入不回写宿主。
  final List<Map<String, dynamic>> chapters;

  /// Legado 全局 `rssArticle`：当前求值是否处于 RSS 文章解析上下文。
  ///
  /// 默认 false；求值器注入同名布尔全局（`fromBookInfo` 等同样注入），
  /// 脚本引用不再抛 ReferenceError，写入不回写宿主。
  final bool rssArticle;

  /// Legado 全局 `fromBookInfo` / `isFromBookInfo`：当前求值是否来自书籍详情页规则。
  ///
  /// 默认 false；`SourceParser` 在 `ruleBookInfo` 阶段传入 true，求值器注入
  /// 同名布尔全局（同时注入别名 `isFromBookInfo`）。
  final bool fromBookInfo;

  /// Legado 全局 `paraIndex`：当前段落序号（无段落上下文时为 0）。
  final int paraIndex;

  /// Legado 全局 `paraData`：当前段落文本（未提供时为 null，求值器注入空串）。
  final String? paraData;

  /// 书源内联库脚本文本（`jsLib`），供求值器注入共享 JS 库。
  ///
  /// 仅在书源真实配置了 `jsLib` 时非空；不包含敏感上下文。
  final String? jsLib;

  RuleContext withVariable(String key, Object? value) => RuleContext(
    baseUrl: baseUrl,
    sourceKey: sourceKey,
    variables: <String, Object?>{...variables, key: value},
    headers: headers,
    sourceUrl: sourceUrl,
    sourceVariable: sourceVariable,
    bookKey: bookKey,
    bookVariable: bookVariable,
    sourceHeaders: sourceHeaders,
    sourceEnabledCookieJar: sourceEnabledCookieJar,
    sourceLoginUrl: sourceLoginUrl,
    sourceName: sourceName,
    sourceLoginHeader: sourceLoginHeader,
    sourceLoginInfo: sourceLoginInfo,
    charset: charset,
    xpathElementAsXml: xpathElementAsXml,
    cssElementAsHtml: cssElementAsHtml,
    rootElementAttributes: rootElementAttributes,
    legadoUrlExtractor: legadoUrlExtractor,
    book: book,
    chapter: chapter,
    title: title,
    src: src,
    nextChapterUrl: nextChapterUrl,
    chapters: chapters,
    rssArticle: rssArticle,
    fromBookInfo: fromBookInfo,
    paraIndex: paraIndex,
    paraData: paraData,
    jsLib: jsLib,
  );

  /// 派生只改变 [xpathElementAsXml] 的上下文。
  RuleContext withXPathElementAsXml(bool value) => RuleContext(
    baseUrl: baseUrl,
    sourceKey: sourceKey,
    variables: variables,
    headers: headers,
    sourceUrl: sourceUrl,
    sourceVariable: sourceVariable,
    bookKey: bookKey,
    bookVariable: bookVariable,
    sourceHeaders: sourceHeaders,
    sourceEnabledCookieJar: sourceEnabledCookieJar,
    sourceLoginUrl: sourceLoginUrl,
    sourceName: sourceName,
    sourceLoginHeader: sourceLoginHeader,
    sourceLoginInfo: sourceLoginInfo,
    charset: charset,
    xpathElementAsXml: value,
    cssElementAsHtml: cssElementAsHtml,
    rootElementAttributes: rootElementAttributes,
    legadoUrlExtractor: legadoUrlExtractor,
    book: book,
    chapter: chapter,
    title: title,
    src: src,
    nextChapterUrl: nextChapterUrl,
    chapters: chapters,
    rssArticle: rssArticle,
    fromBookInfo: fromBookInfo,
    paraIndex: paraIndex,
    paraData: paraData,
    jsLib: jsLib,
  );

  /// 派生只改变 [cssElementAsHtml] 的上下文。
  RuleContext withCssElementAsHtml(bool value) => RuleContext(
    baseUrl: baseUrl,
    sourceKey: sourceKey,
    variables: variables,
    headers: headers,
    sourceUrl: sourceUrl,
    sourceVariable: sourceVariable,
    bookKey: bookKey,
    bookVariable: bookVariable,
    sourceHeaders: sourceHeaders,
    sourceEnabledCookieJar: sourceEnabledCookieJar,
    sourceLoginUrl: sourceLoginUrl,
    sourceName: sourceName,
    sourceLoginHeader: sourceLoginHeader,
    sourceLoginInfo: sourceLoginInfo,
    charset: charset,
    xpathElementAsXml: xpathElementAsXml,
    cssElementAsHtml: value,
    rootElementAttributes: rootElementAttributes,
    legadoUrlExtractor: legadoUrlExtractor,
    book: book,
    chapter: chapter,
    title: title,
    src: src,
    nextChapterUrl: nextChapterUrl,
    chapters: chapters,
    rssArticle: rssArticle,
    fromBookInfo: fromBookInfo,
    paraIndex: paraIndex,
    paraData: paraData,
    jsLib: jsLib,
  );

  /// 派生只改变 [rootElementAttributes] 的上下文。
  RuleContext withRootElementAttributes(bool value) => RuleContext(
    baseUrl: baseUrl,
    sourceKey: sourceKey,
    variables: variables,
    headers: headers,
    sourceUrl: sourceUrl,
    sourceVariable: sourceVariable,
    bookKey: bookKey,
    bookVariable: bookVariable,
    sourceHeaders: sourceHeaders,
    sourceEnabledCookieJar: sourceEnabledCookieJar,
    sourceLoginUrl: sourceLoginUrl,
    sourceName: sourceName,
    sourceLoginHeader: sourceLoginHeader,
    sourceLoginInfo: sourceLoginInfo,
    charset: charset,
    xpathElementAsXml: xpathElementAsXml,
    cssElementAsHtml: cssElementAsHtml,
    rootElementAttributes: value,
    legadoUrlExtractor: legadoUrlExtractor,
    book: book,
    chapter: chapter,
    title: title,
    src: src,
    nextChapterUrl: nextChapterUrl,
    chapters: chapters,
    rssArticle: rssArticle,
    fromBookInfo: fromBookInfo,
    paraIndex: paraIndex,
    paraData: paraData,
    jsLib: jsLib,
  );

  RuleContext withLegadoUrlExtractor() => RuleContext(
    baseUrl: baseUrl,
    sourceKey: sourceKey,
    variables: variables,
    headers: headers,
    sourceUrl: sourceUrl,
    sourceVariable: sourceVariable,
    bookKey: bookKey,
    bookVariable: bookVariable,
    sourceHeaders: sourceHeaders,
    sourceEnabledCookieJar: sourceEnabledCookieJar,
    sourceLoginUrl: sourceLoginUrl,
    sourceName: sourceName,
    sourceLoginHeader: sourceLoginHeader,
    sourceLoginInfo: sourceLoginInfo,
    charset: charset,
    xpathElementAsXml: xpathElementAsXml,
    cssElementAsHtml: cssElementAsHtml,
    rootElementAttributes: rootElementAttributes,
    legadoUrlExtractor: true,
    book: book,
    chapter: chapter,
    title: title,
    src: src,
    nextChapterUrl: nextChapterUrl,
    chapters: chapters,
    rssArticle: rssArticle,
    fromBookInfo: fromBookInfo,
    paraIndex: paraIndex,
    paraData: paraData,
    jsLib: jsLib,
  );

  /// 派生更新 Legado 宿主全局字段的上下文（未传入的字段保持当前值）。
  ///
  /// 供解析器在得到当前页标题或下一页地址后更新上下文，避免重复构造书源
  /// 快照；传入非 null 值才会覆盖。
  RuleContext withHostGlobals({
    String? title,
    String? src,
    String? nextChapterUrl,
    List<Map<String, dynamic>>? chapters,
    bool? rssArticle,
    bool? fromBookInfo,
    int? paraIndex,
    String? paraData,
  }) => RuleContext(
    baseUrl: baseUrl,
    sourceKey: sourceKey,
    variables: variables,
    headers: headers,
    sourceUrl: sourceUrl,
    sourceVariable: sourceVariable,
    bookKey: bookKey,
    bookVariable: bookVariable,
    sourceHeaders: sourceHeaders,
    sourceEnabledCookieJar: sourceEnabledCookieJar,
    sourceLoginUrl: sourceLoginUrl,
    sourceName: sourceName,
    sourceLoginHeader: sourceLoginHeader,
    sourceLoginInfo: sourceLoginInfo,
    charset: charset,
    xpathElementAsXml: xpathElementAsXml,
    cssElementAsHtml: cssElementAsHtml,
    rootElementAttributes: rootElementAttributes,
    legadoUrlExtractor: legadoUrlExtractor,
    book: book,
    chapter: chapter,
    title: title ?? this.title,
    src: src ?? this.src,
    nextChapterUrl: nextChapterUrl ?? this.nextChapterUrl,
    chapters: chapters ?? this.chapters,
    rssArticle: rssArticle ?? this.rssArticle,
    fromBookInfo: fromBookInfo ?? this.fromBookInfo,
    paraIndex: paraIndex ?? this.paraIndex,
    paraData: paraData ?? this.paraData,
    jsLib: jsLib,
  );
}

/// 规则求值结果模式。
enum RuleResultMode {
  /// 只取第一个结果（单值字段，如 name、author、coverUrl）。
  first,

  /// 取全部结果（列表字段，如 bookList、chapterList、content）。
  all,
}

/// 规则求值请求。
class RuleRequest {
  const RuleRequest({
    required this.rule,
    required this.content,
    this.context = const RuleContext(),
    this.mode = RuleResultMode.first,
    this.session,
    this.execution,
  });

  /// 规则字符串（Legado 规则语法，见规范第 1 节「规则语法」）。
  final String rule;

  /// 被解析的内容：String（HTML / JSON 文本）或已解析的 Map / List 等。
  final Object? content;

  final RuleContext context;
  final RuleResultMode mode;

  /// 所属求值会话（可选；Wave A2.5 接入前由调用方按需传入）。
  final RuleEvaluationSession? session;

  /// 可选：本次求值借用的共享 JS 执行预算。
  ///
  /// 调用方在需要让同一模板的多次求值共享一份预算时传入；预算由调用方
  /// 持有并负责 dispose，规则引擎只借用、不续期、不释放。默认 null 表示
  /// 保持既有求值路径不变。仅引用纯 Dart 的预算值类型，不引入运行副作用。
  final JsExecutionContext? execution;
}

/// 规则求值响应。
class RuleResponse {
  const RuleResponse({
    this.values = const <String>[],
    this.logs = const <String>[],
    this.diagnostics = const <JsDiagnostic>[],
  });

  /// 求值得到的字符串结果列表（单值模式最多一个）。
  final List<String> values;

  /// 求值过程日志（供调试通道输出）。
  final List<String> logs;

  /// 结构化诊断（空列表表示无诊断）。
  final List<JsDiagnostic> diagnostics;

  bool get isEmpty => values.isEmpty;
  String? get first => values.isEmpty ? null : values.first;

  /// 五态判别结果。
  RuleOutcome get outcome => classifyRuleOutcome(
    hasValues: values.isNotEmpty,
    diagnostics: diagnostics,
  );
}

/// 规则执行引擎契约（Wave 3B/3C 实现）。
abstract interface class RuleEngine {
  /// 对单条规则求值。实现需支持规范第 1 节中的规则语法与组合分隔符。
  Future<RuleResponse> evaluate(RuleRequest request);
}

/// 可选能力：规则引擎支持透传共享 JS 执行预算。
///
/// 仅实现 [RuleEngine.evaluate] 的第三方引擎保持原有同步路径兼容；需要共享
/// 预算的调用方先通过 [beginJsExecution] 取得预算，再交给
/// [evaluateWithExecution] 求值，引擎须把 [RuleRequest.execution] 透传给支持
/// 共享执行预算的 JS 求值器。不实现本接口时调用方应走旧同步路径，且库函数
/// 异步规划等受影响路径必须固定拒绝，不能把预算丢失后继续执行。
abstract interface class JsExecutionRuleEngine implements RuleEngine {
  /// 创建一份共享 JS 执行预算；引擎没有支持共享预算的求值器时返回 null。
  JsExecutionContext? beginJsExecution({
    Duration budget = const Duration(seconds: 30),
  });

  /// 使用 [request] 求值；[request.execution] 非空时由引擎透传共享预算。
  Future<RuleResponse> evaluateWithExecution(RuleRequest request);
}
