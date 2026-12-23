/// L1 离线闭环夹具：本地回环 HTTP 源站 + 声明式书源模板。
///
/// 站点页面来自 [agentLoopbackFixtureDir]/site 下的静态文件，书源来自同目录的
/// `source_broken.json`（目录规则故意写错）与 `source_fixed.json`（全链路可过）。
/// 全部监听 `InternetAddress.loopbackIPv4` + 端口 0，不访问真实网络。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:legado_cross/core/models/book_source.dart';

/// 书源模板与静态站点所在目录（相对包根，`flutter test` 的工作目录）。
const String agentLoopbackFixtureDir = 'test/fixtures/agent_loopback';

/// 本地回环夹具源站。
class LoopbackSite {
  LoopbackSite._(this._server, this._siteDirectory, this._pages);

  final HttpServer _server;
  final Directory _siteDirectory;
  final Map<String, String> _pages;

  /// 站点根地址，形如 `http://127.0.0.1:52341`（不含结尾斜杠）。
  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  /// 书源 `bookSourceUrl`，与 [baseUrl] 相同。
  String get sourceUrl => baseUrl;

  int get port => _server.port;

  /// 启动源站（端口 0 自动分配）。
  static Future<LoopbackSite> start() async {
    final siteDirectory = Directory(
      '$agentLoopbackFixtureDir${Platform.pathSeparator}site',
    );
    if (!await siteDirectory.exists()) {
      throw StateError(
        '未找到夹具站点目录：${siteDirectory.absolute.path}'
        '（当前工作目录：${Directory.current.path}）',
      );
    }
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final site = LoopbackSite._(server, siteDirectory, const <String, String>{
      '/search': 'search.html',
      '/book/1.html': 'book_1.html',
      '/book/1/toc.html': 'toc_1.html',
      '/book/1/1.html': 'chapter_1.html',
      '/book/1/2.html': 'chapter_2.html',
    });
    server.listen(site._handle);
    return site;
  }

  Future<void> _handle(HttpRequest request) async {
    final page = _pages[request.uri.path];
    if (page == null) {
      request.response.statusCode = HttpStatus.notFound;
      request.response.write('not found');
      await request.response.close();
      return;
    }
    final body = await File(
      '${_siteDirectory.path}${Platform.pathSeparator}$page',
    ).readAsString();
    request.response.headers.contentType = ContentType.html;
    request.response.write(body);
    await request.response.close();
  }

  /// 读取书源 JSON 模板，并把 `{{BASE}}` 替换为当前站点地址。
  Map<String, dynamic> sourceJson({bool fixed = true}) {
    final name = fixed ? 'source_fixed.json' : 'source_broken.json';
    final raw = File(
      '$agentLoopbackFixtureDir${Platform.pathSeparator}$name',
    ).readAsStringSync();
    final text = raw.replaceAll('{{BASE}}', baseUrl);
    return Map<String, dynamic>.from(jsonDecode(text) as Map);
  }

  /// 构造书源对象；`fixed` 为 false 时返回目录规则故意写错的初始版本。
  BookSource source({bool fixed = true}) =>
      BookSource.fromJson(sourceJson(fixed: fixed));

  Future<void> close() => _server.close(force: true);
}
