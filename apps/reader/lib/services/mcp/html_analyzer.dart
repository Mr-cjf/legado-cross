/// Phase 0 MCP `analyze_html` 的离线 HTML 结构分析（纯本地解析，不发任何网络请求）。
///
/// 解析内容：
/// - [HtmlAnalysis.title]：`<title>` 文本；
/// - [HtmlAnalysis.metas]：`<meta>` 的 name / property / http-equiv / charset 与 content；
/// - [HtmlAnalysis.forms]：`<form>` 的 action（有 baseUrl / `<base href>` 时解析为绝对地址）、
///   method（缺省 GET，大写）与命名参数（input/select/textarea，去重，不含提交按钮）；
/// - [HtmlAnalysis.links]：`<a href>` 的 http/https 绝对地址（去重、去掉 fragment，
///   跳过 `javascript:` / `mailto:` / `tel:` / `data:` 等非网页链接）；
/// - [HtmlAnalysis.candidateSearchUrls]：候选搜索 URL（关键词占位符统一为 `{keyword}`），
///   来自带搜索参数的表单与带搜索参数的链接；
/// - [HtmlAnalysis.charset]：编码检测结果（[HtmlAnalyzer.analyzeBytes] 为实际解码字符集）。
///
/// 仅供只读取证：不执行脚本、不加载外部资源。
library;

import 'dart:typed_data';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import '../../core/engine/charset_decoder.dart';

/// 字节解码后的 HTML 文本与字符集。
class HtmlDecodedText {
  const HtmlDecodedText({required this.text, required this.charset});

  /// 解码后的文本。
  final String text;

  /// 实际用于解码的字符集名（如 `utf-8`、`gbk`）。
  final String charset;
}

/// 一个 `<meta>` 项。
class HtmlMetaInfo {
  const HtmlMetaInfo({required this.name, this.content});

  /// `name` / `property` / `http-equiv` 中第一个非空者（小写）；`<meta charset>` 记为 `charset`。
  final String name;

  /// `content` 属性值（`<meta charset>` 时为 charset 值）。
  final String? content;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'name': name,
    if (content != null) 'content': content,
  };
}

/// 一个 `<form>` 的结构摘要。
class HtmlFormInfo {
  const HtmlFormInfo({
    required this.action,
    required this.method,
    required this.params,
  });

  /// 解析后的 action（有 baseUrl 时为绝对地址；缺省 action 时回退到 baseUrl）。
  final String action;

  /// 大写方法名（缺省 `GET`）。
  final String method;

  /// 命名控件参数名（`input` / `select` / `textarea`，去重、按出现顺序，不含提交按钮）。
  final List<String> params;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'action': action,
    'method': method,
    'params': params,
  };
}

/// 候选搜索 URL（关键词占位符为 `{keyword}`）。
class HtmlSearchCandidate {
  const HtmlSearchCandidate({
    required this.url,
    required this.source,
    required this.parameter,
    required this.method,
  });

  /// 搜索 URL 模板：GET 时已包含 `{keyword}`；POST 时为表单 action 原地址，
  /// 关键词参数名由 [parameter] 给出、需放入请求体。
  final String url;

  /// 来源：`form` 或 `link`。
  final String source;

  /// 猜测的关键词参数名。
  final String parameter;

  /// 请求方法：`GET` 或 `POST`。
  final String method;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'url': url,
    'source': source,
    'parameter': parameter,
    'method': method,
  };
}

/// 离线分析结果（可直接 `prettyJson(analysis.toJson())` 输出）。
class HtmlAnalysis {
  const HtmlAnalysis({
    this.title,
    this.charset,
    this.metas = const <HtmlMetaInfo>[],
    this.forms = const <HtmlFormInfo>[],
    this.links = const <String>[],
    this.candidateSearchUrls = const <HtmlSearchCandidate>[],
  });

  /// 页面标题；缺失或空白时为 null。
  final String? title;

  /// 编码检测结果（`analyzeBytes` 时为实际解码字符集；`analyze` 时为 `<meta>` 检测值）。
  final String? charset;

