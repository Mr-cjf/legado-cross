/// JS 宿主 `book` / `chapter` 上下文绑定器。
///
/// 契约（当前实现策略，非上游源码复制；与 Legado `Book` / `BookChapter`
/// 的差异在此记录）：
/// - 由 [buildJsBookBridge] / [buildJsChapterBridge] 返回
///   `Map<String, dynamic>`，供 JS 宿主分别注入为 `book` / `chapter` 全局
///   对象；全部成员不发起任何 IO/网络，不持有书库、变量仓库或请求对象引用。
/// - 字段取自现有模型：[BookInfo] 投影 `name` / `author` / `bookUrl` /
///   `tocUrl` / `coverUrl`；[Chapter] 投影 `title` / `url` / `index`，`tag`
///   由调用方按需提供。
///   缺失的可选值原样保留为 null，不用空串、默认文本或模型里的其他标志
///   伪造；真实空串保持空串，不 trim、不补默认值。
/// - 书级变量（对齐 Legado `Book.variable` / `getVariable` / `putVariable` /
///   `variableMap`）：
///   - `variable` 是书级变量 JSON 文本（构造期快照：初始读
///     [JsBookVariableStore] 覆盖值，无覆盖时回退入参 [variable] 快照，
///     非法 JSON 按空映射处理，不回显原文）。脚本写入后属性快照不自动刷新，
///     同一次求值内请用 `getVariable()` / `getVariable(key)` 读最新值。
///   - `getVariable(key)` 返回 `variableMap[key]`（无参调用返回当前变量 JSON
///     文本，兼容旧只读契约）。
///   - `putVariable(key, value)` 写内存映射（同一求值内后续读取立即可见）；
///     `value` 为 null（或省略）删除该键。显式注入 [JsBookVariableStore] 且
///     提供 [bookKey] 时同步写回当前书分区（求值末由求值器 flush 落盘）；
///     未注入 store 时只在本次求值的桥实例内保留，不跨求值持久化。
///     `value` 接受 null、字符串、有限数字与布尔（转字符串）；其余类型或
///     键为空按 `E_JS_EXCEPTION` 上报；超长 / 键数或分区数超限按
///     `E_RESOURCE_LIMIT` 上报，上限规则见 [JsBookVariableStore]。
///   - `variableMap` 是构造期内存映射快照（JS 对象），脚本写入不回写宿主。
/// - `readConfig` 属性固定为 null：每书 `ReadConfig`（`useReplaceRule` /
///   `pageStyle` 等）的持久化投影尚未接入，不伪造默认配置；脚本读取其成员
///   会按普通 JS 语义抛错（归 `E_JS_EXCEPTION`）。
/// - `setUseReplaceRule(bool)` 尚未接入：调用按 `E_CAPABILITY_UNSUPPORTED`
///   上报并返回 null，不写任何持久字段。
/// - URL 凭据过滤：投影 `bookUrl` / `tocUrl` / `coverUrl` / `url` 时，若 URL 的
///   authority 段含 userinfo（`user:pass@`），只剥离 userinfo 段，其余
///   scheme / host / port / path / query / fragment 原样保留；无 userinfo
///   的 URL 原样返回，避免向 JS 泄露 URL 内嵌凭据。
/// - 凭据边界：不接受 `BookSource`、请求头、Cookie、登录信息或仓库对象；
///   `variable` 仅为调用方显式提供的书级/章级只读快照，调用方不得填入
///   宿主凭据或请求认证信息。
/// - 章节 `chapter` 桥保持只读：`getVariable()` 返回构造时已固化的只读
///   变量快照原文（未提供为 null，空串保持空串），不提供写入成员。
library;

import 'dart:convert';

import '../contracts/rule_engine.dart';
import '../parser/parse_models.dart';
import 'js_book_variable_store.dart';

const int _slash = 0x2F;
const int _question = 0x3F;
const int _hash = 0x23;

/// 目录全局 `chapters` 投影的最大章节条数（超出截断）。
const int maxJsChapters = 1000;

/// 剥离 URL authority 段中的 userinfo（凭据）部分，其余内容原样保留。
String _stripUrlCredentials(String raw) {
  final int authorityStart;
  final schemeMatch = RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*://').firstMatch(raw);
  if (schemeMatch != null) {
    authorityStart = schemeMatch.end;
  } else if (raw.startsWith('//')) {
    authorityStart = 2;
  } else {
    return raw;
  }
  var authorityEnd = raw.length;
  for (var i = authorityStart; i < raw.length; i++) {
    final unit = raw.codeUnitAt(i);
    if (unit == _slash || unit == _question || unit == _hash) {
      authorityEnd = i;
      break;
    }
  }
  final authority = raw.substring(authorityStart, authorityEnd);
  final at = authority.lastIndexOf('@');
  if (at < 0) return raw;
  final hostPort = authority.substring(at + 1);
  return '${raw.substring(0, authorityStart)}$hostPort'
      '${raw.substring(authorityEnd)}';
}

