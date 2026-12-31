import 'dart:io';

/// Android 内嵌 Web 宿主使用的官方 profile 名（与 `DshWebHost.webProfile`
/// 一致）。
const String androidWebProfile = 'web';

/// Web 宿主允许绑定的唯一固定回环地址。
///
/// 启动器只接受 `--host 127.0.0.1` 这一个值，拒绝任何远端监听地址。
const String androidWebLoopbackHost = '127.0.0.1';

/// Android 专用 Web 兼容 patch 文件名（位于 `layout.patchesDirectory` 下）。
const String androidWebCompatPatchFileName = 'android-web-compat.patch.yml';

/// Android 上 `web` profile 中**已确证**不可用的行 id。
///
/// 与 `androidSdkDisabledEntryIds` 相互独立：`web` profile 的 bundle
/// （`dsh-base` + `dsh-web-app`）与 `sdk-minimal` 的行集合不同，不能机械复用
/// 旧 SDK 禁用表。行名核对官方 0.3.0-rc.3 的 base/web-app bundle patch；
/// 这些是宿主组合覆盖，不改 agent preset 的 realm，也不重复挂 tool-cordis。
/// 468 包未提供 subprocess-local / node-addon-system；shell、原生 sandbox、
/// PTY 和依赖它们的工作流、Git 变更卡片不能启动。保留 JSONL（锁由
/// android_node_compat.dart 适配）、workspace、认证、网页、MCP 与审批。
/// 不替换 sandbox，不放宽 sandbox-policy / permission；缺服务仍然失败关闭。
const List<String> androidWebDisabledEntryIds = <String>[
  'subprocess',
  'sandbox',
  'bash-sandbox',
  'pwsh-sandbox',
  'cli-account',
  'tool-bash',
  'tool-pwsh',
  'terminal-controller',
  'ui-sidebar-terminal',
  'ui-settings-shell',
  'ptc-runtime',
  'workflow-ptc',
  'tool-workflow',
  'tool-registry-ptc',
  'ui-workflow-run',
  'workspace-changes',
  'ui-deliverables',
  'open-in-app',
  'ui-open-in-app',
  'office-kit',
  'skill-office',
  'workspace-dependencies',
  'ui-sidebar-browser',
  'ui-directory-picker-native',
  'ui-cua',
  'cua-runtime',
  // 这些预设含 shell / PTY / 本地文件工具；只禁用注册，不改官方文件。
  'preset-standard',
  'preset-cordis',
  'preset-ptc',
  'preset-minimal',
  // 官方 chat 只放行 web_search/web_fetch，不能承载阅读器 MCP。
  'preset-chat',
];

/// 独立于官方预设的 Android 阅读器默认选择。
const String androidWebAgentPreset = 'android-reader';

/// native registry 的 allow 是精确名称集合，不支持 `mcp__legado__*`。
/// 与 McpTools._buildTools 及 buildLegadoMcpPatch 默认 serverName 对齐；
/// 不省略 allow（省略会放行其它宿主工具），不注册通用文件写入工具。
const List<String> androidWebAllowedToolNames = <String>[
  'web_search',
  'web_fetch',
  'mcp__legado__save_source',
  'mcp__legado__debug_source',
  'mcp__legado__list_sources',
  'mcp__legado__get_source',
  'mcp__legado__delete_sources',
  'mcp__legado__get_http_logs',
  'mcp__legado__get_http_log',
  'mcp__legado__set_http_log_recording',
  'mcp__legado__get_cookies',
  'mcp__legado__set_cookie',
  'mcp__legado__clear_cookies',
  'mcp__legado__eval_js',
  'mcp__legado__check_source',
  'mcp__legado__list_drafts',
  'mcp__legado__get_draft',
];

