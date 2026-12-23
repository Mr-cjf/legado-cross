import 'dart:async';
import 'dart:convert';

import '../../core/codec/book_source_codec.dart';
import '../../core/models/book_source.dart';
import '../../core/persistence/file_cookie_store.dart';
import '../../core/services/app_services.dart';
import '../../core/services/http_log_sanitizer.dart';
import '../../core/services/source_debugger.dart';
import '../agent/source_draft_service.dart';
import 'mcp_cookie_jar.dart';
import 'mcp_format.dart';

/// 工具执行失败（参数错误、业务校验失败等），对应 `tools/call` 的 `isError: true` 结果。
class McpToolException implements Exception {
  const McpToolException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 抛出 [McpToolException]（供工具实现内快速返回错误文本）。
Never _fail(String message) => throw McpToolException(message);

/// 请求未知工具（服务端转换为 JSON-RPC `-32602`）。
class McpUnknownToolException implements Exception {
  const McpUnknownToolException(this.name);

  final String name;

  @override
  String toString() => '未知工具: $name';
}

/// 请求取消令牌：`notifications/cancelled` 触发 [cancel]，工具实现可通过监听感知。
class McpCancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = <void Function()>[];

  /// 是否已取消。
  bool get isCancelled => _cancelled;

  /// 取消请求并通知所有监听者（幂等）。
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in List<void Function()>.of(_listeners)) {
      listener();
    }
    _listeners.clear();
  }

  /// 注册取消监听；令牌已取消时立即回调。
  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  /// 移除取消监听。
  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }
}

/// 单次工具调用上下文。
class McpCallContext {
  const McpCallContext({this.cancelToken});

  final McpCancelToken? cancelToken;

  /// 当前调用是否已被客户端取消。
  bool get isCancelled => cancelToken?.isCancelled ?? false;
}

/// 工具调用结果：文本 content + 可选 `isError`。
class McpToolResult {
  const McpToolResult._(this.text, this.isError);

  const McpToolResult.text(String text) : this._(text, false);

  const McpToolResult.error(String text) : this._(text, true);

  final String text;
  final bool isError;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'content': <Map<String, dynamic>>[
      <String, dynamic>{'type': 'text', 'text': text},
    ],
    if (isError) 'isError': true,
  };
}

/// 工具参数读取器：缺失/类型错误时抛出带清晰提示的 [McpToolException]。
class McpArgs {
  McpArgs(Map<String, dynamic> raw) : _raw = raw;

  final Map<String, dynamic> _raw;

  /// 原始参数值（未做类型校验）。
  Object? rawValue(String key) => _raw[key];

  /// 可选字符串参数；类型错误时报错。
  String? optionalString(String key) {
    final value = _raw[key];
    if (value == null) return null;
    if (value is! String) _fail('参数 $key 必须为字符串');
    return value;
  }

  /// 必填字符串参数；缺失、空白或类型错误时报错。
  String requireString(String key) {
    final value = _raw[key];
    if (value == null) _fail('参数 $key 不能为空');
    if (value is! String) _fail('参数 $key 必须为字符串');
    if (value.trim().isEmpty) _fail('参数 $key 不能为空');
    return value;
  }

  /// 可选整数参数；接受整数值的数字，类型错误时报错。
  int? optionalInt(String key) {
    final value = _raw[key];
    if (value == null) return null;
    if (value is int) return value;
    if (value is num && value.isFinite && value == value.roundToDouble()) {
      return value.toInt();
    }
    _fail('参数 $key 必须为整数');
  }

  /// 可选布尔参数；类型错误时报错。
  bool? optionalBool(String key) {
    final value = _raw[key];
    if (value == null) return null;
    if (value is! bool) _fail('参数 $key 必须为布尔值');
    return value;
  }

  /// 必填字符串数组参数；缺失、非数组、元素类型错误或全为空白时报错。
  List<String> requireStringList(String key) {
    final value = _raw[key];
    if (value == null) _fail('参数 $key 不能为空');
    if (value is! List) _fail('参数 $key 必须为字符串数组');
    final result = <String>[];
    for (final item in value) {
      if (item is! String) _fail('参数 $key 的元素必须为字符串');
      result.add(item);
    }
    if (result.every((item) => item.trim().isEmpty)) _fail('参数 $key 不能为空');
    return result;
  }
}

/// 单个 MCP 工具定义。
class McpTool {
  const McpTool({
    required this.name,
    required this.description,
    required this.inputSchema,
    required this.annotations,
    required this.handler,
  });

  final String name;
  final String description;
  final Map<String, dynamic> inputSchema;
  final Map<String, dynamic> annotations;
  final McpToolHandler handler;