  final List<HtmlMetaInfo> metas;
  final List<HtmlFormInfo> forms;
  final List<String> links;
  final List<HtmlSearchCandidate> candidateSearchUrls;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'title': title,
    'charset': charset,
    'meta': <Map<String, dynamic>>[for (final meta in metas) meta.toJson()],
    'forms': <Map<String, dynamic>>[for (final form in forms) form.toJson()],
    'links': links,
    'candidateSearchUrls': <Map<String, dynamic>>[
      for (final candidate in candidateSearchUrls) candidate.toJson(),
    ],
  };
}

/// 纯离线 HTML 分析器：只依赖 `package:html` 与 `charset` 包（经 [CharsetDecoder]），
/// 不创建任何 HTTP 客户端、不访问网络。
class HtmlAnalyzer {
  const HtmlAnalyzer({
    this.maxLinks = defaultMaxLinks,
    this.maxForms = defaultMaxForms,
    this.maxMetas = defaultMaxMetas,
    this.maxSearchCandidates = defaultMaxSearchCandidates,
  });

  static const int defaultMaxLinks = 200;
  static const int defaultMaxForms = 50;
  static const int defaultMaxMetas = 50;
  static const int defaultMaxSearchCandidates = 20;

  /// 链接输出上限。
  final int maxLinks;

  /// 表单输出上限。
  final int maxForms;

  /// meta 输出上限。
  final int maxMetas;

  /// 候选搜索 URL 输出上限。
  final int maxSearchCandidates;

  /// 解码字节并对 HTML 做结构分析。
  ///
  /// 字符集优先级（见 [CharsetDecoder]）：响应头 `Content-Type` 的 charset >
  /// BOM > HTML `<meta charset>` > 默认 UTF-8；未知字符集回退 UTF-8。
  /// [baseUrl] 用于解析相对链接 / 表单 action。
  HtmlAnalysis analyzeBytes(
    List<int> bytes, {
    String? contentType,
    String? baseUrl,
  }) {
    final decoded = decodeHtmlBytes(bytes, contentType: contentType);
    final analysis = analyze(decoded.text, baseUrl: baseUrl);
    return HtmlAnalysis(
      title: analysis.title,
      charset: decoded.charset,
      metas: analysis.metas,
      forms: analysis.forms,
      links: analysis.links,
      candidateSearchUrls: analysis.candidateSearchUrls,
    );
  }

  /// 分析已解码的 HTML 文本（纯离线）。[baseUrl] 用于把相对链接 / 表单 action
  /// 解析为绝对地址（文档 `<base href>` 优先）。
  HtmlAnalysis analyze(String html, {String? baseUrl}) {
    final document = html_parser.parse(html);
    final metas = _extractMetas(document);
    final charset = _charsetFromDocument(document);
    final base = _effectiveBase(document, baseUrl);
    final links = _extractLinks(document, base);
    final forms = _extractForms(document, base, baseUrl);
    final candidates = _collectCandidates(document, forms, links);
    final rawTitle = document.querySelector('title')?.text.trim();
    return HtmlAnalysis(
      title: rawTitle == null || rawTitle.isEmpty ? null : rawTitle,
      charset: charset,
      metas: metas,
      forms: forms,
      links: links,
      candidateSearchUrls: candidates,
    );
  }

  /// 字节解码入口（`charset` 包经 [CharsetDecoder] 检测与解码）。
  static HtmlDecodedText decodeHtmlBytes(
    List<int> bytes, {
    String? contentType,
  }) {
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final decoded = CharsetDecoder.decode(data, contentType: contentType);
    return HtmlDecodedText(text: decoded.text, charset: decoded.charset);
  }

  // ---------------------------------------------------------------------------
  // 提取实现
  // ---------------------------------------------------------------------------

  static final RegExp _charsetInContentType = RegExp(
    r'''charset\s*=\s*["']?\s*([a-zA-Z0-9_\-]+)''',
    caseSensitive: false,
  );

