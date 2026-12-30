/// 书源 → 引擎能力静态审计器（纯 Dart CLI，不执行任何脚本、不发起网络请求）。
///
/// 扫描一份 Legado 书源 JSON 的规则字段（`exploreUrl`、`loginCheckJs`、
/// `searchUrl`、`ruleSearch`、`ruleBookInfo`、`ruleToc`、`ruleContent`、
/// `ruleExplore`），按内置能力表匹配出「这份书源用到了哪些能力」，
/// 逐条给出能力名 / 状态 / 命中字段 / 风险提示，末尾汇总风险等级。
///
/// 用法：
/// ```
/// dart run tool/source_audit/audit.dart --source /tmp/icu-source.json
/// dart run tool/source_audit/audit.dart --source /tmp/icu-source.json --json
/// LEGADO_ACCEPTANCE_SOURCE=/tmp/icu-source.json dart run tool/source_audit/audit.dart
/// ```
///
/// 局限（详见同目录 README.md）：静态文本匹配，动态拼接出来的 JS 能力
/// （如 `java["con" + "nect"]`、运行时才出现的 `result.body()`）会漏报；
/// 结果只作风险提示，不能当作放行凭证。
library;

import 'dart:convert';
import 'dart:io';

/// 书源 JSON 的路径来源环境变量（与 live_acceptance harness 共用）。
const String kEnvSource = 'LEGADO_ACCEPTANCE_SOURCE';

/// 被扫描的书源顶级字段（顺序即报告里的稳定顺序）。
const List<String> kScannedFields = <String>[
  'exploreUrl',
  'loginCheckJs',
  'searchUrl',
  'ruleSearch',
  'ruleBookInfo',
  'ruleToc',
  'ruleContent',
  'ruleExplore',
];

/// 只在这两个顶级字段里出现的文本按 JS 脚本对待：不做选择器语法匹配，
/// 避免把 JS 的 `&&` / `||` 误报成选择器组合语法。
const Set<String> kJsTopLevelFields = <String>{'exploreUrl', 'loginCheckJs'};

const String kStatusSupported = '支持';
const String kStatusPartial = '部分';
const String kStatusUnsupported = '不支持';

const String kRiskNone = '无风险';
const String kRiskCaution = '需注意';

/// 一条内置能力：能力名 / 状态 / 风险提示 / 匹配模式。
///
/// [selectorOnly] 为真时只对非 JS 文本生效（选择器语法）；[imageStyleOnly]
/// 为真时不走正则，改由 [matchImageStyle] 判定（`ruleContent.imageStyle`
/// 取值为 `FULL`）。
class CapabilityRule {
  CapabilityRule({
    required this.name,
    required this.status,
    required this.hint,
    required List<String> patterns,
    this.selectorOnly = false,
    this.imageStyleOnly = false,
  }) : patterns = patterns
            .map((String p) => RegExp(p, caseSensitive: false))
            .toList(growable: false);

  final String name;
  final String status;
  final String hint;
  final List<RegExp> patterns;
  final bool selectorOnly;
  final bool imageStyleOnly;

  bool matches(String text) {
    for (final RegExp p in patterns) {
      if (p.hasMatch(text)) return true;
    }
    return false;
  }
}

