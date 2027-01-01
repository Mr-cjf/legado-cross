/// Windows 系统代理读取：调用 `reg query` 查询 Internet Settings 注册表键。
///
/// 采用纯 Dart 进程调用 + fixture 可测的文本解析（不新增原生通道）：
/// - 命令启动失败或超时（[kSystemProxyCommandFailureExitCode]）→ `unsupported`，
///   表示读不到配置而不是没配置；其它非 0 退出码（如键不存在）与输出无法识别
///   → `unconfigured`（调用方直连降级）；
/// - `ProxyEnable` 只有为 `0x1`（REG_DWORD）才视手动代理开启，缺失、为 0 或其它值
///   时即使存在 `ProxyServer` 也不手动代理；
/// - 手动代理有效时优先使用手动代理且不携带 `AutoConfigURL`（与 macOS 一致）；
///   无有效手动代理时 `AutoConfigURL` 非空才按 PAC 原样携带，由调用方按
///   「不支持 PAC → 直连 + 诊断」处理。
library;

import 'system_proxy_reader.dart';
import 'system_proxy_types.dart';

/// 读取 Windows 系统代理所用的可执行文件名。
const String kWindowsSystemProxyExecutable = 'reg';

/// `Internet Settings` 注册表键路径（当前用户，`reg query` 的查询目标）。
const String kWindowsInternetSettingsKey =
    r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings';

/// 读取 Windows 系统代理所用的命令参数（`reg query <键>`）。
const List<String> kWindowsSystemProxyArguments = <String>[
  'query',
  kWindowsInternetSettingsKey,
];

/// 调用 `reg query` 并解析 Windows 系统代理配置。
///
/// [runner] 默认 [runSystemProxyCommand]，测试可注入假实现，不启动真实进程。
/// 退出码语义：
/// - [kSystemProxyCommandFailureExitCode]（启动失败/超时）→ `unsupported`，
///   表示读不到配置而不是没配置；
/// - 其它非 0 退出码（如键不存在）→ `unconfigured`；
/// - 退出码 0 但输出中没有启用的代理配置 → `unconfigured`。
///
/// runner 抛出异常同样返回 `unconfigured`，不向调用方抛出。
Future<SystemProxyReadResult> readWindowsSystemProxy({
  SystemProxyCommandRunner runner = runSystemProxyCommand,
}) async {
  final SystemProxyCommandResult result;
  try {
    result = await runner(
      kWindowsSystemProxyExecutable,
      kWindowsSystemProxyArguments,
    );
  } catch (_) {
    return const SystemProxyReadResult.unconfigured();
  }
  if (result.exitCode == kSystemProxyCommandFailureExitCode) {
    return const SystemProxyReadResult.unsupported();
  }
  if (result.exitCode != 0) {
    return const SystemProxyReadResult.unconfigured();
  }
  return parseWindowsSystemProxyOutput(result.stdout);
}

/// 按 [SystemProxyReader] 契约封装 Windows 读取器，供装配根按平台注入。
class WindowsSystemProxyReader implements SystemProxyReader {
  const WindowsSystemProxyReader({this.runner = runSystemProxyCommand});

  /// 外部命令执行器；默认执行真实 `reg query`。
  final SystemProxyCommandRunner runner;

  @override
  Future<SystemProxyReadResult> read() =>
      readWindowsSystemProxy(runner: runner);
}