  /// 常见关键词参数名（小写）。
  static const Set<String> _searchParamNames = <String>{
    'q',
    'query',
    'search',
    'searchword',
    'search_word',
    'searchkey',
    'search_key',
    'keyword',
    'keywords',
    'kw',
    'wd',
    'word',
    'key',
    's',
    'k',
    'term',
  };

  static const Set<String> _skippedLinkSchemes = <String>{
    'javascript:',
    'mailto:',
    'tel:',
    'data:',
    'blob:',
  };

  List<HtmlMetaInfo> _extractMetas(dom.Document document) {
    final result = <HtmlMetaInfo>[];
    for (final element in document.querySelectorAll('meta')) {
      if (result.length >= maxMetas) break;
      final attributes = element.attributes;
      var name =
          attributes['name'] ??
          attributes['property'] ??
          attributes['http-equiv'];
      var content = attributes['content'];
      if ((name == null || name.trim().isEmpty) &&
          attributes['charset'] != null) {
        name = 'charset';
        content = attributes['charset'];
      }
      if (name == null || name.trim().isEmpty) continue;
      result.add(
        HtmlMetaInfo(name: name.trim().toLowerCase(), content: content?.trim()),
      );
    }
    return result;
  }

  String? _charsetFromDocument(dom.Document document) {
    for (final element in document.querySelectorAll('meta')) {
      final charset = element.attributes['charset']?.trim();
      if (charset != null && charset.isNotEmpty) {
        return charset.toLowerCase();
      }
      final httpEquiv = element.attributes['http-equiv']?.trim().toLowerCase();
      if (httpEquiv == 'content-type') {
        final content = element.attributes['content'];
        if (content != null) {
          final match = _charsetInContentType.firstMatch(content);
          if (match != null) return match.group(1)!.toLowerCase();
        }
      }
    }
    return null;
  }

  Uri? _effectiveBase(dom.Document document, String? baseUrl) {
    Uri? pageBase;
    if (baseUrl != null && baseUrl.trim().isNotEmpty) {
      pageBase = Uri.tryParse(baseUrl.trim());
    }
    final href = document
        .querySelector('base[href]')
        ?.attributes['href']
        ?.trim();
    if (href != null && href.isNotEmpty) {
      try {
        final parsed = Uri.parse(href);
        if (pageBase != null) return pageBase.resolveUri(parsed);
        return parsed;
      } on FormatException {
        return pageBase;
      }
    }
    return pageBase;
  }

  List<String> _extractLinks(dom.Document document, Uri? base) {
    final seen = <String>{};
    final result = <String>[];
    for (final anchor in document.querySelectorAll('a[href]')) {
      if (result.length >= maxLinks) break;
      final resolved = _resolveHttpLink(anchor.attributes['href'], base);
      if (resolved == null) continue;
      if (seen.add(resolved)) result.add(resolved);
    }
    return result;
  }

  /// 解析为去重用的 http/https 绝对链接（去掉 fragment；相对地址按 [base] 解析）。
  static String? _resolveHttpLink(String? raw, Uri? base) {
    if (raw == null) return null;
    final value = raw.trim();
    if (value.isEmpty || value.startsWith('#')) return null;
    final lower = value.toLowerCase();
    for (final scheme in _skippedLinkSchemes) {
      if (lower.startsWith(scheme)) return null;
    }
    Uri? uri;
    try {
      uri = Uri.parse(value);
      if (base != null && !uri.hasScheme) {
        uri = base.resolveUri(uri);
      }
    } on FormatException {
      return null;
    }
    if (!uri.isScheme('http') && !uri.isScheme('https')) return null;
    if (uri.host.isEmpty || uri.userInfo.isNotEmpty) return null;
    return uri.removeFragment().toString();
  }

