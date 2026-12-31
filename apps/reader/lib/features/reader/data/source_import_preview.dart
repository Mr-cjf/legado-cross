/// 书源导入预览的数据模型与纯函数（不访问仓库、不写盘）。
///
/// 状态与判定口径对应交接稿 fixtures（01/02/03）与 prototype `showImportReview`：
/// 身份按（规范化地址, 去空白名称）判定，同址异名视为独立书源；
/// - `add`：新书源（默认勾选）；
/// - `update`：已有同址同名书源，且传入的 `lastUpdateTime` 较新（默认勾选）；
/// - `existing`：已有同址同名书源，传入的 `lastUpdateTime` 不较新（默认不勾选）；
/// - `conflict`：同一批次内地址与名称均重复（保留首项，后续项为冲突）；
/// - `invalid`：非对象条目、校验未通过或地址不可用（不可勾选）。
library;

import '../../../core/engine/js_library_scope.dart';
import '../../../core/legado_core.dart';

final RegExp _libraryFunctionTemplatePattern = RegExp(
  r'\{\{\s*[A-Za-z_][A-Za-z0-9_]*\s*\(\s*\)\s*\}\}',
);

final RegExp _localFunctionCallPattern = RegExp(
  r'^([A-Za-z_][A-Za-z0-9_]*)\s*\(\s*\)$',
);

/// 把书源地址规范化为稳定主键：协议/主机小写、去掉片段与根路径之外的差异，
/// 并按原型 `new URL(...).href` 口径为根地址补尾斜杠。
///
/// 不合法时抛出 [FormatException]，消息为面向用户的中文说明。
String canonicalSourceUrl(String raw) {
  final trimmed = raw.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null) {
    throw const FormatException('书源地址需要以 http:// 或 https:// 开头。');
  }
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') {
    throw const FormatException('书源地址需要以 http:// 或 https:// 开头。');
  }
  if (uri.userInfo.isNotEmpty) {
    throw const FormatException('书源地址不能包含用户名或密码。');
  }
  if (uri.host.isEmpty) {
    throw const FormatException('书源地址需要以 http:// 或 https:// 开头。');
  }
  final withoutFragment = uri.removeFragment();
  if (withoutFragment.path.isEmpty) {
    return withoutFragment.replace(path: '/').toString();
  }
  return withoutFragment.toString();
}

String? _missingSearchConfiguration(BookSource source) {
  if (source.searchUrl?.trim().isNotEmpty != true) return '未配置搜索';
  if (source.ruleSearch.bookList?.trim().isNotEmpty != true) {
    return '未配置搜索书籍列表规则';
  }
  return null;
}

/// 导入合并本地开关时使用原有的配置判定，保留暂不支持的配置及其开关。
bool sourceHasSearchConfiguration(BookSource source) =>
    _missingSearchConfiguration(source) == null;

/// 给出关键词搜索配置的可展示原因。
///
/// 静态记录保留原有的配置判定，由调用方展示尚未连接的状态。
String? sourceSearchUnavailableReason(
  BookSource source, {
  bool staticExternal = false,
}) =>
    _missingSearchConfiguration(source) ??
    (staticExternal
        ? null
        : searchUrlUnsupportedReason(
            source.searchUrl!,
            source.bookSourceUrl,
            localFunctionValues: _staticLocalFunctionValues(source),
          ));