/// 能力表：状态口径对齐 `docs/compat/legado-capability-matrix.md` 的当前工作区
/// 实现（含 1.0.6+7 之后的本地开发条目）。**不区分已发布版本**，只反映本仓库
/// 当前工作区能力。
final List<CapabilityRule> kCapabilityRules = <CapabilityRule>[
  // ---- JS 宿主：响应对象成员（result.*）----
  CapabilityRule(
    name: 'result.body()',
    status: kStatusSupported,
    hint: '仅 loginCheckJs 生效（token 级改写为 result.body 属性）；'
        '其它规则脚本里 result 是纯字符串，没有该成员',
    patterns: <String>[r'\bresult\s*\.\s*body\b'],
  ),
  CapabilityRule(
    name: 'result.url()',
    status: kStatusSupported,
    hint: '仅 loginCheckJs 生效（改写为 result.url 属性）；'
        '其它规则脚本里 result 是纯字符串',
    patterns: <String>[r'\bresult\s*\.\s*url\b'],
  ),
  CapabilityRule(
    name: 'result.code()',
    status: kStatusSupported,
    hint: '仅 loginCheckJs 生效（改写为 result.statusCode）；'
        'java.connect 响应对象另有 code() 方法',
    patterns: <String>[r'\bresult\s*\.\s*code\b'],
  ),
  CapabilityRule(
    name: 'result.message()',
    status: kStatusPartial,
    hint: '仅 loginCheckJs 生效，且经注入的辅助函数改写；'
        '脚本拿不到真实响应 message 时为空串',
    patterns: <String>[r'\bresult\s*\.\s*message\b'],
  ),
  CapabilityRule(
    name: 'result.headers()',
    status: kStatusSupported,
    hint: '仅 loginCheckJs 生效；只暴露白名单公开响应头，凭据头不可见',
    patterns: <String>[r'\bresult\s*\.\s*headers\b'],
  ),
  CapabilityRule(
    name: 'result.isSuccessful()',
    status: kStatusPartial,
    hint: '仅 loginCheckJs 生效（改写为注入辅助函数，按 2xx 判定）',
    patterns: <String>[r'\bresult\s*\.\s*isSuccessful\b'],
  ),

  // ---- JS 宿主：java.* / cookie.* / Jsoup / JSON ----
  CapabilityRule(
    name: 'java.connect',
    status: kStatusPartial,
    hint: 'Promise 形态（无同步返回）；需注入 httpClient 且书源基址为公网 HTTP(S)；'
        '仅同源、禁 userinfo、单次 20s、每次求值 ≤32 请求、响应超 2 MiB 拒绝',
    patterns: <String>[r'\bjava\s*\.\s*connect\b'],
  ),
  CapabilityRule(
    name: 'java.ajax',
    status: kStatusPartial,
    hint: 'Promise 形态，结算为响应正文文本（超 2 MiB 字符截断）；'
        '同源/公网校验与请求上限同 java.connect',
    patterns: <String>[r'\bjava\s*\.\s*ajax\b'],
  ),
  CapabilityRule(
    name: 'java.startBrowserAwait',
    status: kStatusPartial,
    hint: '仅 Android 可用（WebView 弹窗让人机验证）；非 Android 固定返回 '
        'E_CAPABILITY_UNSUPPORTED；url 需与书源同源',
    patterns: <String>[r'\bjava\s*\.\s*startBrowserAwait\b'],
  ),
  CapabilityRule(
    name: 'java.longToast',
    status: kStatusPartial,
    hint: '仅在提供 onToast 回调或显式 enableToast 时注入；'
        '默认注入表不包含，未开启时调用得到 E_JS_EXCEPTION',
    patterns: <String>[r'\bjava\s*\.\s*longToast\b'],
  ),
  CapabilityRule(
    name: 'cookie.removeCookie',
    status: kStatusSupported,
    hint: '同源校验：目标需与书源同 scheme/host/有效端口，'
        '否则 E_PERMISSION_DENIED 且不触碰 CookieStore',
    patterns: <String>[r'\bcookie\s*\.\s*removeCookie\b'],
  ),
  CapabilityRule(
    name: 'org.jsoup.Jsoup',
    status: kStatusPartial,
    hint: '最小子集（需显式 enableJsoup）；选择器走 package:html，'
        '不支持 :contains/:matches 等 Jsoup 专有伪类；HTML 超 2 MiB 截断、'
        '单次 select 最多 5000 条',
    patterns: <String>[r'\borg\s*\.\s*jsoup\s*\.\s*Jsoup\b'],
  ),
  CapabilityRule(
    name: 'JSON.stringify',
    status: kStatusSupported,
    hint: 'js_interpreter 内置 JSON 全局；对象序列化受解释器支持的类型限制',
    patterns: <String>[r'\bJSON\s*\.\s*stringify\b'],
  ),

  // ---- 选择器语法（仅非 JS 文本）----
  CapabilityRule(
    name: '&&',
    status: kStatusSupported,
    hint: '标量上下文首项拼接 / all 按索引合并；列表容器上下文按分支顺序追加',
    patterns: <String>[r'&&'],
    selectorOnly: true,
  ),
  CapabilityRule(
    name: '||',
    status: kStatusSupported,
    hint: '取首个非空分支；全部分支为空返回空',
    patterns: <String>[r'\|\|'],
    selectorOnly: true,
  ),
  CapabilityRule(
    name: '[-1]/[-2]',
    status: kStatusSupported,
    hint: '负索引按列表长度归一；归一后越界返回空',
    patterns: <String>[r'\[-\d+\]'],
    selectorOnly: true,
  ),
  CapabilityRule(
    name: '@html',
    status: kStatusSupported,
    hint: '取元素 outerHtml',
    patterns: <String>[r'@\s*html\b'],
    selectorOnly: true,
  ),
  CapabilityRule(
    name: '@text',
    status: kStatusSupported,
    hint: '取元素聚合文本',
    patterns: <String>[r'@\s*text\b'],
    selectorOnly: true,
  ),
  CapabilityRule(
    name: 'id.xxx',
    status: kStatusSupported,
    hint: 'Legado CSS 默认规则前缀（只转换开头一段）',
    patterns: <String>[r'\bid\.[A-Za-z0-9_-]+'],
    selectorOnly: true,
  ),
  CapabilityRule(
    name: 'p.1',
    status: kStatusPartial,
    hint: 'tag.N / tag.-N 索引写法（等价 children[N]），语义待验证；'
        '中间索引与 children. 前缀不支持',
    patterns: <String>[r'\b[A-Za-z][A-Za-z0-9_-]*\.-?\d+\b'],
    selectorOnly: true,
  ),

  // ---- 模板占位 ----
  CapabilityRule(
    name: '{{book.name}}',
    status: kStatusPartial,
    hint: 'book 只在调用方传入只读快照时注入（ruleBookInfo 阶段、阅读器目录/'
        '正文阶段）；搜索阶段没有 book 上下文',
    patterns: <String>[r'\{\{\s*book\s*\.\s*name\s*\}\}'],
  ),
  CapabilityRule(
    name: '{{book.coverUrl}}',
    status: kStatusPartial,
    hint: 'book 只在调用方传入只读快照时注入；coverUrl 的 userinfo 被剥离',
    patterns: <String>[r'\{\{\s*book\s*\.\s*coverUrl\s*\}\}'],
  ),
  CapabilityRule(
    name: '{{page}}',
    status: kStatusSupported,
    hint: 'URL 模板单次白名单展开，保留页码语义',
    patterns: <String>[r'\{\{\s*page\s*\}\}'],
  ),

  // ---- 正文规则取值 ----
  CapabilityRule(
    name: 'imageStyle FULL',
    status: kStatusPartial,
    hint: '只改变图文块判定（FULL 且正文含 <img 时走图文块），未接入渲染',
    patterns: <String>[],
    imageStyleOnly: true,
  ),
];