  Map<String, dynamic> toDescriptor() => <String, dynamic>{
    'name': name,
    'description': description,
    'inputSchema': inputSchema,
    'annotations': annotations,
  };
}

typedef McpToolHandler =
    Future<McpToolResult> Function(McpArgs args, McpCallContext context);

/// 工具注解（兼容规范第 2 节）。
const Map<String, dynamic> mcpReadOnlyAnnotations = <String, dynamic>{
  'readOnlyHint': true,
  'openWorldHint': false,
};

const Map<String, dynamic> mcpLocalWriteAnnotations = <String, dynamic>{
  'readOnlyHint': false,
  'destructiveHint': true,
  'idempotentHint': true,
  'openWorldHint': false,
};

const Map<String, dynamic> mcpOpenWorldWriteAnnotations = <String, dynamic>{
  'readOnlyHint': false,
  'destructiveHint': true,
  'idempotentHint': false,
  'openWorldHint': true,
};

final RegExp _jsUrlPattern = RegExp(
  r'''bookSourceUrl\s*[:=]\s*["']([^"']+)["']''',
);
final RegExp _jsNamePattern = RegExp(
  r'''bookSourceName\s*[:=]\s*["']([^"']+)["']''',
);
final RegExp _jsGroupPattern = RegExp(
  r'''bookSourceGroup\s*[:=]\s*["']([^"']+)["']''',
);

/// 15 个 MCP 工具的实现：参数校验 + 映射到 [AppServices] 业务服务。
class McpTools {
  McpTools({required AppServices services})
    : _services = services,
      _cookies = McpCookieJar(services.cookieStore) {
    _tools = _buildTools();
    _byName = <String, McpTool>{for (final tool in _tools) tool.name: tool};
  }

  final AppServices _services;
  final McpCookieJar _cookies;
  late final List<McpTool> _tools;
  late final Map<String, McpTool> _byName;

  /// 全部工具定义（顺序与兼容规范一致）。
  List<McpTool> get tools => _tools;

  /// `tools/list` 返回的工具描述列表。
  List<Map<String, dynamic>> get descriptors => <Map<String, dynamic>>[
    for (final tool in _tools) tool.toDescriptor(),
  ];

  bool hasTool(String name) => _byName.containsKey(name);

  McpTool? toolNamed(String name) => _byName[name];

  /// 调用工具：参数错误 / 业务错误转换为 `isError: true` 结果；未知工具抛 [McpUnknownToolException]。
  Future<McpToolResult> call(
    String name,
    Map<String, dynamic> arguments, [
    McpCallContext context = const McpCallContext(),
  ]) async {
    final tool = _byName[name];
    if (tool == null) throw McpUnknownToolException(name);
    try {
      return await tool.handler(McpArgs(arguments), context);
    } on McpToolException catch (error) {
      return McpToolResult.error(error.message);
    } catch (_) {
      // 未预期异常不向客户端回显内部细节，仅返回通用文案。
      return const McpToolResult.error('内部错误，请查看应用日志');
    }
  }

  // ---------------------------------------------------------------------------
  // 工具定义
  // ---------------------------------------------------------------------------

