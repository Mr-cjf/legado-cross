/// 浏览器工具核心数据模型、常量与快照解析（纯 Dart，无插件依赖）。
///
/// Phase 0：供 WebView 控制器、BrowserService 与 MCP 注册层共用。
library;

import 'dart:convert';

/// 浏览器服务的固定上限与默认值。
abstract final class BrowserLimits {
  /// 待处理请求队列上限；超过时丢弃最旧的请求。
  static const int maxPending = 20;

  /// 待处理请求各字段的字符上限（按 Unicode rune 截断），防止提交内容无限增长，
  /// 也限制 `list_pending_browser_requests` 的返回体积。
  static const int maxPendingUrlChars = 2048;
  static const int maxPendingTitleChars = 200;
  static const int maxPendingTextChars = 2000;
  static const int maxPendingSelectionChars = 500;

  /// 页面快照默认最大字符数（按 Unicode rune 计）。
  static const int defaultMaxChars = 8000;

  /// 页面快照允许请求的最大字符数（与 SNAPSHOT_JS 的文本硬上限一致）。
  static const int maxSnapshotChars = 200000;

  /// `evalJs` 结果编码后的 UTF-8 字节上限（16 KiB）。
  static const int evalResultMaxBytes = 16 * 1024;

  /// `evalJs` 默认超时（秒）。
  static const int defaultEvalTimeoutSeconds = 10;

  /// `evalJs` 允许的最小超时（秒）。
  static const int minEvalTimeoutSeconds = 5;

  /// `evalJs` 允许的最大超时（秒）。
  static const int maxEvalTimeoutSeconds = 15;

  /// 导航默认超时；调用方可在 open 时单独覆盖。
  static const Duration defaultOpenTimeout = Duration(seconds: 20);

  /// 快照默认超时；调用方可在 snapshot 时单独覆盖。
  static const Duration defaultSnapshotTimeout = Duration(seconds: 10);

  /// 快照内链接、表单与单个表单字段的数量上限（与 SNAPSHOT_JS 一致）。
  static const int maxLinks = 200;
  static const int maxForms = 20;
  static const int maxFormFields = 100;

  /// 将调用方传入的 `evalJs` 超时秒数收敛到 5–15 秒；`null` 使用默认值。
  static int evalTimeoutSeconds(int? requested) {
    final value = requested ?? defaultEvalTimeoutSeconds;
    if (value < minEvalTimeoutSeconds) return minEvalTimeoutSeconds;
    if (value > maxEvalTimeoutSeconds) return maxEvalTimeoutSeconds;
    return value;
  }
}

/// 按 Unicode rune 截断字符串，不切断代理对；不追加省略号。
String truncateBrowserText(String value, int maxChars) {
  if (maxChars <= 0) return '';
  final runes = value.runes;
  if (runes.length <= maxChars) return value;
  return String.fromCharCodes(runes.take(maxChars));
}

/// 按 UTF-8 字节数截断字符串，结果仍是合法 UTF-8（最多 [maxBytes] 字节）。
String truncateUtf8Text(String value, int maxBytes) {
  if (maxBytes <= 0) return '';
  final bytes = utf8.encode(value);
  if (bytes.length <= maxBytes) return value;
  var end = maxBytes;
  while (end > 0 && (bytes[end] & 0xC0) == 0x80) {
    end--;
  }
  return utf8.decode(bytes.sublist(0, end));
}

/// 待处理请求类型（浏览器 → DSH）。
enum PendingBrowserRequestKind {
  makeSource('make_source'),
  ask('ask');

  const PendingBrowserRequestKind(this.wireValue);

  /// 线上/JSON 使用的字符串值。
  final String wireValue;

  /// 严格解析字符串值；未知值抛 [FormatException]。
  static PendingBrowserRequestKind parse(Object? raw) {
    for (final kind in values) {
      if (kind.wireValue == raw) return kind;
    }
    throw FormatException('未知的待处理请求类型: $raw');
  }
}

