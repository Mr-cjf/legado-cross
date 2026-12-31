// 书源联网验收的 record / replay 双轨支持。
//
// - [ReplaySourceHttpClient]：从 JSON fixture 读 `{url: {statusCode, headers,
//   body, ...}}` 响应，完全离线地跑同一套解析与断言；未命中 URL 抛
//   [ReplayMissException]（消息含 URL 与 fixture 规模）。
// - [RecordingSourceHttpClient]：包装真实 HTTP 客户端，记录每个 URL 的响应
//   并脱敏（移除 set-cookie / cookie / authorization 等敏感头），落盘为
//   fixture 供回放。
//
// fixture 是真实站点响应快照：**不入库**，且会随时间过期（页面改版后回放
// 会失败或数值漂移），仅用于本地/CI 临时复现与回归对比。fixture 顶层以
// `_` 开头的键（如 `_meta`）是元数据，加载时忽略。
import 'dart:convert';
import 'dart:io';

import 'package:legado_cross/core/contracts/source_http_client.dart';

/// 需要从 fixture 中剔除的敏感响应头（大小写不敏感）。
const Set<String> _sensitiveResponseHeaders = <String>{
  'set-cookie',
  'cookie',
  'cookie2',
  'authorization',
  'proxy-authorization',
  'www-authenticate',
  'proxy-authenticate',
};

/// 对响应头做脱敏：移除 Cookie / 鉴权类响应头，其余原样保留。
Map<String, String> sanitizeResponseHeadersForFixture(
  Map<String, String> headers,
) {
  final out = <String, String>{};
  for (final entry in headers.entries) {
    if (_sensitiveResponseHeaders.contains(entry.key.trim().toLowerCase())) {
      continue;
    }
    out[entry.key] = entry.value;
  }
  return out;
}

String? _headerIgnoreCase(Map<String, String> headers, String name) {
  final target = name.toLowerCase();
  for (final entry in headers.entries) {
    if (entry.key.trim().toLowerCase() == target) return entry.value;
  }
  return null;
}

/// fixture 中的一条响应记录。
class ReplayEntry {
  const ReplayEntry({
    required this.statusCode,
    required this.body,
    this.headers = const <String, String>{},
    this.contentType,
    this.charset,
    this.finalUrl,
  });

  final int statusCode;
  final String body;
  final Map<String, String> headers;

  /// 响应 Content-Type；缺省时回放从 [headers] 的 content-type 读取。
  final String? contentType;

  final String? charset;

  /// 最终 URL（重定向后的地址）；与请求 URL 相同时为 null。
  final String? finalUrl;

  /// 由真实响应构造一条记录（自动脱敏响应头，不保存 Set-Cookie）。
  factory ReplayEntry.fromResponse(String requestUrl, SourceResponse response) {
    final sanitized = sanitizeResponseHeadersForFixture(response.headers);
    final finalUrl = response.url.trim();
    return ReplayEntry(
      statusCode: response.statusCode,
      body: response.body,
      headers: sanitized,
      contentType:
          response.contentType ?? _headerIgnoreCase(sanitized, 'content-type'),
      charset: response.charset,
      finalUrl: finalUrl.isEmpty || finalUrl == requestUrl ? null : finalUrl,
    );
  }

  factory ReplayEntry.fromJson(Map<String, dynamic> json) {
    final rawHeaders = json['headers'];
    final headers = <String, String>{};
    if (rawHeaders is Map) {
      rawHeaders.forEach((key, value) {
        headers[key.toString()] = value?.toString() ?? '';
      });
    }
    final rawStatus = json['statusCode'];
    final statusCode = rawStatus is int
        ? rawStatus
        : int.tryParse('${rawStatus ?? ''}') ?? 200;
    return ReplayEntry(
      statusCode: statusCode,
      body: json['body']?.toString() ?? '',
      headers: headers,
      contentType: json['contentType']?.toString(),
      charset: json['charset']?.toString(),
      finalUrl: json['finalUrl']?.toString(),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'statusCode': statusCode,
    'headers': headers,
    'body': body,
    if (contentType != null) 'contentType': contentType,
    if (charset != null) 'charset': charset,
    if (finalUrl != null) 'finalUrl': finalUrl,
  };
}

/// 回放 fixture 未命中请求 URL 时抛出的明确错误。
class ReplayMissException implements Exception {
  ReplayMissException(
    this.url, {
    required this.availableCount,
    this.fixturePath,
  });

  final String url;
  final int availableCount;
  final String? fixturePath;

  @override
  String toString() {
    final where = fixturePath == null ? '' : '，fixture=$fixturePath';
    return 'ReplayMissException: 回放未命中 URL: $url'
        '（fixture 共 $availableCount 条记录$where）';
  }
}

/// 从 JSON fixture 读响应、完全离线的 [SourceHttpClient]。
///
/// fixture 结构：`{ "<url>": {statusCode, headers, body} }`，可另带 `_meta`
/// 等元数据键；`_` 开头的顶层键在加载时忽略。
class ReplaySourceHttpClient implements SourceHttpClient {
  ReplaySourceHttpClient(this.entries, {this.fixturePath});