/// 公开给其它 JS 桥的 URL 凭据剥离入口：与 `book` / `chapter` / `chapters`
/// 投影同一口径（只剥离 authority 段的 userinfo，其余原样保留）。
String stripJsUrlCredentials(String raw) => _stripUrlCredentials(raw);

/// 非法 JS 参数哨兵（`null` 表示删除变量键，不能复用）。
const Object _invalidBookVariableValue = Object();

/// 规范化 `putVariable` 入参：null 透传（删除键）、字符串原样、有限数字
/// 与布尔转字符串；其余类型返回 [_invalidBookVariableValue]。
Object? _normalizeBookVariableValue(dynamic value) {
  if (value == null) return null;
  if (value is String) return value;
  if (value is bool) return value ? 'true' : 'false';
  if (value is num) {
    if (!value.isFinite) return _invalidBookVariableValue;
    if (value == value.truncateToDouble()) {
      return value.toInt().toString();
    }
    return value.toString();
  }
  return _invalidBookVariableValue;
}

/// 解析书级变量 JSON 文本为「变量名 → 字符串值」映射。
///
/// 文本为 null / 空白 / 非法 JSON / 非对象时返回空映射（不抛错、不回显
/// 原文）；非字符串值与非空白键之外的条目被忽略。
Map<String, String> _decodeBookVariableMap(String? text) {
  final raw = text;
  if (raw == null || raw.trim().isEmpty) return <String, String>{};
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } catch (_) {
    return <String, String>{};
  }
  if (decoded is! Map) return <String, String>{};
  final result = <String, String>{};
  decoded.forEach((key, value) {
    if (key is String && key.trim().isNotEmpty && value is String) {
      result[key] = value;
    }
  });
  return result;
}

/// 构造 `book` 上下文快照（含书级变量桥成员）。
///
/// - [book]：现有书籍详情模型；投影 `name` / `author` / `bookUrl` /
///   `tocUrl` / `coverUrl`（`coverUrl` 与 URL 字段同规则，剥离 userinfo
///   凭据段）。
/// - [variable]：调用方显式提供的书籍变量快照（JSON 文本；未提供为 null）。
/// - [bookKey]：书级变量分区键（`<内部 sourceKey>|<bookUrl>`）；为 null 或
///   空白时不读写任何分区。
/// - [variableStore]：书级变量持久存储；为 null 时 `putVariable` 只改本次
///   求值的内存映射（不跨求值保留）。
/// - [onHostError]：桥拒绝调用时的脱敏诊断回调：`(错误码, 成员名)`；成员名
///   固定为 `putVariable` / `setUseReplaceRule`。
Map<String, dynamic> buildJsBookBridge({
  required BookInfo book,
  String? variable,
  String? bookKey,
  JsBookVariableStore? variableStore,
  void Function(String code, String member)? onHostError,
}) => _assembleBookBridge(
  name: book.name,
  author: book.author,
  bookUrl: _stripUrlCredentials(book.bookUrl),
  tocUrl: _stripUrlCredentials(book.tocUrl),
  coverUrl: _stripUrlCredentials(book.coverUrl),
  variable: variable,
  bookKey: bookKey,
  variableStore: variableStore,
  onHostError: onHostError,
);

/// 从已归一的 `book` 投影重建可调用的 `book` 全局对象。
///
/// worker 桥要求 `RuleContext.book` 可跨 isolate 发送：函数成员会被归一化成
/// 文本，因此 `getVariable` / `putVariable` / `setUseReplaceRule` 等函数
/// 成员必须在求值器一侧重建（inProcess 路径同样走这里，保证两种执行位置
/// 语义一致）。投影中的字符串字段（`name` / `bookUrl` / `tocUrl` /
/// `coverUrl` / `variable`）原样沿用，其余成员不投影到 JS。
Map<String, dynamic> buildJsBookGlobal({
  required Map<String, dynamic> projection,
  String? variable,
  String? bookKey,
  JsBookVariableStore? variableStore,
  void Function(String code, String member)? onHostError,
}) {
  String textOf(String name) {
    final value = projection[name];
    return value is String ? value : '';
  }

  final rawVariable = projection['variable'];
  return _assembleBookBridge(
    name: textOf('name'),
    author: textOf('author'),
    bookUrl: _stripUrlCredentials(textOf('bookUrl')),
    tocUrl: _stripUrlCredentials(textOf('tocUrl')),
    coverUrl: _stripUrlCredentials(textOf('coverUrl')),
    variable: variable ?? (rawVariable is String ? rawVariable : null),
    bookKey: bookKey,
    variableStore: variableStore,
    onHostError: onHostError,
  );
}

