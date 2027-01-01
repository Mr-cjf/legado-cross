/// macOS 系统代理读取：调用 `scutil --proxy` 并解析其文本输出。
///
/// 采用纯 Dart 进程调用 + fixture 可测的文本解析（不新增原生通道）：
/// - 命令启动失败/超时（退出码为 [kSystemProxyCommandFailureExitCode]）→ `unsupported`；
/// - 其它非 0 退出码或输出无法识别 → `unconfigured`（调用方直连降级）；
/// - 只解析顶层代理配置，`__SCOPED__` 等嵌套字典整体跳过。
library;

import 'system_proxy_reader.dart';
import 'system_proxy_types.dart';

/// 读取 macOS 系统代理所用的可执行文件名。
const String kMacosSystemProxyExecutable = 'scutil';

/// 读取 macOS 系统代理所用的命令参数（`scutil --proxy`）。
const List<String> kMacosSystemProxyArguments = <String>['--proxy'];

/// 调用 `scutil --proxy` 并解析 macOS 系统代理配置。
///
/// [runner] 默认 [runSystemProxyCommand]，测试可注入假实现，不启动真实进程。
/// 命令启动失败/超时（退出码为 [kSystemProxyCommandFailureExitCode]）时返回
/// `unsupported`；其它非 0 退出码、runner 抛出异常或输出中没有启用的代理配置时，
/// 返回 `unconfigured`，不向调用方抛出。
Future<SystemProxyReadResult> readMacosSystemProxy({
  SystemProxyCommandRunner runner = runSystemProxyCommand,
}) async {
  final SystemProxyCommandResult result;
  try {
    result = await runner(
      kMacosSystemProxyExecutable,
      kMacosSystemProxyArguments,
    );
  } catch (_) {
    return const SystemProxyReadResult.unconfigured();
  }
  if (result.exitCode == kSystemProxyCommandFailureExitCode) {
    // 启动失败/超时：命令本身没跑起来，无法判断系统代理是否配置。
    return const SystemProxyReadResult.unsupported();
  }
  if (result.exitCode != 0) {
    return const SystemProxyReadResult.unconfigured();
  }
  return parseMacosSystemProxyOutput(result.stdout);
}

/// 按 [SystemProxyReader] 契约封装 macOS 读取器，供装配根按平台注入。
class MacosSystemProxyReader implements SystemProxyReader {
  const MacosSystemProxyReader({this.runner = runSystemProxyCommand});

  /// 外部命令执行器；默认执行真实 `scutil --proxy`。
  final SystemProxyCommandRunner runner;

  @override
  Future<SystemProxyReadResult> read() => readMacosSystemProxy(runner: runner);
}

