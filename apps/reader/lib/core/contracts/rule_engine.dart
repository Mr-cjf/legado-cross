/// 规则求值上下文：一次规则求值所需的页面与书源运行环境。
///
/// 仅定义契约，具体求值由后续 Wave 3B/3C 实现（XPath / CSS / JSONPath / 正则 / JS）。
class RuleContext {
  const RuleContext({
    this.baseUrl = '',
    this.sourceKey,
    this.variables = const <String, Object?>{},
    this.headers,
    this.charset,
  });

  /// 当前页面 URL，用于相对 URL 解析。
  final String baseUrl;

  /// 所属书源主键（bookSourceUrl）。
  final String? sourceKey;

  /// 书源变量（对应 JS 桥接的 source.get/put）。
  final Map<String, Object?> variables;

  /// 当前请求头（供 JS 规则读取）。
  final Map<String, String>? headers;

  /// 页面字符集（null 表示自动检测）。
  final String? charset;

  RuleContext withVariable(String key, Object? value) => RuleContext(
    baseUrl: baseUrl,
    sourceKey: sourceKey,
    variables: <String, Object?>{...variables, key: value},
    headers: headers,
    charset: charset,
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
  });

  /// 规则字符串（Legado 规则语法，见规范第 1 节「规则语法」）。
  final String rule;

  /// 被解析的内容：String（HTML / JSON 文本）或已解析的 Map / List 等。
  final Object? content;

  final RuleContext context;
  final RuleResultMode mode;
}

/// 规则求值响应。
class RuleResponse {
  const RuleResponse({
    this.values = const <String>[],
    this.logs = const <String>[],
  });

  /// 求值得到的字符串结果列表（单值模式最多一个）。
  final List<String> values;

  /// 求值过程日志（供调试通道输出）。
  final List<String> logs;

  bool get isEmpty => values.isEmpty;
  String? get first => values.isEmpty ? null : values.first;
}

/// 规则执行引擎契约（Wave 3B/3C 实现）。
abstract interface class RuleEngine {
  /// 对单条规则求值。实现需支持规范第 1 节中的规则语法与组合分隔符。
  Future<RuleResponse> evaluate(RuleRequest request);
}
