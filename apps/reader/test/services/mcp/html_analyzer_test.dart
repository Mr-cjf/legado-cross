import 'dart:convert';
import 'dart:io';

import 'package:charset/charset.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/mcp/html_analyzer.dart';

/// 离线 HTML fixture：覆盖 title、meta、base、相对/重复/非网页链接、搜索表单与普通表单。
const String _fixture = '''
<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="description" content="示例书库">
  <meta property="og:title" content="书库">
  <title> 示例书库 - 首页 </title>
  <base href="https://example.test/">
</head>
<body>
  <a href="/book/1">书一</a>
  <a href="/book/1#comments">书一评论</a>
  <a href="javascript:void(0)">脚本</a>
  <a href="mailto:a@example.test">邮件</a>
  <a href="https://other.test/page">外链</a>
  <a href="https://other.test/page">重复</a>
  <a href="//cdn.example.test/x">协议相对</a>
  <a href="/s?wd=abc&ie=utf-8">站内搜索</a>
  <form action="/search" method="get">
    <input type="search" name="q" placeholder="搜索书名">
    <input type="hidden" name="ie" value="utf-8">
    <input type="submit" name="go" value="搜索">
  </form>
  <form action="/login" method="POST">
    <input name="username">
    <input name="password" type="password">
  </form>
</body>
</html>
''';