/// 解析 `scutil --proxy` 的标准输出为系统代理读取结果。
///
/// 识别的键：
/// - 手动代理：`HTTPEnable`/`HTTPProxy`/`HTTPPort`、
///   `HTTPSEnable`/`HTTPSProxy`/`HTTPSPort`；
/// - PAC：`ProxyAutoConfigEnable`/`ProxyAutoConfigURLString`；
/// - 例外：`ExceptionsList`（`<array> { 0 : *.local ... }` 块状或内联形式）。
///
/// 取值规则：
/// - 只有 `*Enable = 1` 才视为启用；
/// - 手动代理优先 `HTTPS`（主机非空且端口在 1..65535 才有效），无效或未启用则看
///   `HTTP`；二者都无效时才看 PAC；
/// - PAC 启用且 URL 非空 → `configured`，仅带 `pacUrl`
///   （[SystemProxyInfo.directiveForHost] 会因 `hasPac` 降级为 `DIRECT`）；
/// - 手动代理有效时即使 PAC 也启用，也只返回手动代理（不填 `pacUrl`），避免
///   `hasPac` 把已启用的手动代理误降级为直连；
/// - 其余情况（全部未启用、空输出、无法解析）→ `unconfigured`。
///
/// `ExceptionsList` 条目原样写入 [SystemProxyInfo.exclusionList]，不做格式改写：
/// 主机命中判断交由 `SystemProxyInfo.matchesExclusion` 统一完成（大小写不敏感，
/// 精确/域名后缀/`*.example.com`/`.example.com`/IP 字面量，与
/// `SystemProxyInfo.directiveForHost` 的匹配规则完全一致）。因此 macOS 常见的
/// CIDR 写法（如 `169.254/16`）在该规则下只会被当作普通模式而不命中任何主机，
/// 与现有排除列表语义保持一致，不在此处另设匹配逻辑。
///
/// 容错：CRLF/CR、缩进与多余空白、键名大小写均容忍，不依赖固定行号。
SystemProxyReadResult parseMacosSystemProxyOutput(String output) {
  final parsed = _parseScutilOutput(output);
  final values = parsed.values;

  final httpsEnabled = _isEnabled(values['httpsenable']);
  final httpsHost = values['httpsproxy'] ?? '';
  final httpsPort = _parsePort(values['httpsport']);

  final httpEnabled = _isEnabled(values['httpenable']);
  final httpHost = values['httpproxy'] ?? '';
  final httpPort = _parsePort(values['httpport']);

  final pacEnabled = _isEnabled(values['proxyautoconfigenable']);
  final pacUrl = values['proxyautoconfigurlstring'] ?? '';

  String? host;
  var port = 0;
  if (httpsEnabled && httpsHost.isNotEmpty && httpsPort > 0) {
    host = httpsHost;
    port = httpsPort;
  } else if (httpEnabled && httpHost.isNotEmpty && httpPort > 0) {
    host = httpHost;
    port = httpPort;
  }

  if (host != null && port > 0) {
    return SystemProxyReadResult.configured(
      SystemProxyInfo(host: host, port: port, exclusionList: parsed.exceptions),
    );
  }
  if (pacEnabled && pacUrl.isNotEmpty) {
    return SystemProxyReadResult.configured(
      SystemProxyInfo(
        host: '',
        port: 0,
        exclusionList: parsed.exceptions,
        pacUrl: pacUrl,
      ),
    );
  }
  return const SystemProxyReadResult.unconfigured();
}

/// `scutil --proxy` 输出中可提取的顶层标量键值与例外列表。
class _ScutilProxyOutput {
  const _ScutilProxyOutput({required this.values, required this.exceptions});

  /// 小写键名 → 去空白后的标量值。
  final Map<String, String> values;

  /// `ExceptionsList` 条目（已去空白/引号，保持原顺序）。
  final List<String> exceptions;
}

/// 一行 `Key : Value`（容忍任意缩进；数字索引行如 `0 : *.local` 不匹配键）。
final RegExp _entryPattern = RegExp(r'^([A-Za-z_][A-Za-z0-9_.-]*)\s*:\s*(.*)$');

/// 数组块中的条目（`0 : *.local`，容忍内联逗号分隔）。
final RegExp _arrayEntryPattern = RegExp(r'(\d+)\s*:\s*([^,}\n]+)');

/// 逐行扫描 `scutil --proxy` 输出，收集顶层标量与 `ExceptionsList` 条目。
_ScutilProxyOutput _parseScutilOutput(String output) {
  final lines = output
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .split('\n');
  final values = <String, String>{};
  final exceptions = <String>[];
  var index = 0;
  while (index < lines.length) {
    final line = lines[index].trim();
    index++;
    if (line.isEmpty) continue;
    final match = _entryPattern.firstMatch(line);
    if (match == null) {
      // `<dictionary> {` / `}` 等结构行：跳过，其内部顶层键仍会被后续行匹配到。
      continue;
    }
    final key = match.group(1)!.toLowerCase();
    final rawValue = match.group(2)!.trim();
    final block = _collectBlock(rawValue, lines, index);
    if (block != null) {
      index = block.nextLine;
      if (key == 'exceptionslist') {
        exceptions.addAll(_extractArrayEntries(block.body));
      }
      // 其它块（如 `__SCOPED__ : <dictionary> { ... }`）整体跳过，不覆盖顶层配置。
      continue;
    }
    if (key == 'exceptionslist') {
      exceptions.addAll(_extractArrayEntries(rawValue));
      continue;
    }
    final value = _unquote(rawValue);
    if (value.isEmpty) continue;
    values[key] = value;
  }
  return _ScutilProxyOutput(
    values: values,
    exceptions: List<String>.unmodifiable(exceptions),
  );
}