/// 待处理请求状态。
enum PendingBrowserRequestStatus {
  pending,
  claimed;

  /// 严格按名称解析；未知值抛 [FormatException]。
  static PendingBrowserRequestStatus parse(Object? raw) {
    for (final status in values) {
      if (status.name == raw) return status;
    }
    throw FormatException('未知的待处理请求状态: $raw');
  }
}

/// 浏览器侧发起、等待 DSH 处理的请求（不可变）。
final class PendingBrowserRequest {
  const PendingBrowserRequest({
    required this.id,
    required this.kind,
    required this.url,
    this.title = '',
    this.text = '',
    this.selection,
    required this.ts,
    this.status = PendingBrowserRequestStatus.pending,
  });

  final String id;

  final PendingBrowserRequestKind kind;

  final String url;

  final String title;

  final String text;

  /// 页面中选中的文本；未选中时为 `null`。
  final String? selection;

  final DateTime ts;

  final PendingBrowserRequestStatus status;

  /// 仅支持变更 [status]（认领时使用）。
  PendingBrowserRequest copyWith({PendingBrowserRequestStatus? status}) {
    return PendingBrowserRequest(
      id: id,
      kind: kind,
      url: url,
      title: title,
      text: text,
      selection: selection,
      ts: ts,
      status: status ?? this.status,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'kind': kind.wireValue,
    'url': url,
    'title': title,
    'text': text,
    if (selection != null) 'selection': selection,
    'ts': ts.toUtc().toIso8601String(),
    'status': status.name,
  };

  /// 严格解析；缺必需字段或类型不符时抛 [FormatException]。
  factory PendingBrowserRequest.fromJson(Map<String, Object?> json) {
    String requireString(String key) {
      final value = json[key];
      if (value is String) return value;
      throw FormatException('待处理请求字段 $key 必须为字符串');
    }

    String optionalString(String key, String fallback) {
      final value = json[key];
      if (value == null) return fallback;
      if (value is String) return value;
      throw FormatException('待处理请求字段 $key 必须为字符串');
    }

    final rawTs = json['ts'];
    if (rawTs is! String) {
      throw const FormatException('待处理请求字段 ts 必须为 ISO-8601 字符串');
    }
    final rawSelection = json['selection'];
    if (rawSelection != null && rawSelection is! String) {
      throw const FormatException('待处理请求字段 selection 必须为字符串');
    }
    return PendingBrowserRequest(
      id: requireString('id'),
      kind: PendingBrowserRequestKind.parse(json['kind']),
      url: requireString('url'),
      title: optionalString('title', ''),
      text: optionalString('text', ''),
      selection: rawSelection as String?,
      ts: DateTime.parse(rawTs),
      status: PendingBrowserRequestStatus.parse(json['status'] ?? 'pending'),
    );
  }
}

/// 页面表单中的一个控件描述（只含名称与类型，不包含值）。
final class BrowserFormField {
  const BrowserFormField({required this.name, this.type = 'text'});

  final String name;
  final String type;

  Map<String, Object?> toJson() => <String, Object?>{'name': name, 'type': type};

  factory BrowserFormField.fromJson(Map<String, Object?> json) {
    final rawName = json['name'];
    final rawType = json['type'];
    if (rawName != null && rawName is! String) {
      throw const FormatException('表单字段 name 必须为字符串');
    }
    if (rawType != null && rawType is! String) {
      throw const FormatException('表单字段 type 必须为字符串');
    }
    return BrowserFormField(
      name: rawName is String ? rawName : '',
      type: rawType is String && rawType.isNotEmpty ? rawType : 'text',
    );
  }
}

/// 页面表单快照。
final class BrowserForm {
  const BrowserForm({
    this.action = '',
    this.method = 'get',
    this.fields = const <BrowserFormField>[],
  });

  final String action;
  final String method;
  final List<BrowserFormField> fields;