/// 纯静态预检搜索地址中的 `{{name()}}` 本地函数模板：
///
/// 仅当 `jsLib` 先通过 [JsLibraryScope.wrap] 的 AST 预检、不含保留函数名，
/// 且模板中出现的零参函数名全部已在库中声明时，才为这些函数返回同源占位
/// 取值，让 [searchUrlUnsupportedReason] 继续完成主机、用户信息与尾随选项
/// 校验；不执行任何脚本、不访问网络，真实取值与主机来源校验留到运行时。
/// 普通模板（不含 `{{name()}}`）直接返回空映射，保持原有路径不变。
Map<String, String> _staticLocalFunctionValues(BookSource source) {
  final rawSearchUrl = source.searchUrl;
  final jsLib = source.jsLib;
  if (rawSearchUrl == null || jsLib == null) {
    return const <String, String>{};
  }
  // 与 SourceParser.search 运行时使用同一共享纯函数：先去掉尾随 JSON 选项内
  // 字符串之外的结构空白，再判断控制字符与零参函数模板，保证预检与运行时对
  // 同一规范化值解析模板函数。
  final searchUrl = normalizeUrlOptionWhitespace(rawSearchUrl) ?? rawSearchUrl;
  if (_hasControlCharacter(searchUrl) ||
      !_libraryFunctionTemplatePattern.hasMatch(searchUrl)) {
    return const <String, String>{};
  }
  final wrapped = JsLibraryScope.wrap(jsLib);
  if (!wrapped.ok || JsLibraryScope.hasReservedIdentifiers(wrapped)) {
    return const <String, String>{};
  }
  final names = _templateFunctionNames(searchUrl, wrapped.identifiers.toSet());
  if (names == null || names.isEmpty) {
    return const <String, String>{};
  }
  final placeholder = _localFunctionPlaceholder(source.bookSourceUrl);
  if (placeholder == null) {
    return const <String, String>{};
  }
  return <String, String>{for (final name in names) name: placeholder};
}

List<String>? _templateFunctionNames(String template, Set<String> declared) {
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
    final match = _localFunctionCallPattern.firstMatch(inner);
    if (match == null) continue;
    final name = match.group(1)!;
    if (!declared.contains(name) || !seen.add(name)) continue;
    if (names.length >= JsLibraryScope.maxTemplateFunctionResolutions) {
      return null;
    }
    names.add(name);
  }
  return names;
}