/// 一条命中：能力 + 状态 + 风险提示 + 命中的字段路径（去重、按扫描顺序）。
class AuditHit {
  const AuditHit({
    required this.capability,
    required this.status,
    required this.hint,
    required this.fields,
  });

  final String capability;
  final String status;
  final String hint;
  final List<String> fields;
}

/// 审计结果。
class AuditReport {
  const AuditReport({
    required this.sourceName,
    required this.sourceUrl,
    required this.scannedFields,
    required this.hits,
  });

  final String? sourceName;
  final String? sourceUrl;

  /// 书源里实际存在、被纳入扫描的顶级字段。
  final List<String> scannedFields;

  final List<AuditHit> hits;

  int countStatus(String status) =>
      hits.where((AuditHit h) => h.status == status).length;

  /// 风险汇总：任一命中不是「支持」即「需注意」；无命中视为「无风险」。
  String get risk => hits.any((AuditHit h) => h.status != kStatusSupported)
      ? kRiskCaution
      : kRiskNone;

  Map<String, Object?> toJson() => <String, Object?>{
        'source': <String, Object?>{
          'name': sourceName,
          'url': sourceUrl,
        },
        'scannedFields': scannedFields,
        'hits': hits
            .map((AuditHit h) => <String, Object?>{
                  'capability': h.capability,
                  'status': h.status,
                  'fields': h.fields,
                  'hint': h.hint,
                })
            .toList(growable: false),
        'summary': <String, Object?>{
          'total': hits.length,
          'supported': countStatus(kStatusSupported),
          'partial': countStatus(kStatusPartial),
          'unsupported': countStatus(kStatusUnsupported),
          'risk': risk,
        },
      };
}