/// 解析 `reg query` 的标准输出为系统代理读取结果。
///
/// `reg query` 每个值占一行：`<名称>    <类型>    <数据>`。识别的键：
/// - `ProxyEnable`（REG_DWORD）：仅值为 `0x1` 视手动代理开启；
/// - `ProxyServer`（REG_SZ）：`host:port` 或
///   `http=host:port;https=host:port;socks=...` 分协议写法；
/// - `ProxyOverride`（REG_SZ）：分号分隔的例外列表；
/// - `AutoConfigURL`（REG_SZ / REG_EXPAND_SZ）：PAC 地址。
///
/// 取值规则：
/// - `ProxyEnable` 缺失、为 0、非 `REG_DWORD` 或非 1 时，即使存在 `ProxyServer`
///   也不启用手动代理；
/// - 分协议写法优先 `https=`，无则 `http=`（`socks=` 等其它协议不走
///   [SystemProxyInfo.directiveForHost] 的 `PROXY` 指令，忽略）；主机非法、
///   端口不在 1..65535 或条目无法解析时视为无该协议代理；
/// - `ProxyServer` 容忍 `http://`/`https://` 等协议前缀与尾随斜杠；
///   `https=`/`http=` 条目缺端口时分别按 443/80，简单形 `host:port` 缺端口按 80；
/// - 手动代理有效时优先使用手动代理，`pacUrl` 置空（与 macOS 手动优先一致），
///   避免 [SystemProxyInfo.hasPac] 把可用手动代理降级为 `DIRECT`；
/// - 无有效手动代理时，`AutoConfigURL` 非空即原样携带为 `pacUrl`（PAC-only），
///   [SystemProxyInfo.hasPac] 为真时 [SystemProxyInfo.directiveForHost] 返回
///   `DIRECT`，由调用方记录 PAC 不支持诊断；
/// - 既无有效手动代理又无 PAC → `unconfigured`。
///
/// 容错：CRLF/CR、缩进与前后空白、键名大小写均容忍；逐行用 RegExp 匹配，
/// 不依赖固定列宽或行号。无法识别为注册表值行的内容（键路径行、错误信息）跳过。
SystemProxyReadResult parseWindowsSystemProxyOutput(String output) {
  final values = _parseRegistryValues(output);

  final enableValue = values['proxyenable'];
  final proxyEnabled =
      enableValue != null &&
      enableValue.type == 'REG_DWORD' &&
      _parseDword(enableValue.data) == 1;

  final pacUrl = _parseStringValue(values['autoconfigurl']);

  _HostPort? manual;
  if (proxyEnabled) {
    manual = _parseProxyServer(_parseStringValue(values['proxyserver']));
  }

  if (manual == null && pacUrl == null) {
    return const SystemProxyReadResult.unconfigured();
  }

  final exclusions = _parseProxyOverride(
    _parseStringValue(values['proxyoverride']),
  );

  return SystemProxyReadResult.configured(
    SystemProxyInfo(
      host: manual?.host ?? '',
      port: manual?.port ?? 0,
      exclusionList: exclusions,
      // 手动代理优先：手动代理有效时不携带 pacUrl（与 macOS 一致），避免
      // [SystemProxyInfo.hasPac] 把可用手动代理降级为 DIRECT。
      pacUrl: manual != null ? null : pacUrl,
    ),
  );
}

/// 注册表值的一行：类型（大写，如 `REG_DWORD`）与数据文本（已去首尾空白）。
class _RegistryValue {
  const _RegistryValue({required this.type, required this.data});

  /// 值类型，归一化为大写。
  final String type;

  /// 值数据；空数据（如空的 `REG_SZ`）为空字符串。
  final String data;
}

/// 单行注册表值：`名称  空白  类型[  空白  数据]`。
///
/// 名称以惰性匹配吃到「空白 + `REG_` 类型」之前；数据允许为空。
final RegExp _registryValuePattern = RegExp(
  r'^([^\s].*?)[ \t]+(REG_[A-Za-z_]+)(?:[ \t]+(.*))?$',
);

/// 行分隔符：CRLF / CR / LF 均容忍。
final RegExp _lineBreakPattern = RegExp(r'\r\n|\r|\n');

/// REG_DWORD 数据前缀：`0x1` / `0x00000001`（容忍尾部注释），也接受十进制。
final RegExp _dwordPrefixPattern = RegExp(r'^(?:0[xX]([0-9a-fA-F]+)|([0-9]+))');