  List<McpTool> _buildTools() {
    return List<McpTool>.unmodifiable(<McpTool>[
      McpTool(
        name: 'save_source',
        description:
            '创建或修订一个书源草案（不直接写入正式库）。source 为 JS 书源原文或 JSON 书源文本；format 缺省自动识别。'
            '仅生成草案，需在本机 App 的 Agent 接入面板确认保存；不要向用户声称已保存。',
        inputSchema: _schema(
          properties: <String, Object?>{
            'source': <String, Object?>{
              'type': 'string',
              'description': 'JS 书源原文或 JSON 书源对象文本',
            },
            'format': <String, Object?>{
              'type': 'string',
              'enum': <String>['js', 'json'],
              'description': '书源格式，缺省自动识别',
            },
          },
          required: <String>['source'],
        ),
        annotations: mcpOpenWorldWriteAnnotations,
        handler: _saveSource,
      ),
      McpTool(
        name: 'debug_source',
        description:
            '调试书源并返回结果（不直接写入正式库）。三种输入：带 draftId 验证该草案；带 source 候选书源'
            '（JS/JSON 文本或对象）先创建草案再验证（仅生成草案，需在本机 App 的 Agent 接入面板确认保存，'
            '不要向用户声称已保存）；或带 url + key 按调试 key 调试已保存书源'
            '（关键词 / 名称::发现URL / 详情URL / ++目录URL / --正文URL）。',
        inputSchema: _schema(
          properties: <String, Object?>{
            'draftId': <String, Object?>{
              'type': 'string',
              'description': '可选：草案 id，对该草案执行候选验证',
            },
            'source': <String, Object?>{
              'type': <String>['string', 'object'],
              'description': '可选：候选书源（JS 原文、JSON 文本或 JSON 对象），先创建草案再验证',
            },
            'sourceJson': <String, Object?>{
              'type': <String>['string', 'object'],
              'description': '可选：source 的别名（候选书源 JSON）',
            },
            'format': <String, Object?>{
              'type': 'string',
              'enum': <String>['js', 'json'],
              'description': '候选书源格式（仅带 source 时有效），缺省自动识别',
            },
            'url': <String, Object?>{'type': 'string', 'description': '书源地址 bookSourceUrl（仅 url 调试路径）'},
            'key': <String, Object?>{'type': 'string', 'description': '调试 key（仅 url 调试路径）'},
            'timeoutSec': <String, Object?>{
              'type': 'integer',
              'minimum': 10,
              'maximum': 600,
              'default': 120,
              'description': '超时秒数（10..600，默认 120）',
            },
          },
        ),
        annotations: mcpOpenWorldWriteAnnotations,
        handler: _debugSource,
      ),
      McpTool(
        name: 'list_sources',
        description: '列出书源摘要，可按名称或地址关键词过滤。',
        inputSchema: _schema(
          properties: <String, Object?>{
            'search': <String, Object?>{'type': 'string', 'description': '可选关键词（匹配名称或地址）'},
          },
        ),
        annotations: mcpReadOnlyAnnotations,
        handler: _listSources,
      ),
      McpTool(
        name: 'get_source',
        description: '按书源地址读取完整书源 JSON（美化输出）。',
        inputSchema: _schema(
          properties: <String, Object?>{
            'url': <String, Object?>{'type': 'string', 'description': '书源地址 bookSourceUrl'},
          },
          required: <String>['url'],
        ),
        annotations: mcpReadOnlyAnnotations,
        handler: _getSource,
      ),
      McpTool(
        name: 'delete_sources',
        description:
            '按书源地址批量创建删除草案（不直接删除正式书源）。仅生成草案，需在本机 App 的 Agent 接入面板确认；'
            '不要向用户声称已删除。',
        inputSchema: _schema(
          properties: <String, Object?>{
            'urls': <String, Object?>{
              'type': 'array',
              'items': <String, Object?>{'type': 'string'},
              'description': '待删除的书源地址列表',
            },
          },
          required: <String>['urls'],
        ),
        annotations: mcpLocalWriteAnnotations,
        handler: _deleteSources,
      ),
      McpTool(
        name: 'get_http_logs',
        description: '列出最近的 HTTP 日志摘要（新 → 旧）。',
        inputSchema: _schema(
          properties: <String, Object?>{
            'limit': <String, Object?>{
              'type': 'integer',
              'minimum': 1,
              'default': 50,
              'description': '返回条数（默认 50）',
            },
          },
        ),
        annotations: mcpReadOnlyAnnotations,
        handler: _getHttpLogs,
      ),
      McpTool(
        name: 'get_http_log',
        description: '按 id 读取单条 HTTP 日志详情（已脱敏）。',
        inputSchema: _schema(
          properties: <String, Object?>{
            'id': <String, Object?>{'type': 'integer', 'description': '日志 id'},
          },
          required: <String>['id'],
        ),
        annotations: mcpReadOnlyAnnotations,
        handler: _getHttpLog,
      ),
      McpTool(
        name: 'set_http_log_recording',
        description: '开启或关闭 HTTP 日志记录（不清空已有记录）。',
        inputSchema: _schema(
          properties: <String, Object?>{
            'enabled': <String, Object?>{'type': 'boolean', 'description': '是否记录 HTTP 日志'},
          },
          required: <String>['enabled'],
        ),
        annotations: mcpLocalWriteAnnotations,
        handler: _setHttpLogRecording,
      ),
      McpTool(
        name: 'get_cookies',
        description: '读取指定地址适用的 Cookie 文本。',
        inputSchema: _schema(
          properties: <String, Object?>{
            'url': <String, Object?>{'type': 'string', 'description': '目标地址'},
          },
          required: <String>['url'],
        ),
        annotations: mcpReadOnlyAnnotations,
        handler: _getCookies,
      ),
      McpTool(
        name: 'set_cookie',
        description: '将 name=value（分号分隔）合并写入指定地址的 Cookie，并在支持持久化时等待落盘完成。',
        inputSchema: _schema(
          properties: <String, Object?>{
            'url': <String, Object?>{'type': 'string', 'description': '目标地址'},
            'cookie': <String, Object?>{
              'type': 'string',
              'description': 'Cookie 文本，形如 name=value; name2=value2',
            },
          },
          required: <String>['url', 'cookie'],
        ),
        annotations: mcpLocalWriteAnnotations,
        handler: _setCookie,
      ),
      McpTool(
        name: 'clear_cookies',
        description: '清理指定地址适用域名的全部 Cookie，并在支持持久化时等待落盘完成。',
        inputSchema: _schema(
          properties: <String, Object?>{
            'url': <String, Object?>{'type': 'string', 'description': '目标地址'},
          },
          required: <String>['url'],
        ),
        annotations: mcpLocalWriteAnnotations,
        handler: _clearCookies,
      ),
      McpTool(
        name: 'eval_js',
        description: '在指定书源上下文中执行 JS 脚本（当前未接入 JS 引擎，返回不支持错误）。',
        inputSchema: _schema(
          properties: <String, Object?>{
            'js': <String, Object?>{'type': 'string', 'description': 'JS 脚本（不超过 1 MiB）'},
            'url': <String, Object?>{'type': 'string', 'description': '可选：绑定书源地址（不执行 mainJs）'},
            'timeoutSec': <String, Object?>{
              'type': 'integer',
              'minimum': 5,
              'maximum': 600,
              'default': 60,
              'description': '超时秒数（5..600，默认 60）',
            },
          },
          required: <String>['js'],
        ),
        annotations: mcpOpenWorldWriteAnnotations,
        handler: _evalJs,
      ),
      McpTool(
        name: 'check_source',
        description: '批量校验书源可用性（最多 50 个），返回失败 / 通过 / 无法校验 / 未完成四段汇总。',
        inputSchema: _schema(
          properties: <String, Object?>{
            'urls': <String, Object?>{
              'type': 'array',
              'items': <String, Object?>{'type': 'string'},
              'maxItems': 50,
              'description': '待校验的书源地址列表（最多 50 个）',
            },
          },
          required: <String>['urls'],
        ),
        annotations: mcpOpenWorldWriteAnnotations,
        handler: _checkSource,
      ),
      McpTool(
        name: 'list_drafts',
        description:
            '列出全部书源草案（按更新时间倒序）。草案需在本机 App 的 Agent 接入面板确认后才会写入正式库。',
        inputSchema: _schema(properties: <String, Object?>{}),
        annotations: mcpReadOnlyAnnotations,
        handler: _listDrafts,
      ),
      McpTool(
        name: 'get_draft',
        description: '读取指定草案的完整内容（含候选书源、验证阶段、验证绑定的正式库 revision 与错误）。',
        inputSchema: _schema(
          properties: <String, Object?>{
            'id': <String, Object?>{'type': 'string', 'description': '草案 id'},
          },
          required: <String>['id'],
        ),
        annotations: mcpReadOnlyAnnotations,
        handler: _getDraft,
      ),
    ]);
  }