class _FieldText {
  const _FieldText({
    required this.path,
    required this.text,
    required this.isJs,
    required this.isImageStyle,
  });

  final String path;
  final String text;
  final bool isJs;
  final bool isImageStyle;
}

/// 静态审计一份书源 JSON（已是解码后的 Map，未解码返回空报告）。
AuditReport auditSource(Object? json) {
  if (json is! Map) {
    return const AuditReport(
      sourceName: null,
      sourceUrl: null,
      scannedFields: <String>[],
      hits: <AuditHit>[],
    );
  }
  final texts = <_FieldText>[];
  final scanned = <String>[];
  for (final String field in kScannedFields) {
    if (!json.containsKey(field)) continue;
    scanned.add(field);
    _collect(json[field], field, texts);
  }

  final hitFields = <String, List<String>>{};
  for (final _FieldText t in texts) {
    for (final CapabilityRule rule in kCapabilityRules) {
      if (rule.selectorOnly && t.isJs) continue;
      final bool matched = rule.imageStyleOnly
          ? (t.isImageStyle && t.text.trim().toUpperCase() == 'FULL')
          : rule.matches(t.text);
      if (!matched) continue;
      final List<String> paths =
          hitFields.putIfAbsent(rule.name, () => <String>[]);
      if (!paths.contains(t.path)) paths.add(t.path);
    }
  }

  final hits = <AuditHit>[];
  for (final CapabilityRule rule in kCapabilityRules) {
    final List<String>? paths = hitFields[rule.name];
    if (paths == null || paths.isEmpty) continue;
    hits.add(AuditHit(
      capability: rule.name,
      status: rule.status,
      hint: rule.hint,
      fields: paths,
    ));
  }
  return AuditReport(
    sourceName: json['bookSourceName'] is String
        ? json['bookSourceName'] as String
        : null,
    sourceUrl:
        json['bookSourceUrl'] is String ? json['bookSourceUrl'] as String : null,
    scannedFields: scanned,
    hits: hits,
  );
}

void _collect(Object? value, String path, List<_FieldText> out) {
  if (value is String) {
    out.add(_FieldText(
      path: path,
      text: value,
      isJs: _looksLikeJs(path, value),
      isImageStyle: path == 'ruleContent.imageStyle' ||
          path.endsWith('.imageStyle'),
    ));
    return;
  }
  if (value is Map) {
    value.forEach((Object? k, Object? v) {
      _collect(v, path.isEmpty ? '$k' : '$path.$k', out);
    });
    return;
  }
  if (value is List) {
    for (int i = 0; i < value.length; i++) {
      _collect(value[i], '$path[$i]', out);
    }
  }
}

bool _looksLikeJs(String path, String text) {
  final String top = path.split('.').first;
  if (kJsTopLevelFields.contains(top)) return true;
  final String t = text.trimLeft();
  return t.startsWith('<js>') ||
      t.startsWith('@js:') ||
      t.toLowerCase().startsWith('javascript:');
}

/// 解析命令行参数。
class AuditArgs {
  const AuditArgs({this.source, this.json = false, this.help = false});

  final String? source;
  final bool json;
  final bool help;
}