/// 按官方 patch 语法生成本地 Android Web 兼容 patch 文本。
///
/// 顶层是 YAML 列表：禁用已有条目使用 `- id: <行 id>` 加 `disabled: true`；
/// 新预设通过 `- insert:` 注册，只有 compaction 服务使用预设内部 isolate。
/// MCP 客户端仍由带 token 的独立 legado patch 在宿主挂载，不重复挂载。
String buildAndroidWebCompatPatch() {
  final buffer = StringBuffer()
    ..writeln('# Android 专用 web profile 兼容补丁（由 Dart 本地生成）。')
    ..writeln('# 禁用不可用条目并选择阅读器工具白名单；不授予文件或 shell 权限。');
  for (final id in androidWebDisabledEntryIds) {
    buffer
      ..writeln('- id: $id')
      ..writeln('  disabled: true');
  }
  buffer
    ..writeln('- id: agent-preset-registry')
    ..writeln('  config:')
    ..writeln('    default: $androidWebAgentPreset')
    ..writeln('- insert:')
    ..writeln('    - id: preset-$androidWebAgentPreset')
    ..writeln("      name: '@deepseek-ai/dsh-agent-preset'")
    ..writeln('      config:')
    ..writeln('        id: $androidWebAgentPreset')
    ..writeln('        name: Android 阅读器')
    ..writeln('        description: 网页检索与阅读器内置 MCP；无本地命令或文件写入工具。')
    ..writeln('        order: 0')
    ..writeln('        plugins:')
    ..writeln('          - id: persona')
    ..writeln("            name: '@deepseek-ai/dsh-persona'")
    ..writeln('            config:')
    ..writeln('              prefix: 你是阅读器助手，可使用网页与阅读器工具；书源草案须由用户在本机确认保存。')
    ..writeln('              complete: true')
    ..writeln('              includeRuntimeContext: false')
    ..writeln('          - id: optional-working-directory-context')
    ..writeln("            name: '@deepseek-ai/dsh-working-directory-context'")
    ..writeln('            config:')
    ..writeln('              required: false')
    ..writeln('          - id: latest-reminder')
    ..writeln("            name: '@deepseek-ai/dsh-latest-reminder'")
    ..writeln('          - id: tool-registry-native')
    ..writeln("            name: '@deepseek-ai/dsh-tool-registry-native'")
    ..writeln('            config:')
    ..writeln('              allow:');
  for (final name in androidWebAllowedToolNames) {
    buffer.writeln('                - $name');
  }
  buffer
    ..writeln('          - id: tool-web')
    ..writeln("            name: '@deepseek-ai/dsh-tool-web'")
    ..writeln('            config:')
    ..writeln('              fetch: true')
    ..writeln('              searchTimeoutMs: 60000')
    ..writeln('          - id: compaction')
    ..writeln('            name: cordis:group')
    ..writeln('            group: true')
    ..writeln('            isolate:')
    ..writeln('              compaction: true')
    ..writeln('            config:')
    ..writeln('              - id: compaction-basic')
    ..writeln("                name: '@deepseek-ai/dsh-compaction-basic'")
    ..writeln('              - id: command-compact')
    ..writeln("                name: '@deepseek-ai/dsh-command-compact'");
  return buffer.toString();
}

/// 把 [buildAndroidWebCompatPatch] 原子写入
/// `<patchesDirectory>/android-web-compat.patch.yml`。
///
/// 先写 `<目标>.<pid>.tmp` 再 rename；目标已存在导致 rename 失败（Windows）
/// 时先删除目标再重试。返回落盘文件。
Future<File> writeAndroidWebCompatPatch({
  required String patchesDirectory,
}) async {
  final directory = Directory(patchesDirectory);
  if (!await directory.exists()) {
    await directory.create(recursive: true);
  }
  var base = patchesDirectory.replaceAll('\\', '/');
  while (base.length > 1 && base.endsWith('/')) {
    base = base.substring(0, base.length - 1);
  }
  final target = File('$base/$androidWebCompatPatchFileName');
  final temporary = File('$base/$androidWebCompatPatchFileName.$pid.tmp');
  await temporary.writeAsString(buildAndroidWebCompatPatch(), flush: true);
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