/// 块状值（`<array> {` / `<dictionary> {`）的内容与下一行位置。
class _ScutilBlock {
  const _ScutilBlock({required this.body, required this.nextLine});

  /// 去掉最外层大括号后的块文本。
  final String body;

  /// 块结束后的下一行下标。
  final int nextLine;
}

/// 若 [rawValue] 以 `<array> {` / `<dictionary> {` 开头，则收集到匹配的 `}` 为止。
///
/// 非块状值（不含 `{`，或前缀不是 `<array` / `<dictionary`）返回 null。
_ScutilBlock? _collectBlock(String rawValue, List<String> lines, int nextLine) {
  final open = rawValue.indexOf('{');
  if (open < 0) return null;
  final marker = rawValue.substring(0, open).trim().toLowerCase();
  if (marker.isNotEmpty &&
      !marker.startsWith('<array') &&
      !marker.startsWith('<dictionary')) {
    return null;
  }
  return _collectBlockFromMarker(rawValue, open, lines, nextLine);
}

/// 从已定位的 `{` 位置开始扫描块体，按大括号深度配对（容忍未闭合的截断输出）。
_ScutilBlock _collectBlockFromMarker(
  String rawValue,
  int open,
  List<String> lines,
  int nextLine,
) {
  final body = StringBuffer();
  var depth = 1;
  var consumed = false;
  var lineIndex = nextLine;
  var pending = rawValue.substring(open + 1);
  while (!consumed) {
    for (var i = 0; i < pending.length; i++) {
      final char = pending[i];
      if (char == '{') {
        depth++;
        body.write(char);
      } else if (char == '}') {
        depth--;
        if (depth == 0) {
          consumed = true;
          break;
        }
        body.write(char);
      } else {
        body.write(char);
      }
    }
    if (consumed || lineIndex >= lines.length) break;
    body.write('\n');
    pending = lines[lineIndex];
    lineIndex++;
  }
  return _ScutilBlock(body: body.toString(), nextLine: lineIndex);
}

/// 从数组块/内联数组文本中提取条目值。
List<String> _extractArrayEntries(String body) {
  final entries = <String>[];
  for (final match in _arrayEntryPattern.allMatches(body)) {
    final value = _unquote(match.group(2)!);
    if (value.isNotEmpty) entries.add(value);
  }
  return entries;
}

/// 去掉成对的首尾引号与空白。
String _unquote(String value) {
  var text = value.trim();
  if (text.length >= 2 &&
      ((text.startsWith('"') && text.endsWith('"')) ||
          (text.startsWith("'") && text.endsWith("'")))) {
    text = text.substring(1, text.length - 1).trim();
  }
  return text;
}

/// `scutil` 的开关值是否为 1（仅 `1` 视为启用）。
bool _isEnabled(String? value) {
  final text = value?.trim();
  if (text == null || text.isEmpty) return false;
  return int.tryParse(text) == 1;
}

/// 解析端口；非法或越界返回 0（后续按无效处理）。
int _parsePort(String? value) {
  final text = value?.trim();
  if (text == null || text.isEmpty) return 0;
  final port = int.tryParse(text);
  if (port == null || port <= 0 || port > 65535) return 0;
  return port;
}