/// 协议前缀：`http://`、`https://`、`socks5://` 等。
final RegExp _schemePrefixPattern = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.\-]*://');

/// 方括号包裹的 IPv6 主机端口：`[::1]:8080` 或 `[::1]`。
final RegExp _bracketedHostPortPattern = RegExp(r'^\[([^\]]+)\](?::(\d+))?$');

/// 非方括号主机端口：`host:port`（host 非空、port 为结尾数字）。
final RegExp _hostPortPattern = RegExp(r'^(.+):(\d+)$');

/// 纯冒号组成的 host（裸 IPv6 被误拆成 `host:` + 端口时的特征）。
final RegExp _allColonsPattern = RegExp(r'^:+$');

/// 空白字符。
final RegExp _whitespacePattern = RegExp(r'\s');

/// 逐行扫描 `reg query` 输出，收集 小写键名 → 注册表值。
Map<String, _RegistryValue> _parseRegistryValues(String output) {
  final values = <String, _RegistryValue>{};
  for (final rawLine in output.split(_lineBreakPattern)) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    final match = _registryValuePattern.firstMatch(line);
    if (match == null) continue;
    final name = match.group(1)!.trim().toLowerCase();
    final type = match.group(2)!.toUpperCase();
    final data = (match.group(3) ?? '').trim();
    // 同名值只取首次出现（键内值名唯一；重复多为截断/异常输出）。
    values.putIfAbsent(name, () => _RegistryValue(type: type, data: data));
  }
  return values;
}

/// 取 REG_DWORD 的整数值；无法解析返回 null。
int? _parseDword(String raw) {
  final match = _dwordPrefixPattern.firstMatch(raw.trim());
  if (match == null) return null;
  final hex = match.group(1);
  if (hex != null) return int.tryParse(hex, radix: 16);
  return int.tryParse(match.group(2)!);
}

/// 取字符串值的文本；类型非 `REG_SZ`/`REG_EXPAND_SZ` 或为空返回 null。
String? _parseStringValue(_RegistryValue? value) {
  if (value == null) return null;
  if (value.type != 'REG_SZ' && value.type != 'REG_EXPAND_SZ') return null;
  final text = value.data.trim();
  return text.isEmpty ? null : text;
}

/// 主机端口解析结果。
class _HostPort {
  const _HostPort({required this.host, required this.port});

  final String host;
  final int port;
}

/// 解析 `ProxyServer` 值中的主机与端口；无法得到可用 HTTP 代理时返回 null。
///
/// 支持两种写法：
/// - 简单形 `host:port`（容忍 `http://` 前缀）；缺端口按 80；
/// - 分协议形 `http=host:port;https=host:port;socks=host:port`：优先 `https=`，
///   无则 `http=`；条目值同样容忍协议前缀，缺端口时 `https=` 按 443、`http=` 按 80。
///   `socks=` 等其它协议不走 [SystemProxyInfo.directiveForHost] 的 `PROXY` 指令，
///   忽略。
_HostPort? _parseProxyServer(String? raw) {
  final text = raw?.trim() ?? '';
  if (text.isEmpty) return null;
  if (!text.contains('=')) {
    return _parseHostPort(text, defaultPort: 80);
  }
  final entries = <String, String>{};
  for (final part in text.split(';')) {
    final entry = part.trim();
    if (entry.isEmpty) continue;
    final separator = entry.indexOf('=');
    if (separator <= 0) continue;
    final protocol = entry.substring(0, separator).trim().toLowerCase();
    final value = entry.substring(separator + 1).trim();
    if (protocol.isEmpty || value.isEmpty) continue;
    entries.putIfAbsent(protocol, () => value);
  }
  for (final protocol in const <String>['https', 'http']) {
    final value = entries[protocol];
    if (value == null) continue;
    final parsed = _parseHostPort(
      value,
      defaultPort: protocol == 'https' ? 443 : 80,
    );
    if (parsed != null) return parsed;
  }
  return null;
}