  // ---------------------------------------------------------------------------
  // save_source
  // ---------------------------------------------------------------------------

  SourceDraftService _requireDraftService() {
    final draftService = _services.draftService;
    if (draftService == null) {
      _fail('书源草案服务未启用，无法创建或修改草案');
    }
    return draftService;
  }

  void _validateSource(BookSource source) {
    final result = _services.validator.validate(source);
    if (!result.isValid) {
      final detail = result.errors.map((issue) => issue.formatted).join('；');
      _fail('书源校验失败：$detail');
    }
  }

  Future<McpToolResult> _saveSource(McpArgs args, McpCallContext context) async {
    final source = _readSourceArg(args, 'source');
    final draftService = _requireDraftService();
    _validateSource(source);
    final draft = await draftService.createDraft(source);
    return McpToolResult.text(
      prettyJson(<String, dynamic>{
        'draftId': draft.id,
        'revision': draft.revision,
        'status': draft.status.name,
        'saved': false,
        'message': '已创建书源草案，请在本机应用「Agent 接入」面板确认保存',
      }),
    );
  }

  /// 读取 source/sourceJson 一类参数字段（JS 原文、JSON 文本或 JSON 对象）。
  BookSource _readSourceArg(McpArgs args, String key) {
    final rawSource = args.rawValue(key);
    if (rawSource == null) _fail('参数 $key 不能为空');
    final String text;
    var mapInput = false;
    if (rawSource is String) {
      if (rawSource.trim().isEmpty) _fail('参数 $key 不能为空');
      text = rawSource;
    } else if (rawSource is Map) {
      text = jsonEncode(rawSource);
      mapInput = true;
    } else {
      _fail('参数 $key 必须为字符串或对象');
    }
    final format = args.optionalString('format')?.trim().toLowerCase();
    if (format != null &&
        format.isNotEmpty &&
        format != 'js' &&
        format != 'json') {
      _fail('参数 format 必须为 js 或 json');
    }
    final isJson =
        mapInput ||
        format == 'json' ||
        ((format == null || format.isEmpty) && looksLikeJsonSource(text));
    return isJson ? _parseJsonSource(text) : _parseJsSource(text);
  }