  List<HtmlFormInfo> _extractForms(
    dom.Document document,
    Uri? base,
    String? baseUrl,
  ) {
    final result = <HtmlFormInfo>[];
    for (final form in document.querySelectorAll('form')) {
      if (result.length >= maxForms) break;
      final method = (form.attributes['method'] ?? 'GET').trim().toUpperCase();
      final action = _resolveAction(form.attributes['action'], base, baseUrl);
      final params = <String>[];
      final seen = <String>{};
      for (final control in form.querySelectorAll('input, select, textarea')) {
        final name = control.attributes['name']?.trim();
        if (name == null || name.isEmpty) continue;
        if (control.localName == 'input') {
          final type = (control.attributes['type'] ?? 'text')
              .trim()
              .toLowerCase();
          if (type == 'submit' ||
              type == 'button' ||
              type == 'reset' ||
              type == 'image') {
            continue;
          }
        }
        if (seen.add(name)) params.add(name);
      }
      result.add(
        HtmlFormInfo(
          action: action,
          method: method.isEmpty ? 'GET' : method,
          params: params,
        ),
      );
    }
    return result;
  }

  /// 解析表单 action：缺省回退到 baseUrl；相对地址基于 [base] 解析；
  /// 无法解析或为 `javascript:` 时返回空串。
  static String _resolveAction(String? rawAction, Uri? base, String? baseUrl) {
    final value = rawAction?.trim();
    if (value == null || value.isEmpty) {
      if (base != null) return base.toString();
      return baseUrl?.trim() ?? '';
    }
    if (value.toLowerCase().startsWith('javascript:')) return '';
    try {
      final uri = Uri.parse(value);
      if (base != null && !uri.hasScheme) {
        return base.resolveUri(uri).toString();
      }
      return uri.toString();
    } on FormatException {
      return '';
    }
  }

  List<HtmlSearchCandidate> _collectCandidates(
    dom.Document document,
    List<HtmlFormInfo> forms,
    List<String> links,
  ) {
    final result = <HtmlSearchCandidate>[];
    final seen = <String>{};
    void add(HtmlSearchCandidate candidate) {
      if (result.length >= maxSearchCandidates) return;
      if (seen.add('${candidate.method} ${candidate.url}')) {
        result.add(candidate);
      }
    }

    for (final candidate in _formSearchCandidates(document, forms)) {
      add(candidate);
    }
    for (final candidate in _linkSearchCandidates(links)) {
      add(candidate);
    }
    return result;
  }

  List<HtmlSearchCandidate> _formSearchCandidates(
    dom.Document document,
    List<HtmlFormInfo> forms,
  ) {
    final result = <HtmlSearchCandidate>[];
    final elements = document.querySelectorAll('form');
    final count = elements.length < forms.length
        ? elements.length
        : forms.length;
    for (var i = 0; i < count; i++) {
      final form = elements[i];
      final info = forms[i];
      if (info.action.isEmpty || info.action.startsWith('#')) continue;
      final param = _guessFormSearchParam(form);
      if (param == null) continue;
      if (info.method == 'POST') {
        result.add(
          HtmlSearchCandidate(
            url: info.action,
            source: 'form',
            parameter: param,
            method: 'POST',
          ),
        );
        continue;
      }
      final actionUri = Uri.tryParse(info.action);
      if (actionUri == null) continue;
      final hidden = <String, String>{};
      for (final control in form.querySelectorAll('input[type="hidden"]')) {
        final name = control.attributes['name']?.trim();
        if (name == null || name.isEmpty || name == param) continue;
        hidden.putIfAbsent(name, () => control.attributes['value'] ?? '');
      }
      result.add(
        HtmlSearchCandidate(
          url: _buildKeywordTemplate(actionUri, param, extraParams: hidden),
          source: 'form',
          parameter: param,
          method: 'GET',
        ),
      );
    }
    return result;
  }

  List<HtmlSearchCandidate> _linkSearchCandidates(List<String> links) {
    final result = <HtmlSearchCandidate>[];
    for (final link in links) {
      final uri = Uri.tryParse(link);
      if (uri == null) continue;
      for (final entry in uri.queryParametersAll.entries) {
        if (!_isSearchParamName(entry.key)) continue;
        result.add(
          HtmlSearchCandidate(
            url: _buildKeywordTemplate(uri, entry.key),
            source: 'link',
            parameter: entry.key,
            method: 'GET',
          ),
        );
        break;
      }
    }
    return result;
  }

