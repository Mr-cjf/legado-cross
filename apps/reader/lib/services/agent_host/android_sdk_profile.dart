import 'dart:io';

/// Android 使用的官方精简 profile 名。
const String androidSdkProfile = 'sdk-minimal';

/// Android 专用兼容 patch 文件名（位于 `layout.patchesDirectory` 下）。
const String androidSdkCompatPatchFileName = 'android-sdk-compat.patch.yml';

/// 官方 `sdk-minimal`（0.3.0-rc.3/rc.4 行 id 一致）中在 Android 上必须禁用的行 id。
///
/// 这些条目要么依赖 Android 不可用的原生能力（`sessions` 的 flock、
/// `session-checkpoint-policy`、`sandbox`、`pty`/终端/持久 shell），要么会
/// 暴露本地文件/命令能力（`tool-fs`、`subprocess`、`attachment-local`），
/// 要么会把工作目录上下文/会话/包信息暴露或上传
/// （`working-directory-context`、`session-log-deepseek`、
/// `plugin-package-inventory-deepseek`）。
///
/// 只禁用条目，不修改任何配置，也不授予新权限。
const List<String> androidSdkDisabledEntryIds = <String>[
  'sessions',
  'session-checkpoint-policy',
  'pty',
  'terminal-bash',
  'terminal-pwsh',
  'persistent-bash',
  'persistent-pwsh',
  'tool-fs',
  'sandbox',
  'sandbox-policy',
  'subprocess',
  'jobs',
  'attachment-local',
  'session-log-deepseek',
  'plugin-package-inventory-deepseek',
  'working-directory-context',
];

// 注意：官方 rc.3/rc.4 的 sdk-minimal 没有 `tool-working-directory` 行；
// `working-directory` 只提供工作目录/会话投影服务且不注册工具，保留给 SDK
// 工作目录接口；`working-directory-context` 负责向模型注入目录上下文，已禁用。

/// 按官方 patch 语法生成本地 Android 兼容 patch 文本。
///
/// 官方 patch 的顶层是列表：禁用已有条目使用 `- id: <行 id>` 加
/// `disabled: true`；`- insert:` 只用于新增条目，不存在 `- set:` 语法。
String buildAndroidSdkCompatPatch() {
  final buffer = StringBuffer()
    ..writeln('# Android 专用 sdk-minimal 兼容补丁（由 Dart 本地生成）。')
    ..writeln('# 仅禁用不可用/危险条目，不修改配置、不授予权限。');
  for (final id in androidSdkDisabledEntryIds) {
    buffer
      ..writeln('- id: $id')
      ..writeln('  disabled: true');
  }
  return buffer.toString();
}

/// 把 [buildAndroidSdkCompatPatch] 原子写入
/// `<patchesDirectory>/android-sdk-compat.patch.yml`。
///
/// 先写 `<目标>.<pid>.tmp` 再 rename；目标已存在导致 rename 失败（Windows）
/// 时先删除目标再重试。返回落盘文件。
Future<File> writeAndroidSdkCompatPatch({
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
  final target = File('$base/$androidSdkCompatPatchFileName');
  final temporary = File('$base/$androidSdkCompatPatchFileName.$pid.tmp');
  await temporary.writeAsString(buildAndroidSdkCompatPatch(), flush: true);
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