  BookSource _parseJsonSource(String text) {
    try {
      final entries = BookSourceCodec.decodeRawList(text);
      if (entries.length != 1) _fail('一次只能处理一个书源');
      return BookSourceCodec.decodeItem(entries.single);
    } on BookSourceFormatException catch (error) {
      _fail('书源解析失败：${error.message}');
    }
  }

  BookSource _parseJsSource(String text) {
    final url = _jsUrlPattern.firstMatch(text)?.group(1)?.trim();
    if (url == null || url.isEmpty) {
      _fail('无法从 JS 内容中解析出 bookSourceUrl（需形如 bookSourceUrl: "https://..."）');
    }
    final name = _jsNamePattern.firstMatch(text)?.group(1)?.trim();
    if (name == null || name.isEmpty) {
      _fail('无法从 JS 内容中解析出 bookSourceName');
    }
    final group = _jsGroupPattern.firstMatch(text)?.group(1)?.trim();
    return BookSource.fromJson(<String, dynamic>{
      'bookSourceUrl': url,
      'bookSourceName': name,
      if (group != null && group.isNotEmpty) 'bookSourceGroup': group,
      'mainJs': text,
    });
  }

  // ---------------------------------------------------------------------------
  // debug_source
  // ---------------------------------------------------------------------------

  Future<McpToolResult> _debugSource(
    McpArgs args,
    McpCallContext context,
  ) async {
    final timeoutSec = _timeoutSec(args, fallback: 120, min: 10, max: 600);
    final draftId = args.optionalString('draftId')?.trim();
    final rawCandidate = args.rawValue('source') ?? args.rawValue('sourceJson');
    if (draftId != null && draftId.isNotEmpty) {
      _failIfCandidateAlongsideDraft(rawCandidate);
      return _verifyDraftById(draftId, timeoutSec, context);
    }
    if (rawCandidate != null) {
      final candidate = _readSourceArg(
        args,
        args.rawValue('source') != null ? 'source' : 'sourceJson',
      );
      return _verifyCandidateSource(candidate, timeoutSec, context);
    }
    // 仅带已保存书源标识（url + key）：沿用既有调试行为，不产生草案。
    final url = args.requireString('url').trim();
    final key = args.requireString('key').trim();
    if (await _services.repository.getByUrl(url) == null) {
      _fail('未找到书源，请检查书源地址');
    }
    final Stream<DebugEvent> stream;
    try {
      stream = _services.debugger.debug(
        bookSourceUrl: url,
        key: key,
        timeout: Duration(seconds: timeoutSec),
      );
    } on DebugChannelBusyException {
      _fail(debugChannelBusyMessage);
    }
    final logs = <String>[];
    var cancelled = false;
    final done = Completer<void>();
    late final StreamSubscription<DebugEvent> subscription;
    void onCancel() {
      if (cancelled) return;
      cancelled = true;
      unawaited(subscription.cancel());
      if (!done.isCompleted) done.complete();
    }

    subscription = stream.listen(
      (event) {
        final text = event.text;
        if (text != null) logs.add(HttpLogSanitizer.redactBody(text));
      },
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
      onError: (Object error) {
        logs.add(HttpLogSanitizer.redactBody('调试失败: $error'));
        if (!done.isCompleted) done.complete();
      },
      cancelOnError: true,
    );
    final token = context.cancelToken;
    token?.addListener(onCancel);
    await done.future;
    token?.removeListener(onCancel);
    if (!cancelled) await subscription.cancel();
    if (cancelled) _fail('调试已取消');
    final text = logs.isEmpty ? '（调试无输出）' : logs.join('\n');
    return McpToolResult.text(truncateText(text, mcpTruncateLimit));
  }

  void _failIfCandidateAlongsideDraft(Object? rawCandidate) {
    if (rawCandidate == null) return;
    if (rawCandidate is String && rawCandidate.trim().isEmpty) return;
    _fail('draftId 与 source 不能同时提供');
  }