  /// 按 URL 索引的响应记录（保序）。
  final Map<String, ReplayEntry> entries;

  /// fixture 来源路径（仅用于错误信息与诊断，可为 null）。
  final String? fixturePath;

  /// 依次收到的请求 URL（含未命中）。
  final List<String> requestedUrls = <String>[];

  /// 未命中的请求 URL。
  final List<String> missedUrls = <String>[];

  bool closed = false;

  int get entryCount => entries.length;

  /// 从 JSON 文本构造；顶层不是对象或条目不是对象时抛 [FormatException]。
  static ReplaySourceHttpClient fromJsonString(
    String text, {
    String? fixturePath,
  }) {
    final decoded = jsonDecode(text);
    if (decoded is! Map) {
      throw const FormatException(
        '回放 fixture 顶层必须是 JSON 对象（{url: {statusCode, headers, body}}）',
      );
    }
    final entries = <String, ReplayEntry>{};
    decoded.forEach((key, value) {
      final name = key.toString();
      if (name.startsWith('_')) return; // _meta 等元数据
      if (value is! Map) {
        throw FormatException('回放 fixture 条目 $name 不是对象');
      }
      entries[name] = ReplayEntry.fromJson(Map<String, dynamic>.from(value));
    });
    return ReplaySourceHttpClient(entries, fixturePath: fixturePath);
  }

  /// 从文件读取 fixture。
  static Future<ReplaySourceHttpClient> fromFile(String path) async {
    final raw = await File(path).readAsString();
    return fromJsonString(raw, fixturePath: path);
  }

  @override
  Future<SourceResponse> send(SourceRequest request) async {
    requestedUrls.add(request.url);
    final entry =
        entries[request.url] ?? entries[_stripUrlOptions(request.url)];
    if (entry == null) {
      missedUrls.add(request.url);
      throw ReplayMissException(
        request.url,
        availableCount: entries.length,
        fixturePath: fixturePath,
      );
    }
    final headers = entry.headers;
    return SourceResponse(
      url: entry.finalUrl ?? request.url,
      statusCode: entry.statusCode,
      body: entry.body,
      headers: headers,
      contentType:
          entry.contentType ?? _headerIgnoreCase(headers, 'content-type'),
      charset: entry.charset,
    );
  }

  @override
  void close() {
    closed = true;
  }
}

/// 包装真实 HTTP 客户端，把每个 URL 的响应记录为可回放的 fixture 条目。
class RecordingSourceHttpClient implements SourceHttpClient {
  RecordingSourceHttpClient(this.inner);

  final SourceHttpClient inner;

  /// 按 URL 索引的响应记录（同一 URL 重试成功时以最后一次为准）。
  final Map<String, ReplayEntry> entries = <String, ReplayEntry>{};

  bool closed = false;

  @override
  Future<SourceResponse> send(SourceRequest request) async {
    final response = await inner.send(request);
    entries[request.url] = ReplayEntry.fromResponse(request.url, response);
    return response;
  }

  @override
  void close() {
    if (closed) return;
    closed = true;
    inner.close();
  }

  /// 生成 fixture 结构：`_meta` + 每个 URL 一条记录。
  Map<String, Object?> toFixtureMap({DateTime? recordedAt}) {
    return <String, Object?>{
      '_meta': <String, Object?>{
        'version': 1,
        'kind': 'legado-live-acceptance-replay',
        'recordedAt': (recordedAt ?? DateTime.now()).toIso8601String(),
        'entryCount': entries.length,
        'note': '真实站点响应快照，已脱敏（移除 Cookie 与鉴权类响应头）；'
            '不入库，且会随站点改版过期',
      },
      for (final entry in entries.entries) entry.key: entry.value.toJson(),
    };
  }

  /// 生成带缩进的 fixture JSON 文本。
  String toFixtureJson({DateTime? recordedAt}) =>
      const JsonEncoder.withIndent('  ')
          .convert(toFixtureMap(recordedAt: recordedAt));

  /// 把 fixture 写入 [path]（自动创建父目录）。
  Future<void> writeFixture(String path, {DateTime? recordedAt}) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsString('${toFixtureJson(recordedAt: recordedAt)}\n');
  }
}

/// 去掉 URL 尾随选项（`,{...}`），用于 fixture 键的宽松匹配。
String _stripUrlOptions(String url) {
  final trimmed = url.trim();
  if (!trimmed.endsWith('}')) return trimmed;
  final idx = trimmed.lastIndexOf(',{');
  if (idx <= 0) return trimmed;
  return trimmed.substring(0, idx).trim();
}
