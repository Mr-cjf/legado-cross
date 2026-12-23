import 'dart:io';

import 'agent_host_errors.dart';

/// dsh MCP patch 条目 id（与 `scripts/dsh/legado.patch.example.yml` 一致）。
const String legadoMcpPatchEntryId = 'mcp-legado';

/// patch 文件名（[AgentHostLayout.defaultPatchFile] 的文件部分）。
const String legadoMcpPatchFileName = 'legado-mcp.patch.yml';

/// 生成 legado MCP patch YAML 文本。
///
/// 结构对齐 `scripts/dsh/legado.patch.example.yml` 的 `- insert:` 列表项：
/// 字符串值一律单引号标量，内部 `'` 转义为 `''`（避免 token/URL 中的特殊
/// 字符破坏 YAML）。
///
/// 空 `mcpEndpoint`/`mcpToken`/`serverName` 抛 [AgentHostException]
/// （`invalidArgument`）。
String buildLegadoMcpPatch({
  required String mcpEndpoint,
  required String mcpToken,
  String serverName = 'legado',
  int toolCallTimeoutMs = 180000,
}) {
  final endpoint = mcpEndpoint.trim();
  if (endpoint.isEmpty) {
    throw AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'mcpEndpoint must not be empty',
    );
  }
  if (serverName.trim().isEmpty) {
    throw AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'serverName must not be empty',
    );
  }
  if (mcpToken.isEmpty) {
    throw AgentHostException(
      AgentHostErrorCode.invalidArgument,
      'mcpToken must not be empty',
    );
  }
  final buffer = StringBuffer()
    ..writeln('- insert:')
    ..writeln('    - id: $legadoMcpPatchEntryId')
    ..writeln("      name: ${_yamlSingleQuoted('@deepseek-ai/dsh-mcp-client')}")
    ..writeln('      config:')
    ..writeln('        serverName: ${_yamlSingleQuoted(serverName)}')
    ..writeln("        transport: ${_yamlSingleQuoted('streamable-http')}")
    ..writeln('        url: ${_yamlSingleQuoted(endpoint)}')
    ..writeln('        headers:')
    ..writeln('          X-Legado-Token: ${_yamlSingleQuoted(mcpToken)}')
    ..writeln('        failOnStartupError: false')
    ..write('        toolCallTimeoutMs: $toolCallTimeoutMs');
  return buffer.toString();
}

String _yamlSingleQuoted(String value) => "'${value.replaceAll("'", "''")}'";

/// 把 [content] 原子写入 `<patchesDirectory>/legado-mcp.patch.yml`。
///
/// 目录不存在时递归创建；先写 `<目标>.<pid>.tmp` 再 rename 覆盖目标；目标
/// 已存在导致 rename 失败（Windows）时先删除目标再重试。返回落盘文件。
Future<File> writeLegadoMcpPatchFile({
  required String patchesDirectory,
  required String content,
}) async {
  final directory = Directory(patchesDirectory);
  if (!await directory.exists()) {
    await directory.create(recursive: true);
  }
  var base = patchesDirectory.replaceAll('\\', '/');
  while (base.length > 1 && base.endsWith('/')) {
    base = base.substring(0, base.length - 1);
  }
  final target = File('$base/$legadoMcpPatchFileName');
  final temporary = File('$base/$legadoMcpPatchFileName.$pid.tmp');
  await temporary.writeAsString(content, flush: true);
  try {
    return await temporary.rename(target.path);
  } on FileSystemException {
    try {
      await target.delete();
    } catch (_) {
      // 目标不存在或无法删除：继续尝试 rename，让真实错误向上抛。
    }
    return await temporary.rename(target.path);
  }
}