  Future<McpToolResult> _verifyDraftById(
    String id,
    int timeoutSec,
    McpCallContext context,
  ) async {
    final draftService = _requireDraftService();
    final existing = await draftService.get(id);
    if (existing == null) _fail('草案不存在：$id');
    if (existing.applied || existing.status == DraftStatus.applied) {
      _fail('草案已确认保存，不能重新验证');
    }
    return _verifyDraftAndFormat(id, timeoutSec, context);
  }

  Future<McpToolResult> _verifyCandidateSource(
    BookSource candidate,
    int timeoutSec,
    McpCallContext context,
  ) async {
    final draftService = _requireDraftService();
    _validateSource(candidate);
    final draft = await draftService.createDraft(candidate);
    return _verifyDraftAndFormat(draft.id, timeoutSec, context);
  }

  Future<McpToolResult> _verifyDraftAndFormat(
    String id,
    int timeoutSec,
    McpCallContext context,
  ) async {
    final draftService = _requireDraftService();
    final stopwatch = Stopwatch()..start();
    final SourceDraft draft;
    try {
      draft = await draftService.verifyDraft(
        id,
        timeout: Duration(seconds: timeoutSec),
        isCancelled: () => context.isCancelled,
      );
    } on DraftNotFoundException {
      _fail('草案不存在：$id');
    } on DraftVerificationCancelledException {
      _fail('已取消：草案验证已中止，草案保持原状态');
    } on StateError catch (error) {
      _fail('草案验证失败：${error.message}');
    }
    final verification = draft.verification;
    final verified = verification?.verified ?? false;
    final stages = verification?.stages ?? const <VerificationStage>[];
    final logs = <String>[
      for (final stage in stages)
        '[${stage.stage}] ${stage.ok ? 'OK' : 'FAIL'}: '
            '${HttpLogSanitizer.redactBody(stage.message)}',
    ];
    final payload = <String, dynamic>{
      'draftId': draft.id,
      'revision': draft.revision,
      'status': draft.status.name,
      'verified': verified,
      'stages': <Map<String, dynamic>>[
        for (final stage in stages) stage.toJson(),
      ],
      'logs': logs,
      'state': verified ? SourceDebugger.stateDone : SourceDebugger.stateError,
      'durationMs': stopwatch.elapsedMilliseconds,
    };
    final text = truncateText(prettyJson(payload), mcpTruncateLimit);
    if (!verified) {
      final reason = draft.lastError ?? '候选验证未通过';
      return McpToolResult.error(
        '候选验证未通过：${HttpLogSanitizer.redactBody(reason)}\n$text',
      );
    }
    return McpToolResult.text(text);
  }

  // ---------------------------------------------------------------------------
  // list_sources / get_source / delete_sources
  // ---------------------------------------------------------------------------

  Future<McpToolResult> _listSources(
    McpArgs args,
    McpCallContext context,
  ) async {
    final search = args.optionalString('search')?.trim().toLowerCase();
    final sources = await _services.repository.getAll();
    final matched = <BookSource>[
      for (final source in sources)
        if (search == null ||
            search.isEmpty ||
            source.bookSourceName.toLowerCase().contains(search) ||
            source.bookSourceUrl.toLowerCase().contains(search))
          source,
    ];
    final items = <Map<String, dynamic>>[
      for (final source in matched)
        <String, dynamic>{
          'bookSourceName': source.bookSourceName,
          'bookSourceUrl': source.bookSourceUrl,
          'bookSourceGroup': source.bookSourceGroup ?? '',
          'enabled': source.enabled,
          'isJsSource': source.mainJs != null && source.mainJs!.trim().isNotEmpty,
        },
    ];
    final text = '共 ${items.length} 条\n${prettyJson(items)}';
    return McpToolResult.text(truncateText(text, mcpTruncateLimit));
  }

  Future<McpToolResult> _getSource(McpArgs args, McpCallContext context) async {
    final url = args.requireString('url').trim();
    final source = await _services.repository.getByUrl(url);
    if (source == null) _fail('未找到书源，请检查书源地址');
    return McpToolResult.text(
      truncateText(prettyJson(source.toJson()), mcpDetailTruncateLimit),
    );
  }