/// 解析 `host:port`；无可解析主机或端口越界返回 null。
///
/// 容忍协议前缀（`http://` 等）与路径（尾随 `/` 后忽略）。
_HostPort? _parseHostPort(String raw, {required int defaultPort}) {
  var text = raw.trim();
  if (text.isEmpty) return null;
  text = text.replaceFirst(_schemePrefixPattern, '');
  // 协议相对写法残留的 `//`（如 `http=//host:port`）。
  if (text.startsWith('//')) text = text.substring(2);
  // 去掉路径/查询等尾随部分（如 `http://host:port/`）。
  final slash = text.indexOf('/');
  if (slash >= 0) text = text.substring(0, slash);
  text = text.trim();
  if (text.isEmpty) return null;

  // 方括号 IPv6：`[::1]:8080` 或 `[::1]`。
  final bracketed = _bracketedHostPortPattern.firstMatch(text);
  if (bracketed != null) {
    final host = bracketed.group(1)!.trim();
    final portText = bracketed.group(2);
    final port = portText == null ? defaultPort : int.tryParse(portText);
    if (host.isEmpty || !_isValidPort(port)) return null;
    return _HostPort(host: host, port: port!);
  }

  final hostPort = _hostPortPattern.firstMatch(text);
  if (hostPort != null) {
    final host = hostPort.group(1)!.trim();
    final port = int.tryParse(hostPort.group(2)!);
    // 裸 IPv6（如 `::1`）会被误拆成 `:` + 端口：host 全为冒号时按无端口处理。
    if (!_allColonsPattern.hasMatch(host)) {
      if (host.isEmpty ||
          _whitespacePattern.hasMatch(host) ||
          !_isValidPort(port)) {
        return null;
      }
      return _HostPort(host: host, port: port!);
    }
  }

  // 无端口：使用协议默认端口。只含一个冒号且无端口的残留（如 `host:`）判非法。
  if (_whitespacePattern.hasMatch(text) || !_isValidPort(defaultPort)) {
    return null;
  }
  if (text.contains(':') && ':'.allMatches(text).length < 2) return null;
  return _HostPort(host: text, port: defaultPort);
}

/// 端口是否在有效范围 1..65535。
bool _isValidPort(int? port) => port != null && port > 0 && port <= 65535;

/// 解析 `ProxyOverride`（分号分隔）为 [SystemProxyInfo.exclusionList]。
///
/// - 普通条目（`*.example.com`、`localhost`、IP 等）去空白后原样保留，命中判断
///   由 [SystemProxyInfo.matchesExclusion] 统一完成（大小写不敏感、精确/域名后缀/
///   `*.example.com`/`.example.com`、IP 只精确），与
///   [SystemProxyInfo.directiveForHost] 的排除列表匹配规则完全一致；
/// - Windows 的 `<local>` 表示「不含点的本地主机名不走代理」。现有
///   [SystemProxyInfo] 排除规则只支持精确主机名与域名后缀（见
///   `system_proxy_types.dart` 的 `matchesExclusion`），无法无损表达「任意无点
///   主机名」；为不改变 [SystemProxyInfo] 自身语义，这里保守映射为最常见的本地
///   主机 `localhost`（用户显式列出的其它无点主机名仍原样保留）；
/// - 空条目跳过，大小写不敏感去重，保持原顺序。
List<String> _parseProxyOverride(String? raw) {
  if (raw == null || raw.trim().isEmpty) return const <String>[];
  final result = <String>[];
  final seen = <String>{};
  void add(String value) {
    final item = value.trim();
    if (item.isEmpty) return;
    if (seen.add(item.toLowerCase())) result.add(item);
  }

  for (final part in raw.split(';')) {
    final item = part.trim();
    if (item.isEmpty) continue;
    if (item.toLowerCase() == '<local>') {
      add('localhost');
      continue;
    }
    add(item);
  }
  return List<String>.unmodifiable(result);
}