/// `book` 桥成员装配：`variable` / `getVariable` / `putVariable` /
/// `variableMap` / `readConfig` / `setUseReplaceRule` 与只读字段。
Map<String, dynamic> _assembleBookBridge({
  required String name,
  required String author,
  required String bookUrl,
  required String tocUrl,
  required String coverUrl,
  String? variable,
  String? bookKey,
  JsBookVariableStore? variableStore,
  void Function(String code, String member)? onHostError,
}) {
  final store = variableStore;
  final key = bookKey != null && bookKey.trim().isNotEmpty ? bookKey : null;
  // 变量映射初始快照：store 有该书的覆盖分区时优先读覆盖值，否则回退入参
  // variable（JSON 文本）解析出的只读快照；非法 JSON 按空映射处理。
  final stored = key == null ? null : store?.variablesFor(key);
  final current = <String, String>{
    ...(stored ?? _decodeBookVariableMap(variable)),
  };
  final initialVariable = jsonEncode(current);

  dynamic getVariable([dynamic rawKey]) =>
      rawKey is String ? current[rawKey] : jsonEncode(current);

  dynamic putVariable([dynamic rawKey, dynamic rawValue]) {
    if (rawKey is! String || rawKey.trim().isEmpty) {
      onHostError?.call(RuleDiagnosticCode.jsException, 'putVariable');
      return null;
    }
    final normalized = _normalizeBookVariableValue(rawValue);
    if (identical(normalized, _invalidBookVariableValue)) {
      onHostError?.call(RuleDiagnosticCode.jsException, 'putVariable');
      return null;
    }
    final value = normalized as String?;
    if (value == null) {
      current.remove(rawKey);
    } else {
      current[rawKey] = value;
    }
    if (key != null && store != null) {
      switch (store.putVariable(key, rawKey, value)) {
        case JsBookVariableWriteResult.written:
          break;
        case JsBookVariableWriteResult.tooLong:
        case JsBookVariableWriteResult.tooManyBooks:
        case JsBookVariableWriteResult.tooManyVariables:
          onHostError?.call(RuleDiagnosticCode.resourceLimit, 'putVariable');
        case JsBookVariableWriteResult.invalidKey:
          onHostError?.call(RuleDiagnosticCode.jsException, 'putVariable');
      }
    }
    return value;
  }

  dynamic setUseReplaceRule([dynamic unused]) {
    onHostError?.call(
      RuleDiagnosticCode.capabilityUnsupported,
      'setUseReplaceRule',
    );
    return null;
  }

  return <String, dynamic>{
    'name': name,
    'author': author,
    'bookUrl': bookUrl,
    'tocUrl': tocUrl,
    'coverUrl': coverUrl,
    // 构造期快照：脚本写入后不自动刷新（同一次求值内用 getVariable() 读最新值）。
    'variable': initialVariable,
    'getVariable': getVariable,
    'putVariable': putVariable,
    // 构造期内存映射快照（JS 对象）；脚本写入不回写宿主。
    'variableMap': <String, String>{...current},
    // 每书 ReadConfig 投影尚未接入：固定 null，不伪造默认配置。
    'readConfig': null,
    'setUseReplaceRule': setUseReplaceRule,
  };
}

/// 构造只读 `chapter` 上下文快照。
///
/// - [chapter]：现有目录章节模型；投影 `title` / `url` / `index`。
/// - [tag]：章节标签只读快照；未提供时为 null，不由 `isVolume` / `isVip` /
///   `isPay` / `updateTime` 推导伪造。
/// - [variable]：调用方显式提供的章节变量只读快照（原样保留；未提供为
///   null，空串保持空串）；不读取也不持有任何变量仓库。
Map<String, dynamic> buildJsChapterBridge({
  required Chapter chapter,
  String? tag,
  String? variable,
}) {
  final variableSnapshot = variable;
  dynamic getVariable([dynamic unused]) => variableSnapshot;

  return <String, dynamic>{
    'title': chapter.title,
    'url': _stripUrlCredentials(chapter.url),
    'index': chapter.index,
    'tag': tag,
    'getVariable': getVariable,
  };
}

/// 构造目录全局 `chapters` 的只读投影。
///
/// 仅投影公开的 `index` / `title` / `url`：URL authority 段的 userinfo 凭据
/// 按与 `book` / `chapter` 相同的规则剥离；最多 [maxChapters] 条，超出截断。
/// 不暴露章节其它字段或任何书源凭据，也不保留可写入的集合引用。
List<Map<String, dynamic>> buildJsChaptersBridge(
  Iterable<Chapter> chapters, {
  int maxChapters = maxJsChapters,
}) {
  final result = <Map<String, dynamic>>[];
  for (final chapter in chapters) {
    if (result.length >= maxChapters) break;
    result.add(<String, dynamic>{
      'index': chapter.index,
      'title': chapter.title,
      'url': _stripUrlCredentials(chapter.url),
    });
  }
  return List<Map<String, dynamic>>.unmodifiable(result);
}