const String kUsage = '''
用法：dart run tool/source_audit/audit.dart --source <书源.json> [--json]
      LEGADO_ACCEPTANCE_SOURCE=<书源.json> dart run tool/source_audit/audit.dart

  --source <path>   书源 JSON 路径（缺省读环境变量 LEGADO_ACCEPTANCE_SOURCE）
  --json            输出 JSON 报告（默认输出文本报告）
  -h, --help        显示本帮助''';

/// 解析参数；未知参数抛 [FormatException]。
AuditArgs parseAuditArgs(List<String> args) {
  String? source;
  bool json = false;
  bool help = false;
  for (int i = 0; i < args.length; i++) {
    final String a = args[i];
    if (a == '-h' || a == '--help') {
      help = true;
    } else if (a == '--json') {
      json = true;
    } else if (a == '--source') {
      if (i + 1 >= args.length) {
        throw const FormatException('--source 缺少路径参数');
      }
      source = args[++i];
    } else if (a.startsWith('--source=')) {
      source = a.substring('--source='.length);
    } else {
      throw FormatException('未知参数：$a');
    }
  }
  return AuditArgs(source: source, json: json, help: help);
}

/// 渲染文本报告：每个命中能力一行（状态 / 能力 / 字段 / 风险），末尾汇总。
String renderTextReport(AuditReport report) {
  final StringBuffer buf = StringBuffer();
  buf.writeln('== 书源能力静态审计 ==');
  final String name = report.sourceName?.trim().isNotEmpty == true
      ? report.sourceName!
      : '(未命名书源)';
  final String url =
      report.sourceUrl?.trim().isNotEmpty == true ? report.sourceUrl! : '(无 URL)';
  buf.writeln('书源：$name（$url）');
  buf.writeln(
    '扫描字段：${report.scannedFields.isEmpty ? '(无)' : report.scannedFields.join('、')}',
  );
  if (report.hits.isEmpty) {
    buf.writeln('命中能力（0）：无');
  } else {
    buf.writeln('命中能力（${report.hits.length}）：');
    for (final AuditHit h in report.hits) {
      buf.writeln(
        '  [${h.status}] ${h.capability} | 字段：${h.fields.join('、')} | 风险：${h.hint}',
      );
    }
  }
  buf.writeln(
    '汇总：命中 ${report.hits.length} 项（支持 ${report.countStatus(kStatusSupported)}'
    ' / 部分 ${report.countStatus(kStatusPartial)}'
    ' / 不支持 ${report.countStatus(kStatusUnsupported)}）→ ${report.risk}',
  );
  return buf.toString();
}

/// 渲染 JSON 报告（2 空格缩进）。
String renderJsonReport(AuditReport report) =>
    const JsonEncoder.withIndent('  ').convert(report.toJson());

/// 读取书源文件并审计；文件缺失/非法 JSON 抛异常给调用方。
AuditReport auditFile(String path) {
  final String raw = File(path).readAsStringSync();
  return auditSource(jsonDecode(raw));
}

Future<void> main(List<String> args) async {
  final AuditArgs parsed;
  try {
    parsed = parseAuditArgs(args);
  } on FormatException catch (e) {
    stderr.writeln('错误：${e.message}');
    stderr.writeln(kUsage);
    exitCode = 2;
    return;
  }
  if (parsed.help) {
    stdout.writeln(kUsage);
    return;
  }
  final String path = (parsed.source ??
          Platform.environment[kEnvSource]?.trim() ??
          '')
      .trim();
  if (path.isEmpty) {
    stderr.writeln('错误：缺少书源路径（--source <path> 或环境变量 $kEnvSource）');
    stderr.writeln(kUsage);
    exitCode = 2;
    return;
  }
  final AuditReport report;
  try {
    report = auditFile(path);
  } catch (e) {
    stderr.writeln('错误：读取或解析书源失败：$e');
    exitCode = 2;
    return;
  }
  stdout.write(parsed.json ? '${renderJsonReport(report)}\n' : renderTextReport(report));
}