  /// 仅保留前 [BrowserLimits.maxFormFields] 个字段；未超限返回自身。
  BrowserForm limited() {
    if (fields.length <= BrowserLimits.maxFormFields) return this;
    return BrowserForm(
      action: action,
      method: method,
      fields: fields.sublist(0, BrowserLimits.maxFormFields),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'action': action,
    'method': method,
    'fields': <Map<String, Object?>>[
      for (final field in fields) field.toJson(),
    ],
  };

  factory BrowserForm.fromJson(Map<String, Object?> json) {
    String readString(String key, String fallback) {
      final value = json[key];
      if (value == null) return fallback;
      if (value is String) return value;
      throw FormatException('表单字段 $key 必须为字符串');
    }

    final rawFields = json['fields'];
    final fields = <BrowserFormField>[];
    if (rawFields != null) {
      if (rawFields is! List) {
        throw const FormatException('表单 fields 必须为数组');
      }
      for (final raw in rawFields) {
        if (raw is! Map) {
          throw const FormatException('表单 fields 元素必须为对象');
        }
        fields.add(BrowserFormField.fromJson(_stringKeyedMap(raw)));
      }
    }
    return BrowserForm(
      action: readString('action', ''),
      method: readString('method', 'get'),
      fields: fields,
    );
  }
}

/// 页面链接快照。
final class BrowserLink {
  const BrowserLink({this.text = '', this.href = ''});

  final String text;
  final String href;

  Map<String, Object?> toJson() => <String, Object?>{'text': text, 'href': href};

  factory BrowserLink.fromJson(Map<String, Object?> json) {
    final rawText = json['text'];
    final rawHref = json['href'];
    if (rawText != null && rawText is! String) {
      throw const FormatException('链接 text 必须为字符串');
    }
    if (rawHref != null && rawHref is! String) {
      throw const FormatException('链接 href 必须为字符串');
    }
    return BrowserLink(
      text: rawText is String ? rawText : '',
      href: rawHref is String ? rawHref : '',
    );
  }
}

/// 页面结构快照。
///
/// 只包含可见文本、表单控件名称/类型与链接；不包含任何 Cookie 或表单值。
final class BrowserSnapshot {
  const BrowserSnapshot({
    this.url = '',
    this.title = '',
    this.readyState = '',
    this.text = '',
    this.forms = const <BrowserForm>[],
    this.links = const <BrowserLink>[],
    this.truncated = false,
  });

  final String url;
  final String title;
  final String readyState;
  final String text;
  final List<BrowserForm> forms;
  final List<BrowserLink> links;

  /// 内容是否被截断（text 超出 maxChars，或 forms/links/字段数超出上限）。
  final bool truncated;

  BrowserSnapshot copyWith({
    String? url,
    String? title,
    String? readyState,
    String? text,
    List<BrowserForm>? forms,
    List<BrowserLink>? links,
    bool? truncated,
  }) {
    return BrowserSnapshot(
      url: url ?? this.url,
      title: title ?? this.title,
      readyState: readyState ?? this.readyState,
      text: text ?? this.text,
      forms: forms ?? this.forms,
      links: links ?? this.links,
      truncated: truncated ?? this.truncated,
    );
  }