  /// 猜测表单的关键词参数名。
  ///
  /// 规则：`input[type=search]` 优先；其次参数名命中常见搜索词；
  /// 再其次 placeholder / aria-label / title 含“搜 / search / 关键词 / 关键字”；
  /// 最后当表单 action / id / class / role 像搜索表单时取首个文本控件。
  static String? _guessFormSearchParam(dom.Element form) {
    String? firstTextName;
    for (final control in form.querySelectorAll('input, select, textarea')) {
      final name = control.attributes['name']?.trim();
      if (name == null || name.isEmpty) continue;
      if (control.localName == 'input') {
        final type = (control.attributes['type'] ?? 'text')
            .trim()
            .toLowerCase();
        if (type == 'search') return name;
        if (type == 'hidden' ||
            type == 'submit' ||
            type == 'button' ||
            type == 'reset' ||
            type == 'image' ||
            type == 'checkbox' ||
            type == 'radio' ||
            type == 'file' ||
            type == 'password') {
          continue;
        }
      }
      if (_isSearchParamName(name)) return name;
      final hint = <String>[
        control.attributes['placeholder'] ?? '',
        control.attributes['aria-label'] ?? '',
        control.attributes['title'] ?? '',
      ].join(' ').toLowerCase();
      if (hint.contains('搜') ||
          hint.contains('search') ||
          hint.contains('关键词') ||
          hint.contains('关键字')) {
        return name;
      }
      firstTextName ??= name;
    }
    if (firstTextName == null) return null;
    final formHint = <String>[
      form.attributes['action'] ?? '',
      form.attributes['id'] ?? '',
      form.attributes['class'] ?? '',
      form.attributes['role'] ?? '',
    ].join(' ').toLowerCase();
    if (formHint.contains('search') ||
        formHint.contains('搜') ||
        formHint.contains('query')) {
      return firstTextName;
    }
    return null;
  }

  static bool _isSearchParamName(String name) =>
      _searchParamNames.contains(name.trim().toLowerCase());

  /// 构造搜索 URL 模板：目标参数值替换为 `{keyword}`，其余参数原样保留；
  /// 目标参数不存在时追加在末尾；[extraParams] 为额外补充参数（如隐藏字段）。
  static String _buildKeywordTemplate(
    Uri uri,
    String keywordParam, {
    Map<String, String> extraParams = const <String, String>{},
  }) {
    final pairs = <String>[];
    final seenKeys = <String>{};
    var keywordAdded = false;
    for (final entry in uri.queryParametersAll.entries) {
      final key = entry.key;
      seenKeys.add(key);
      if (key == keywordParam) {
        if (!keywordAdded) {
          pairs.add('${Uri.encodeQueryComponent(key)}={keyword}');
          keywordAdded = true;
        }
        continue;
      }
      final values = entry.value.isEmpty ? const <String>[''] : entry.value;
      for (final value in values) {
        pairs.add(
          '${Uri.encodeQueryComponent(key)}=${Uri.encodeQueryComponent(value)}',
        );
      }
    }
    for (final entry in extraParams.entries) {
      final key = entry.key;
      if (key == keywordParam || seenKeys.contains(key)) continue;
      seenKeys.add(key);
      pairs.add(
        '${Uri.encodeQueryComponent(key)}=${Uri.encodeQueryComponent(entry.value)}',
      );
    }
    if (!keywordAdded) {
      pairs.add('${Uri.encodeQueryComponent(keywordParam)}={keyword}');
    }
    return '${_withoutQueryAndFragment(uri)}?${pairs.join('&')}';
  }

  static String _withoutQueryAndFragment(Uri uri) {
    var text = uri.toString();
    final hash = text.indexOf('#');
    if (hash >= 0) text = text.substring(0, hash);
    final question = text.indexOf('?');
    if (question >= 0) text = text.substring(0, question);
    return text;
  }
}