String? _localFunctionPlaceholder(String bookSourceUrl) {
  final uri = Uri.tryParse(bookSourceUrl);
  if (uri == null) return null;
  final scheme = uri.scheme.toLowerCase();
  if ((scheme != 'http' && scheme != 'https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  return '$scheme://${uri.authority}/';
}

bool _hasControlCharacter(String value) {
  for (final unit in value.codeUnits) {
    if (unit < 0x20 || unit == 0x7f) return true;
  }
  return false;
}

bool sourceHasSearchCapability(
  BookSource source, {
  bool staticExternal = false,
}) =>
    sourceSearchUnavailableReason(source, staticExternal: staticExternal) ==
    null;

String sourceSearchDisplayName(BookSource source) {
  final name = source.bookSourceName.trim();
  return name.isEmpty || name.contains('://') ? '未命名书源' : name;
}

/// 是否有静态发现入口：`exploreUrl` 非空（仅 `ruleExplore.bookList` 不算）。
bool sourceHasDiscoverCapability(BookSource source) =>
    (source.exploreUrl ?? '').trim().isNotEmpty;

/// 预览条目状态。
enum SourceImportPreviewStatus {
  add('新增'),
  update('可更新'),
  existing('已存在'),
  conflict('冲突'),
  invalid('无效');

  const SourceImportPreviewStatus(this.label);

  /// 面向用户的标签文案。
  final String label;
}

/// 预览中的单个条目（保持输入顺序）。
class SourceImportPreviewItem {
  const SourceImportPreviewItem({
    required this.index,
    required this.status,
    this.source,
    this.existing,
    this.issues = const <ValidationIssue>[],
    this.rawUrl,
  });

  /// 在输入中的序号（0 起；单对象为 0）。
  final int index;

  final SourceImportPreviewStatus status;

  /// 解析后的新书源（地址已规范化，并携带规划后的本地 `sourceKey`）；
  /// `invalid`/`conflict` 为 null。
  final BookSource? source;

  /// 仓库中同址同名的已有书源；仅 `update` / `existing` 存在。
  final BookSource? existing;

  /// 本条目对应的本地书源键；无有效书源时为 null。
  String? get sourceKey => source?.sourceKey;

  /// `invalid` / `conflict` 的原因。
  final List<ValidationIssue> issues;

  /// 原始输入中的地址（用于失败定位与展示）。
  final String? rawUrl;

  /// 是否可以被用户勾选保存（新增/可更新/已存在）。
  bool get isSelectable =>
      status == SourceImportPreviewStatus.add ||
      status == SourceImportPreviewStatus.update ||
      status == SourceImportPreviewStatus.existing;

  /// 是否合法（非无效/冲突）。
  bool get isValid => isSelectable;

  /// 默认是否勾选：新增与可更新默认勾选，已存在默认不勾选。
  bool get defaultSelected =>
      status == SourceImportPreviewStatus.add ||
      status == SourceImportPreviewStatus.update;

  bool get hasExisting => existing != null;

  String get statusLabel => status.label;

  String get displayName {
    final name = source?.bookSourceName.trim() ?? '';
    if (name.isNotEmpty) return name;
    final url = displayUrl;
    if (url.isNotEmpty) {
      final uri = Uri.tryParse(url);
      if (uri != null && uri.host.isNotEmpty) return uri.host;
    }
    return '第 ${index + 1} 项';
  }

  String get displayUrl => source?.bookSourceUrl ?? (rawUrl ?? '').trim();

  /// `bookSourceType == 2` 为图片书源，其余为文本。
  String get typeLabel => (source?.bookSourceType ?? 0) == 2 ? '图片' : '文本';

  bool get enabled => source?.enabled ?? true;

  String get enabledLabel => enabled ? '已启用' : '已停用';

  String? get searchUnavailableReason =>
      source == null ? '未配置搜索' : sourceSearchUnavailableReason(source!);

  bool get searchCapable => searchUnavailableReason == null;

  bool get discoverCapable =>
      source != null && sourceHasDiscoverCapability(source!);

  /// 有效搜索开关：书源启用且支持关键词搜索。
  bool get searchEnabled => source != null && enabled && searchCapable;

  /// 有效发现开关：`enabledExplore` 且具备静态发现入口。
  bool get discoverEnabled =>
      source != null && source!.enabledExplore && discoverCapable;

  /// 转为仓库导入失败条目；可勾选条目返回 null。
  ImportFailure? get failure {
    if (isSelectable) return null;
    return ImportFailure(index: index, bookSourceUrl: rawUrl, issues: issues);
  }
}

/// 一次导入预览：包含全部输入条目及其状态（不写仓库）。
class SourceImportPreview {
  const SourceImportPreview({required this.items});

  final List<SourceImportPreviewItem> items;

  bool get isEmpty => items.isEmpty;

  bool get hasExisting => items.any((item) => item.hasExisting);

  int countOf(SourceImportPreviewStatus status) =>
      items.where((item) => item.status == status).length;

  int get addCount => countOf(SourceImportPreviewStatus.add);

  int get updateCount => countOf(SourceImportPreviewStatus.update);

  int get existingCount => countOf(SourceImportPreviewStatus.existing);

  int get conflictCount => countOf(SourceImportPreviewStatus.conflict);

  int get invalidCount => countOf(SourceImportPreviewStatus.invalid);

  int get selectableCount => items.where((item) => item.isSelectable).length;

  List<SourceImportPreviewItem> get selectableItems =>
      <SourceImportPreviewItem>[
        for (final item in items)
          if (item.isSelectable) item,
      ];

  List<SourceImportPreviewItem> get defaultSelectedItems =>
      <SourceImportPreviewItem>[
        for (final item in items)
          if (item.defaultSelected) item,
      ];

  /// 无效与冲突条目（确认落盘后仍计入失败摘要）。
  List<ImportFailure> get failures => <ImportFailure>[
    for (final item in items)
      if (item.failure case final ImportFailure failure) failure,
  ];
}