  /// 按 [maxChars] 与数量上限收敛快照；未发生截断时返回自身。
  BrowserSnapshot limited({int maxChars = BrowserLimits.defaultMaxChars}) {
    final limit = maxChars <= 0
        ? 0
        : (maxChars > BrowserLimits.maxSnapshotChars
              ? BrowserLimits.maxSnapshotChars
              : maxChars);
    final limitedText = truncateBrowserText(text, limit);
    var contentLimited = limitedText != text;

    var limitedLinks = links;
    if (links.length > BrowserLimits.maxLinks) {
      limitedLinks = links.sublist(0, BrowserLimits.maxLinks);
      contentLimited = true;
    }

    final limitedForms = <BrowserForm>[];
    for (var i = 0; i < forms.length; i++) {
      if (i >= BrowserLimits.maxForms) {
        contentLimited = true;
        break;
      }
      final form = forms[i];
      final limitedForm = form.limited();
      if (!identical(limitedForm, form)) {
        contentLimited = true;
      }
      limitedForms.add(limitedForm);
    }

    if (!contentLimited) return this;
    return copyWith(
      text: limitedText,
      forms: limitedForms,
      links: limitedLinks,
      truncated: true,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'url': url,
    'title': title,
    'readyState': readyState,
    'text': text,
    'forms': <Map<String, Object?>>[
      for (final form in forms) form.toJson(),
    ],
    'links': <Map<String, Object?>>[
      for (final link in links) link.toJson(),
    ],
    'truncated': truncated,
  };

  /// 只读取已知字段；未知字段（如多余的 cookies/cookie）会被忽略。
  factory BrowserSnapshot.fromJson(Map<String, Object?> json) {
    String readString(String key) {
      final value = json[key];
      if (value == null) return '';
      if (value is String) return value;
      throw FormatException('快照字段 $key 必须为字符串');
    }

    List<Object?> readList(String key) {
      final value = json[key];
      if (value == null) return const <Object?>[];
      if (value is List) return value;
      throw FormatException('快照字段 $key 必须为数组');
    }

    final forms = <BrowserForm>[];
    for (final raw in readList('forms')) {
      if (raw is! Map) {
        throw const FormatException('快照 forms 元素必须为对象');
      }
      forms.add(BrowserForm.fromJson(_stringKeyedMap(raw)));
    }
    final links = <BrowserLink>[];
    for (final raw in readList('links')) {
      if (raw is! Map) {
        throw const FormatException('快照 links 元素必须为对象');
      }
      links.add(BrowserLink.fromJson(_stringKeyedMap(raw)));
    }
    final rawTruncated = json['truncated'];
    return BrowserSnapshot(
      url: readString('url'),
      title: readString('title'),
      readyState: readString('readyState'),
      text: readString('text'),
      forms: forms,
      links: links,
      truncated: rawTruncated is bool && rawTruncated,
    );
  }
}

/// 解析 WebView `evaluateJavascript` 返回的快照结果（JSON 字符串或 Map）。
///
/// 只读取已知快照字段，未知字段（包括 Cookie）一律丢弃。
BrowserSnapshot parseBrowserSnapshot(
  Object? evaluationResult, {
  int maxChars = BrowserLimits.defaultMaxChars,
}) {
  Object? decoded;
  if (evaluationResult is String) {
    final raw = evaluationResult.trim();
    if (raw.isEmpty) {
      throw const FormatException('快照执行结果为空');
    }
    decoded = jsonDecode(raw);
    // 平台返回形状差异：部分 WebView（如 Android InAppWebView）会把 JS 返回的
    // JSON 字符串再包一层 JSON 字符串（"{\"url\":...}" 的双层编码），这里多解一次。
    if (decoded is String) {
      final inner = decoded.trim();
      if (inner.isEmpty) {
        throw const FormatException('快照执行结果为空');
      }
      decoded = jsonDecode(inner);
    }
  } else if (evaluationResult is Map) {
    decoded = evaluationResult;
  } else {
    throw FormatException('无法解析快照结果类型: ${evaluationResult.runtimeType}');
  }
  if (decoded is! Map) {
    throw const FormatException('快照结果必须为 JSON 对象');
  }
  return BrowserSnapshot.fromJson(
    _stringKeyedMap(decoded),
  ).limited(maxChars: maxChars);
}

Map<String, Object?> _stringKeyedMap(Map<Object?, Object?> raw) {
  final result = <String, Object?>{};
  for (final entry in raw.entries) {
    final key = entry.key;
    if (key is String) {
      result[key] = entry.value;
    }
  }
  return result;
}
