/// JS 宿主 `book` / `chapter` 只读上下文绑定器。
///
/// 契约（当前实现策略，非上游源码复制；与 Legado `Book` / `BookChapter`
/// 的差异在此记录）：
/// - 由 [buildJsBookBridge] / [buildJsChapterBridge] 返回
///   `Map<String, dynamic>`，供 JS 宿主分别注入为 `book` / `chapter` 全局
///   对象；全部成员都是只读字段或只读快照方法，不发起任何 IO/网络，不持有
///   书库、变量仓库或请求对象引用，也不保留可写入的集合引用。
/// - 字段取自现有模型：[BookInfo] 投影 `name` / `bookUrl` / `tocUrl` /
///   `coverUrl`；[Chapter] 投影 `title` / `url` / `index`，`tag` 由调用方
///   按需提供。
///   缺失的可选值（`variable` / `tag`）原样保留为 null，不用空串、默认
///   文本或模型里的其他标志伪造；真实空串保持空串，不 trim、不补默认值。
/// - 只读：不提供 `putVariable` / `setVariable` / `putImgUrl` / `putLyric`
///   / `update` 等任何写入成员。`getVariable()` 返回构造时已固化的只读
///   变量快照原文（未提供为 null，空串保持空串），忽略多余实参，不暴露
///   也不回写底层变量存储。
/// - URL 凭据过滤：投影 `bookUrl` / `tocUrl` / `coverUrl` / `url` 时，若 URL 的
///   authority 段含 userinfo（`user:pass@`），只剥离 userinfo 段，其余
///   scheme / host / port / path / query / fragment 原样保留；无 userinfo
///   的 URL 原样返回，避免向 JS 泄露 URL 内嵌凭据。
/// - 凭据边界：不接受 `BookSource`、请求头、Cookie、登录信息或仓库对象；
///   `variable` 仅为调用方显式提供的书级/章级只读快照，调用方不得填入
///   宿主凭据或请求认证信息。
library;

import '../parser/parse_models.dart';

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

/// 构造只读 `book` 上下文快照。
///
/// - [book]：现有书籍详情模型；投影 `name` / `bookUrl` / `tocUrl` /
///   `coverUrl`（`coverUrl` 与 URL 字段同规则，剥离 userinfo 凭据段）。
/// - [variable]：调用方显式提供的书籍变量只读快照（原样保留；未提供为
///   null，空串保持空串）；不读取也不持有任何变量仓库。
Map<String, dynamic> buildJsBookBridge({
  required BookInfo book,
  String? variable,
}) {
  final variableSnapshot = variable;
  dynamic getVariable([dynamic unused]) => variableSnapshot;

  return <String, dynamic>{
    'name': book.name,
    'bookUrl': _stripUrlCredentials(book.bookUrl),
    'tocUrl': _stripUrlCredentials(book.tocUrl),
    'coverUrl': _stripUrlCredentials(book.coverUrl),
    'getVariable': getVariable,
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
