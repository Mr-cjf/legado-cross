/// Linux 系统代理读取器：环境变量优先，其次 GNOME gsettings。
///
/// 读取顺序（对齐 docs/design/platform-adaptation-layer.md §3.2 4)）：
/// 1. 环境变量按 `https_proxy` → `http_proxy` → `all_proxy` 查找（同名大写
///    回退、小写值优先）；命中即返回 configured，不启动任何外部命令。
///    只接受 `http://`（scheme 大小写不敏感）或无 scheme 的值；其它 scheme
///    （`socks5`/`socks5h`/`socks4`/`https`/`ftp` 等）视为无效候选并继续回退，
///    与 `dart_io_source_http_client.dart` 对 `HttpClient.findProxy` 的拒绝规则一致。
///    `no_proxy`（逗号分隔）映射为排除列表。
/// 2. 未命中环境变量时调用 GNOME `gsettings`（schema 见下方常量）：
///    `mode=manual` 取 https（否则 http）的 host/port；`mode=auto` 取
///    `autoconfig-url`（PAC）；`ignore-hosts` 映射为排除列表。
///    `mode=none`、命令失败或 gsettings 不可用均为 unconfigured。
///
/// 已知限制：KDE 的代理配置暂不支持；IPv6 仅尽力解析（`[::1]:8080`）。
/// 任何失败都不向上抛异常，由调用方按未配置（直连）降级。
///
/// 同时提供 [LinuxSystemProxyReader]：按 [SystemProxyReader] 契约的薄封装，
/// 供装配根（`createSystemProxyReader`）按平台注入。
library;

import 'dart:io';

import 'system_proxy_reader.dart';
import 'system_proxy_types.dart';

/// GNOME 代理 schema（依常见 GNOME 3/4 键名；发行版实测待验证）。
const String _kGnomeProxySchema = 'org.gnome.system.proxy';
const String _kGnomeHttpSchema = 'org.gnome.system.proxy.http';
const String _kGnomeHttpsSchema = 'org.gnome.system.proxy.https';

/// 代理环境变量候选（按优先级排列；每组为「小写, 大写」）。
const List<List<String>> _kProxyEnvKeys = <List<String>>[
  <String>['https_proxy', 'HTTPS_PROXY'],
  <String>['http_proxy', 'HTTP_PROXY'],
  <String>['all_proxy', 'ALL_PROXY'],
];

/// no_proxy 环境变量候选（小写优先）。
const List<String> _kNoProxyEnvKeys = <String>['no_proxy', 'NO_PROXY'];

/// URL 中结束 `host:port` 的字符（路径、查询、片段）。
final RegExp _kUrlTerminator = RegExp(r'[/?#]');

/// GVariant 字符串数组中的单引号字符串（支持反斜杠转义）。
final RegExp _kGvariantQuotedString = RegExp(r"'((?:[^'\\]|\\.)*)'");

/// 读取 Linux 系统代理配置。
///
/// [runner] 可注入，默认 [runSystemProxyCommand]；[environment] 为 null 时
/// 使用 [Platform.environment]（测试可注入固定映射，不依赖宿主机环境）。
/// 不向上抛异常：无法读取时返回 unconfigured。
Future<SystemProxyReadResult> readLinuxSystemProxy({
  SystemProxyCommandRunner runner = runSystemProxyCommand,
  Map<String, String>? environment,
}) async {
  try {
    final env = environment ?? Platform.environment;
    final envInfo = _proxyInfoFromEnvironment(env);
    if (envInfo != null) {
      return SystemProxyReadResult.configured(envInfo);
    }
    return await _readFromGnomeSettings(runner);
  } catch (_) {
    return const SystemProxyReadResult.unconfigured();
  }
}

/// 按 [SystemProxyReader] 契约封装 Linux 读取器，供装配根按平台注入。
///
/// 行为与 [readLinuxSystemProxy] 完全一致（环境变量优先，其次 GNOME
/// `gsettings`）；不缓存、不向上抛异常。
class LinuxSystemProxyReader implements SystemProxyReader {
  const LinuxSystemProxyReader({
    this.runner = runSystemProxyCommand,
    this.environment,
  });

  /// 外部命令执行器；默认执行真实 `gsettings`。测试可注入假实现。
  final SystemProxyCommandRunner runner;

  /// 环境变量映射；null 时使用 `Platform.environment`（测试可注入固定值）。
  final Map<String, String>? environment;

