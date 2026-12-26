/// 夹具 04（图库漫画离线回放）E2E 回放测试支撑。
///
/// 只提供：读取真实夹具文件的原始 JSON 文本、以及两个“零容忍”守卫
/// （网络 / JS 规则）。守卫一旦被调用即记录并抛错，用来证明整条 UI 路线
/// 走的是真实 [OfflineSample] 回放而不是隐藏的联网或 JS 执行。
library;

import 'dart:convert';

import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/contracts/source_http_client.dart';

import 'modu_fixtures.dart';

/// 夹具 04 的实际文件路径（由 [moduFixtureFile] 从当前目录向上定位）。
final String tukuFixture04Path = moduFixtureFile('04-tuku-comic.json').path;

/// 读取夹具 04 的原始 JSON 文本（即用户“粘贴导入”的输入）。
String loadTukuFixture04Text() =>
    moduFixtureFile('04-tuku-comic.json').readAsStringSync();

/// 读取夹具 04 的解析后结构（仅供断言用的读取，不代替原文输入）。
Map<String, dynamic> loadTukuFixture04() =>
    jsonDecode(loadTukuFixture04Text()) as Map<String, dynamic>;

/// 禁止联网守卫：任何抓取请求都会记录并抛错。
class ReplayNetworkGuard implements SourceHttpClient {
  final List<SourceRequest> attempts = <SourceRequest>[];
  bool closed = false;

  @override
  Future<SourceResponse> send(SourceRequest request) async {
    attempts.add(request);
    throw StateError('离线回放不应发起网络请求：${request.url}');
  }

  @override
  void close() {
    closed = true;
  }
}

/// 禁止 JS 守卫：任何规则求值都会记录并抛错。
class ReplayRuleGuard implements RuleEngine {
  final List<RuleRequest> attempts = <RuleRequest>[];

  @override
  Future<RuleResponse> evaluate(RuleRequest request) async {
    attempts.add(request);
    throw StateError('离线回放不应执行 JS/规则求值：${request.rule}');
  }
}