void main() {
  group('HtmlAnalyzer 离线解析', () {
    test('离线 fixture 分析不创建 HTTP 客户端（无网络调用）', () {
      final analysis = HttpOverrides.runZoned(
        () => const HtmlAnalyzer().analyze(
          _fixture,
          baseUrl: 'https://example.test/',
        ),
        createHttpClient: (_) => throw StateError('analyze_html 不应发起网络请求'),
      );
      expect(analysis.title, '示例书库 - 首页');
      expect(analysis.links, isNotEmpty);
    });

    test('提取 title、meta、form、去重链接与候选搜索 URL', () {
      final analysis = const HtmlAnalyzer().analyze(
        _fixture,
        baseUrl: 'https://example.test/',
      );
      expect(analysis.title, '示例书库 - 首页');
      expect(analysis.charset, 'utf-8');

      expect(analysis.metas.map((meta) => meta.name).toList(), <String>[
        'charset',
        'description',
        'og:title',
      ]);
      expect(analysis.metas[0].content, 'utf-8');
      expect(analysis.metas[1].content, '示例书库');
      expect(analysis.metas[2].content, '书库');

      expect(analysis.forms, hasLength(2));
      final searchForm = analysis.forms[0];
      expect(searchForm.action, 'https://example.test/search');
      expect(searchForm.method, 'GET');
      expect(searchForm.params, <String>['q', 'ie']);
      final loginForm = analysis.forms[1];
      expect(loginForm.action, 'https://example.test/login');
      expect(loginForm.method, 'POST');
      expect(loginForm.params, <String>['username', 'password']);

      expect(analysis.links, <String>[
        'https://example.test/book/1',
        'https://other.test/page',
        'https://cdn.example.test/x',
        'https://example.test/s?wd=abc&ie=utf-8',
      ]);

      expect(analysis.candidateSearchUrls, hasLength(2));
      final formCandidate = analysis.candidateSearchUrls[0];
      expect(
        formCandidate.url,
        'https://example.test/search?ie=utf-8&q={keyword}',
      );
      expect(formCandidate.source, 'form');
      expect(formCandidate.parameter, 'q');
      expect(formCandidate.method, 'GET');
      final linkCandidate = analysis.candidateSearchUrls[1];
      expect(linkCandidate.url, 'https://example.test/s?wd={keyword}&ie=utf-8');
      expect(linkCandidate.source, 'link');
      expect(linkCandidate.parameter, 'wd');
      expect(linkCandidate.method, 'GET');
    });

    test('toJson 输出 title/meta/forms/links/candidateSearchUrls', () {
      final json = const HtmlAnalyzer()
          .analyze(_fixture, baseUrl: 'https://example.test/')
          .toJson();
      expect(json['title'], '示例书库 - 首页');
      expect(json['charset'], 'utf-8');
      expect((json['meta'] as List).first, <String, dynamic>{
        'name': 'charset',
        'content': 'utf-8',
      });
      final forms = json['forms'] as List;
      expect(
        (forms.first as Map<String, dynamic>)['action'],
        'https://example.test/search',
      );
      expect((forms.first as Map<String, dynamic>)['params'], <String>[
        'q',
        'ie',
      ]);
      final candidates = json['candidateSearchUrls'] as List;
      expect(
        (candidates.first as Map<String, dynamic>)['url'],
        'https://example.test/search?ie=utf-8&q={keyword}',
      );
      expect(json['links'], hasLength(4));
    });

    test('baseUrl 用于解析相对链接、表单 action 与候选搜索 URL', () {
      const html =
          '<html><body>'
          '<a href="/book/2">书二</a>'
          '<a href="detail/3">详情</a>'
          '<form action="/search"><input type="search" name="q"></form>'
          '</body></html>';
      final analysis = const HtmlAnalyzer().analyze(
        html,
        baseUrl: 'https://site.test/dir/page.html',
      );
      expect(analysis.links, <String>[
        'https://site.test/book/2',
        'https://site.test/dir/detail/3',
      ]);
      expect(analysis.forms.single.action, 'https://site.test/search');
      expect(
        analysis.candidateSearchUrls.single.url,
        'https://site.test/search?q={keyword}',
      );
      expect(analysis.charset, isNull);
      expect(analysis.title, isNull);
    });

    test('表单搜索参数猜测：placeholder 与 action 关键词回退', () {
      const html = '''
      <form action="/find"><input name="text1" placeholder="请输入关键词"><input name="btn" type="submit"></form>
      <form action="/search"><input name="kw2"></form>
      <form action="/login"><input name="username"><input name="password" type="password"></form>
      ''';
      final analysis = const HtmlAnalyzer().analyze(
        html,
        baseUrl: 'https://site.test/',
      );
      expect(
        analysis.candidateSearchUrls.map((c) => c.parameter).toList(),
        <String>['text1', 'kw2'],
      );
      expect(analysis.candidateSearchUrls.map((c) => c.url).toList(), <String>[
        'https://site.test/find?text1={keyword}',
        'https://site.test/search?kw2={keyword}',
      ]);
      expect(
        analysis.candidateSearchUrls.every((c) => c.source == 'form'),
        isTrue,
      );
    });

    test('POST 搜索表单：候选带 method=POST 与参数名，URL 不拼占位符', () {
      const html =
          '<form action="https://site.test/search" method="post">'
          '<input type="search" name="q"></form>';
      final candidate = const HtmlAnalyzer()
          .analyze(html)
          .candidateSearchUrls
          .single;
      expect(candidate.method, 'POST');
      expect(candidate.url, 'https://site.test/search');
      expect(candidate.parameter, 'q');
      expect(candidate.source, 'form');
    });

    test('链接/候选数量受上限控制', () {
      final buffer = StringBuffer('<html><body>');
      for (var i = 0; i < 10; i++) {
        buffer.write('<a href="/b/$i">b</a>');
      }
      buffer.write('<form action="/s"><input name="q" type="search"></form>');
      buffer.write('</body></html>');
      final analysis = HtmlAnalyzer(
        maxLinks: 3,
        maxForms: 1,
      ).analyze(buffer.toString(), baseUrl: 'https://site.test/');
      expect(analysis.links, hasLength(3));
      expect(analysis.links.first, 'https://site.test/b/0');
      expect(analysis.candidateSearchUrls, hasLength(1));
    });

    test('空文档返回空结构', () {
      final analysis = const HtmlAnalyzer().analyze('');
      expect(analysis.title, isNull);
      expect(analysis.charset, isNull);
      expect(analysis.metas, isEmpty);
      expect(analysis.forms, isEmpty);
      expect(analysis.links, isEmpty);
      expect(analysis.candidateSearchUrls, isEmpty);
      expect(analysis.toJson(), <String, dynamic>{
        'title': null,
        'charset': null,
        'meta': <Map<String, dynamic>>[],
        'forms': <Map<String, dynamic>>[],
        'links': <String>[],
        'candidateSearchUrls': <Map<String, dynamic>>[],
      });
    });
  });

  group('HtmlAnalyzer 编码检测（charset 包）', () {
    test('analyzeBytes 按 meta charset 解码 GBK 页面', () {
      const html =
          '<html><head><meta charset="gbk"><title>中文书库</title></head>'
          '<body><form action="/s"><input name="wd"></form>'
          '<a href="/book/1">书</a></body></html>';
      final bytes = gbk.encode(html);
      final analysis = const HtmlAnalyzer().analyzeBytes(
        bytes,
        baseUrl: 'https://example.test/',
      );
      expect(analysis.charset, 'gbk');
      expect(analysis.title, '中文书库');
      expect(analysis.forms.single.params, <String>['wd']);
      expect(
        analysis.candidateSearchUrls.single.url,
        'https://example.test/s?wd={keyword}',
      );
      expect(analysis.links, <String>['https://example.test/book/1']);
    });

    test('响应头 charset 优先于 meta', () {
      const html =
          '<html><head><meta charset="gbk"><title>中文标题</title></head></html>';
      final decoded = HtmlAnalyzer.decodeHtmlBytes(
        utf8.encode(html),
        contentType: 'text/html; charset=utf-8',
      );
      expect(decoded.charset, 'utf-8');
      expect(decoded.text, contains('中文标题'));
    });

    test('无 charset 声明时默认 UTF-8', () {
      const html = '<html><head><title>默认编码</title></head></html>';
      final analysis = const HtmlAnalyzer().analyzeBytes(utf8.encode(html));
      expect(analysis.charset, 'utf-8');
      expect(analysis.title, '默认编码');
    });
  });
}