  @override
  Future<SystemProxyReadResult> read() =>
      readLinuxSystemProxy(runner: runner, environment: environment);
}

/// 从环境变量读取代理；无有效配置时返回 null。
SystemProxyInfo? _proxyInfoFromEnvironment(Map<String, String> environment) {
  for (final keys in _kProxyEnvKeys) {
    for (final key in keys) {
      final value = environment[key]?.trim();
      if (value == null || value.isEmpty) continue;
      final endpoint = _parseProxyEndpoint(value);
      if (endpoint == null) continue;
      return SystemProxyInfo(
        host: endpoint.host,
        port: endpoint.port,
        exclusionList: List<String>.unmodifiable(
          _noProxyExclusions(environment),
        ),
      );
    }
  }
  return null;
}

/// 解析 no_proxy（逗号分隔）为排除列表；小写优先、大写回退。
List<String> _noProxyExclusions(Map<String, String> environment) {
  for (final key in _kNoProxyEnvKeys) {
    final raw = environment[key]?.trim();
    if (raw == null || raw.isEmpty) continue;
    final entries = <String>[];
    for (final part in raw.split(',')) {
      final value = part.trim();
      if (value.isNotEmpty) entries.add(value);
    }
    if (entries.isNotEmpty) return entries;
  }
  return const <String>[];
}

/// 解析 `http://host:port`、`host:port`、`[::1]:port` 形式的代理地址。
///
/// 只接受 `http`（大小写不敏感）或无 scheme 的值；其它 scheme
/// （`socks5`、`socks5h`、`socks4`、`https`、`ftp` 等）返回 null，
/// 由调用方按无效候选跳过并继续回退：`HttpClient.findProxy` 只能向
/// 明文 HTTP 代理发送 `PROXY` 指令。
({String host, int port})? _parseProxyEndpoint(String raw) {
  var value = raw.trim();
  final schemeEnd = value.indexOf('://');
  if (schemeEnd >= 0) {
    final scheme = value.substring(0, schemeEnd).toLowerCase();
    if (scheme != 'http') return null;
    value = value.substring(schemeEnd + 3);
  }
  final at = value.lastIndexOf('@');
  if (at >= 0) value = value.substring(at + 1);
  final terminator = value.indexOf(_kUrlTerminator);
  if (terminator >= 0) value = value.substring(0, terminator);
  if (value.isEmpty) return null;

  final String host;
  final String portText;
  if (value.startsWith('[')) {
    final close = value.indexOf(']');
    if (close <= 1) return null;
    host = value.substring(1, close);
    final rest = value.substring(close + 1);
    if (!rest.startsWith(':')) return null;
    portText = rest.substring(1);
  } else {
    final colon = value.lastIndexOf(':');
    if (colon <= 0) return null;
    host = value.substring(0, colon);
    portText = value.substring(colon + 1);
  }
  final port = int.tryParse(portText.trim());
  final normalizedHost = host.trim();
  if (normalizedHost.isEmpty || port == null || port <= 0 || port > 65535) {
    return null;
  }
  return (host: normalizedHost, port: port);
}

/// 通过 GNOME gsettings 读取代理；命令失败/键缺失按未配置处理。
Future<SystemProxyReadResult> _readFromGnomeSettings(
  SystemProxyCommandRunner runner,
) async {
  final modeValue = await _gsettingsGet(runner, _kGnomeProxySchema, 'mode');
  if (modeValue == null) return const SystemProxyReadResult.unconfigured();
  final mode = _stripGvariantQuotes(modeValue);
  if (mode == 'manual') return _readManualGnomeProxy(runner);
  if (mode == 'auto') return _readAutoGnomeProxy(runner);
  // 'none' 与未知取值：未配置代理。
  return const SystemProxyReadResult.unconfigured();
}

/// manual 模式：https host/port 优先，其次 http；映射 ignore-hosts。
Future<SystemProxyReadResult> _readManualGnomeProxy(
  SystemProxyCommandRunner runner,
) async {
  final httpsEndpoint = await _readGnomeProxyEndpoint(
    runner,
    _kGnomeHttpsSchema,
  );
  final endpoint =
      httpsEndpoint ?? await _readGnomeProxyEndpoint(runner, _kGnomeHttpSchema);
  if (endpoint == null) return const SystemProxyReadResult.unconfigured();
  final exclusionList = await _readGnomeIgnoreHosts(runner);
  return SystemProxyReadResult.configured(
    SystemProxyInfo(
      host: endpoint.host,
      port: endpoint.port,
      exclusionList: exclusionList,
    ),
  );
}