  Future<McpToolResult> _deleteSources(
    McpArgs args,
    McpCallContext context,
  ) async {
    final urls = args.requireStringList('urls');
    final draftService = _requireDraftService();
    final seen = <String>{};
    final drafts = <Map<String, dynamic>>[];
    final failures = <Map<String, dynamic>>[];
    var cancelled = false;
    for (final raw in urls) {
      // 取消在阶段边界（每个 URL 开始前）生效；已处理的 URL 结果保留。
      if (context.isCancelled) {
        cancelled = true;
        break;
      }
      final url = raw.trim();
      if (url.isEmpty || !seen.add(url)) continue;
      try {
        final draft = await draftService.createDeleteDraft(url);
        drafts.add(<String, dynamic>{
          'draftId': draft.id,
          'revision': draft.revision,
          'url': draft.bookSourceUrl,
        });
      } catch (error) {
        failures.add(<String, dynamic>{
          'url': url,
          'error': HttpLogSanitizer.redactBody('$error'),
        });
      }
    }
    if (cancelled) {
      return McpToolResult.error(
        prettyJson(<String, dynamic>{
          'cancelled': true,
          'pending': true,
          'partial': true,
          'drafts': drafts,
          if (failures.isNotEmpty) 'failures': failures,
          'message': '已取消：剩余书源未处理，已创建的删除草案需在本机应用确认',
        }),
      );
    }
    if (failures.isEmpty) {
      return McpToolResult.text(
        prettyJson(<String, dynamic>{
          'pending': true,
          'partial': false,
          'drafts': drafts,
          'message': '已创建删除草案，请在本机应用确认',
        }),
      );
    }
    // 逐 URL 隔离：部分失败仍返回已创建草案清单，并标明失败项。
    return McpToolResult.error(
      prettyJson(<String, dynamic>{
        'pending': true,
        'partial': true,
        'drafts': drafts,
        'failures': failures,
        'message': '部分书源创建删除草案失败：已创建草案需在本机应用确认，失败项可重试',
      }),
    );
  }

  // ---------------------------------------------------------------------------
  // 草案查询工具
  // ---------------------------------------------------------------------------

  Future<McpToolResult> _listDrafts(
    McpArgs args,
    McpCallContext context,
  ) async {
    final draftService = _requireDraftService();
    final drafts = await draftService.list();
    drafts.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final items = <Map<String, dynamic>>[
      for (final draft in drafts)
        <String, dynamic>{
          'id': draft.id,
          'bookSourceUrl': draft.bookSourceUrl,
          'name': draft.name,
          'operation': draft.operation.name,
          'revision': draft.revision,
          'status': draft.status.name,
          'verified': draft.verification?.verified ?? false,
          'updatedAt': draft.updatedAt.toIso8601String(),
        },
    ];
    return McpToolResult.text(
      truncateText(
        prettyJson(<String, dynamic>{'drafts': items}),
        mcpTruncateLimit,
      ),
    );
  }

  Future<McpToolResult> _getDraft(McpArgs args, McpCallContext context) async {
    final id = args.requireString('id').trim();
    final draftService = _requireDraftService();
    final draft = await draftService.get(id);
    if (draft == null) _fail('草案不存在：$id');
    final json = Map<String, dynamic>.from(draft.toJson());
    json['errors'] = <String>[
      if (draft.lastError != null && draft.lastError!.isNotEmpty)
        draft.lastError!,
    ];
    return McpToolResult.text(
      truncateText(prettyJson(json), mcpDetailTruncateLimit),
    );
  }

  // ---------------------------------------------------------------------------
  // HTTP 日志工具
  // ---------------------------------------------------------------------------

  Future<McpToolResult> _getHttpLogs(
    McpArgs args,
    McpCallContext context,
  ) async {
    final limit = args.optionalInt('limit') ?? 50;
    final store = _services.httpLogStore;
    final entries = store.list(limit: limit);
    final lines = <String>[
      for (final entry in entries)
        entry.error == null
            ? entry.summaryLine
            : '${entry.summaryLine} | ${entry.error}',
    ];
    final header = store.recording
        ? '最新 ${lines.length} 条：'
        : 'HTTP 日志记录未开启；以下为关闭前保留的记录：';
    final body = lines.isEmpty ? '（空）' : lines.join('\n');
    return McpToolResult.text(truncateText('$header\n$body', mcpTruncateLimit));
  }

  Future<McpToolResult> _getHttpLog(McpArgs args, McpCallContext context) async {
    final id = args.optionalInt('id');
    if (id == null) _fail('参数 id 不能为空');
    final entry = _services.httpLogStore.get(id);
    if (entry == null) _fail('未找到 HTTP 日志：$id');
    return McpToolResult.text(
      truncateText(entry.formatDetail(), mcpDetailTruncateLimit),
    );
  }

  Future<McpToolResult> _setHttpLogRecording(
    McpArgs args,
    McpCallContext context,
  ) async {
    final enabled = args.optionalBool('enabled');
    if (enabled == null) _fail('参数 enabled 必须为布尔值');
    _services.httpLogStore.recording = enabled;
    return McpToolResult.text(enabled ? 'HTTP 日志记录已开启' : 'HTTP 日志记录已关闭');
  }

