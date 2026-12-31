/// HTML 解析结果缓存（LRU，按内容字符串复用 `dom.Document`）。
///
/// 书源规则求值会对同一份页面内容反复解析：目录 / 列表的每个字段都要走一次
/// CSS 或 XPath 规则、脚本里的 `Jsoup.parse`、正文块提取的 `parseFragment`，
/// 每次都 `html_parser.parse` 是重复劳动。本缓存按内容字符串做 LRU：命中返回
/// 同一实例，未命中才真正解析并计入 [HtmlDocumentCache.debugParseCount]。
///
/// 约束：
/// - 容量三重上限：条目数 [HtmlDocumentCache.maxEntries]、单条内容长度
///   [HtmlDocumentCache.maxEntryLength]、单表总字符数
///   [HtmlDocumentCache.maxTotalLength]；超出后驱逐最久未使用的条目，不会
///   无限增长，也避免 MB 级正文页常驻内存；
/// - 空内容与超过 [HtmlDocumentCache.maxEntryLength] 的内容不写入缓存（仍
///   正常解析并返回），避免重复解析大页面时占用内存；
/// - 缓存文档只供只读访问（当前求值路径只有查询 / 序列化，没有写 DOM）；
/// - 只缓存成功解析的结果：解析抛异常时不计入缓存，异常照常向上抛出；
/// - 文档与片段各自独立计数、独立容量，键空间互不干扰。
library;

import 'dart:collection';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

/// 按内容字符串做 LRU 的缓存表：条目数、单条长度与总字符数三重上限。
///
/// 键为内容字符串本身，`String.length`（UTF-16 码元）近似反映内容占用的
/// 内存量。默认上限取自 [HtmlDocumentCache] 的容量常量；XPath 的 XML 缓存
/// 也复用本类与同一组上限。
class ContentLruCache<V> {
  ContentLruCache({
    this.maxEntries = HtmlDocumentCache.maxEntries,
    this.maxEntryLength = HtmlDocumentCache.maxEntryLength,
    this.maxTotalLength = HtmlDocumentCache.maxTotalLength,
  });

  /// 条目数上限。
  final int maxEntries;

  /// 单条键的最大长度（超过则不写入缓存）。
  final int maxEntryLength;

  /// 全部条目键长度之和的最大值（超过则驱逐最久未使用的条目）。
  final int maxTotalLength;

  /// 插入顺序即最近使用顺序（末尾为最近使用）。
  final LinkedHashMap<String, V> _entries = LinkedHashMap<String, V>();

  int _totalLength = 0;

  /// 当前条目数。
  int get length => _entries.length;

  /// 当前所有条目键长度之和。
  int get totalLength => _totalLength;

  /// 命中返回缓存值并刷新其最近使用顺序；未命中返回 `null`（不改动缓存）。
  V? lookup(String key) {
    if (key.isEmpty) return null;
    final cached = _entries.remove(key);
    if (cached == null) return null;
    _entries[key] = cached;
    return cached;
  }

  /// 写入并维持三重上限：取出旧值后追加，超出时淘汰最久未使用的条目。
  ///
  /// 空内容与超过 [maxEntryLength] 的内容直接跳过（不缓存）。
  void store(String key, V value) {
    if (key.isEmpty || key.length > maxEntryLength) return;
    final existing = _entries.remove(key);
    if (existing != null) _totalLength -= key.length;
    _entries[key] = value;
    _totalLength += key.length;
    while (_entries.isNotEmpty &&
        (_entries.length > maxEntries || _totalLength > maxTotalLength)) {
      final oldestKey = _entries.keys.first;
      _entries.remove(oldestKey);
      _totalLength -= oldestKey.length;
    }
  }

  /// 清空所有条目与长度统计。
  void clear() {
    _entries.clear();
    _totalLength = 0;
  }
}

/// 按内容字符串缓存 HTML 解析结果的进程内 LRU。
class HtmlDocumentCache {
  HtmlDocumentCache._();

  /// 缓存容量（文档、片段各自独立的条目上限）。
  static const int maxEntries = 4;

  /// 单条内容可入缓存的最大长度（`String.length` 计，约 1 MiB）。
  ///
  /// 超过该长度的内容仍正常解析，只是不写入缓存，避免 MB 级正文页常驻内存。
  static const int maxEntryLength = 1024 * 1024;

  /// 单个缓存表的总字符预算（`String.length` 之和，约 2 MiB）。
  ///
  /// 写入后超出预算时从最久未使用的条目开始驱逐，直到满足预算。
  static const int maxTotalLength = 2 * 1024 * 1024;

  /// 完整文档缓存。
  static final ContentLruCache<dom.Document> _documents =
      ContentLruCache<dom.Document>();

  /// HTML 片段缓存（[parseFragment] 使用）。
  static final ContentLruCache<dom.DocumentFragment> _fragments =
      ContentLruCache<dom.DocumentFragment>();

  static int _parseCount = 0;
  static int _fragmentParseCount = 0;

  /// 解析（或命中缓存）HTML 内容对应的 [dom.Document]。
  ///
  /// 命中时返回同一实例并刷新其最近使用顺序；未命中时调用一次
  /// `html_parser.parse` 后存入缓存并淘汰超限条目。空内容与超过
  /// [maxEntryLength] 的内容不写入缓存（每次调用都真正解析）。
  static dom.Document parse(String content) {
    final cached = _documents.lookup(content);
    if (cached != null) return cached;
    _parseCount++;
    final document = html_parser.parse(content);
    _documents.store(content, document);
    return document;
  }

  /// 解析（或命中缓存）HTML 片段对应的 [dom.DocumentFragment]。
  ///
  /// 与 [parse] 同策略（LRU、条目数 / 单条长度 / 总字符数上限），单独计数，
  /// 避免与完整文档的缓存条目互相驱逐。
  static dom.DocumentFragment parseFragment(String content) {
    final cached = _fragments.lookup(content);
    if (cached != null) return cached;
    _fragmentParseCount++;
    final fragment = html_parser.parseFragment(content);
    _fragments.store(content, fragment);
    return fragment;
  }

  /// 真正调用 `html_parser.parse` 的次数（缓存命中不计入；解析抛异常的尝试
  /// 也计入，因为确实发起了一次解析）。
  static int get debugParseCount => _parseCount;

  /// 真正调用 `html_parser.parseFragment` 的次数（缓存命中不计入）。
  static int get debugFragmentParseCount => _fragmentParseCount;

  /// 当前缓存的文档条目数（测试 / 诊断用）。
  static int get debugDocumentCount => _documents.length;

  /// 当前缓存文档内容的总长度（`String.length` 之和，测试 / 诊断用）。
  static int get debugDocumentCharCount => _documents.totalLength;

  /// 当前缓存的片段条目数（测试 / 诊断用）。
  static int get debugFragmentCount => _fragments.length;

  /// 当前缓存片段内容的总长度（`String.length` 之和，测试 / 诊断用）。
  static int get debugFragmentCharCount => _fragments.totalLength;

  /// 清空缓存并归零统计（测试用）。
  static void clear() {
    _documents.clear();
    _fragments.clear();
    _parseCount = 0;
    _fragmentParseCount = 0;
  }
}