/// auto 模式：autoconfig-url 作为 PAC 地址；空地址视为未配置。
Future<SystemProxyReadResult> _readAutoGnomeProxy(
  SystemProxyCommandRunner runner,
) async {
  final urlValue = await _gsettingsGet(
    runner,
    _kGnomeProxySchema,
    'autoconfig-url',
  );
  if (urlValue == null) return const SystemProxyReadResult.unconfigured();
  final pacUrl = _stripGvariantQuotes(urlValue);
  if (pacUrl.isEmpty) return const SystemProxyReadResult.unconfigured();
  final exclusionList = await _readGnomeIgnoreHosts(runner);
  return SystemProxyReadResult.configured(
    SystemProxyInfo(
      host: '',
      port: 0,
      exclusionList: exclusionList,
      pacUrl: pacUrl,
    ),
  );
}

/// 读取某协议的 host/port；host 为空、port 非法或命令失败时返回 null。
Future<({String host, int port})?> _readGnomeProxyEndpoint(
  SystemProxyCommandRunner runner,
  String schema,
) async {
  final hostValue = await _gsettingsGet(runner, schema, 'host');
  if (hostValue == null) return null;
  final host = _stripGvariantQuotes(hostValue);
  if (host.isEmpty) return null;
  final portValue = await _gsettingsGet(runner, schema, 'port');
  if (portValue == null) return null;
  final port = int.tryParse(portValue.trim());
  if (port == null || port <= 0 || port > 65535) return null;
  return (host: host, port: port);
}

/// 读取 GNOME ignore-hosts（字符串数组）为排除列表；失败时为空列表。
Future<List<String>> _readGnomeIgnoreHosts(
  SystemProxyCommandRunner runner,
) async {
  final raw = await _gsettingsGet(runner, _kGnomeProxySchema, 'ignore-hosts');
  if (raw == null) return const <String>[];
  return List<String>.unmodifiable(_parseGvariantStringArray(raw));
}

/// 调用 `gsettings get <schema> <key>`；非 0 退出码视为读取失败。
Future<String?> _gsettingsGet(
  SystemProxyCommandRunner runner,
  String schema,
  String key,
) async {
  final result = await runner('gsettings', <String>['get', schema, key]);
  if (result.exitCode != 0) return null;
  return result.stdout.trim();
}

/// 去掉 GVariant 字符串的外层单/双引号并反转义（幂等）。
String _stripGvariantQuotes(String raw) {
  final text = raw.trim();
  if (text.length >= 2) {
    final first = text[0];
    final last = text[text.length - 1];
    if ((first == "'" && last == "'") || (first == '"' && last == '"')) {
      return _unescapeGvariantString(text.substring(1, text.length - 1));
    }
  }
  return text;
}

/// 解析 GVariant 字符串数组（如 `['*.local', '10.0.0.0/8']`）。
List<String> _parseGvariantStringArray(String raw) {
  final open = raw.indexOf('[');
  final close = raw.lastIndexOf(']');
  if (open < 0 || close <= open) return const <String>[];
  final body = raw.substring(open + 1, close);
  if (body.trim().isEmpty) return const <String>[];
  final entries = <String>[];
  for (final match in _kGvariantQuotedString.allMatches(body)) {
    final value = _unescapeGvariantString(match.group(1) ?? '').trim();
    if (value.isNotEmpty) entries.add(value);
  }
  if (entries.isNotEmpty) return entries;
  // 兜底：没有引号的写法按逗号拆分。
  for (final part in body.split(',')) {
    final value = part.trim();
    if (value.isNotEmpty) entries.add(value);
  }
  return entries;
}

/// 反转义 GVariant/CLI 风格的反斜杠转义（`\'`、`\\` 等）。
String _unescapeGvariantString(String value) {
  if (!value.contains('\\')) return value;
  final buffer = StringBuffer();
  for (var i = 0; i < value.length; i++) {
    final char = value[i];
    if (char == '\\' && i + 1 < value.length) {
      i++;
      buffer.write(value[i]);
    } else {
      buffer.write(char);
    }
  }
  return buffer.toString();
}