  // ---------------------------------------------------------------------------
  // Cookie 工具
  // ---------------------------------------------------------------------------

  Future<McpToolResult> _getCookies(McpArgs args, McpCallContext context) async {
    final url = args.requireString('url').trim();
    final header = _cookies.read(url);
    if (header == null) return const McpToolResult.text('（该域名没有 Cookie）');
    return McpToolResult.text(truncateText(header, mcpTruncateLimit));
  }

  Future<McpToolResult> _setCookie(McpArgs args, McpCallContext context) async {
    final url = args.requireString('url').trim();
    final cookie = args.requireString('cookie').trim();
    final pairs = <String, String>{};
    for (final segment in cookie.split(';')) {
      final part = segment.trim();
      if (part.isEmpty) continue;
      final eq = part.indexOf('=');
      if (eq <= 0) continue;
      final name = part.substring(0, eq).trim();
      if (name.isEmpty) continue;
      pairs[name] = part.substring(eq + 1).trim();
    }
    if (pairs.isEmpty) _fail('参数 cookie 必须包含有效的 name=value');
    _cookies.writePersistent(url, pairs);
    await _flushCookiesIfPersistable('Cookie 已写入内存但持久化失败，请重试');
    return const McpToolResult.text('Cookie 已写入');
  }

  Future<McpToolResult> _clearCookies(
    McpArgs args,
    McpCallContext context,
  ) async {
    final url = args.requireString('url').trim();
    _cookies.clear(url);
    await _flushCookiesIfPersistable('Cookie 已从内存清除但持久化失败，请重试');
    return const McpToolResult.text('Cookie 已清除');
  }

  /// Cookie 存储支持持久化时等待落盘；失败时明确报错，不静默成功。
  Future<void> _flushCookiesIfPersistable(String failureMessage) async {
    final store = _services.cookieStore;
    if (store is! PersistableCookieStore) return;
    try {
      await store.flush();
    } catch (_) {
      _fail(failureMessage);
    }
  }

  // ---------------------------------------------------------------------------
  // eval_js / check_source
  // ---------------------------------------------------------------------------

  Future<McpToolResult> _evalJs(McpArgs args, McpCallContext context) async {
    final js = args.requireString('js');
    if (utf8.encode(js).length > mcpEvalJsMaxBytes) {
      _fail('脚本不能超过 1 MiB');
    }
    final url = args.optionalString('url')?.trim();
    if (url != null && url.isNotEmpty) {
      if (await _services.repository.getByUrl(url) == null) {
        _fail('未找到书源，请检查书源地址');
      }
    }
    // 仅校验并归一化 timeoutSec（当前无 JS 引擎，不执行脚本）。
    _timeoutSec(args, fallback: 60, min: 5, max: 600);
    // core 的 JsEvaluator 当前为桩：没有注入 JS 引擎。
    _fail('当前未接入 JS 引擎，eval_js 暂不支持');
  }

  Future<McpToolResult> _checkSource(
    McpArgs args,
    McpCallContext context,
  ) async {
    final rawUrls = args.requireStringList('urls');
    final urls = <String>[];
    final seen = <String>{};
    for (final raw in rawUrls) {
      final url = raw.trim();
      if (url.isEmpty) continue;
      if (seen.add(url)) urls.add(url);
    }
    if (urls.isEmpty) _fail('参数 urls 不能为空');
    final maxUrls = _services.checker.maxUrls;
    if (urls.length > maxUrls) _fail('单批最多校验 $maxUrls 个书源');
    for (final url in urls) {
      if (await _services.repository.getByUrl(url) == null) {
        _fail('未找到书源：$url');
      }
    }
    if (_services.debugger.isBusy) _fail(debugChannelBusyMessage);
    final report = await _services.checker.check(
      urls,
      isCancelled: () => context.isCancelled,
    );
    return McpToolResult.text(truncateText(report.summaryText, mcpTruncateLimit));
  }

  static int _timeoutSec(
    McpArgs args, {
    required int fallback,
    required int min,
    required int max,
  }) {
    final value = args.optionalInt('timeoutSec') ?? fallback;
    return value.clamp(min, max);
  }

  static Map<String, dynamic> _schema({
    required Map<String, Object?> properties,
    List<String> required = const <String>[],
  }) => <String, dynamic>{
    'type': 'object',
    'properties': properties,
    if (required.isNotEmpty) 'required': required,
  };
}
