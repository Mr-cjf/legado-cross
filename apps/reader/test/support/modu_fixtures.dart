import 'dart:io';

/// 仅测试使用的 Modu UI 交接稿夹具定位器。
///
/// 按仓库相对结构 `docs/design/modu-ui-handoff/fixtures/<fileName>` 定位夹具：
/// 从当前目录逐层向上查找，支持在仓库根、`apps/reader` 或更深的测试目录运行。
/// 最多向上查找 12 层，不做全盘或大范围搜索。
File moduFixtureFile(String fileName) {
  const maxUpwardLevels = 12;
  var directory = Directory.current.absolute;
  for (var level = 0; level < maxUpwardLevels; level++) {
    final candidate = File(
      [
        directory.path,
        'docs',
        'design',
        'modu-ui-handoff',
        'fixtures',
        fileName,
      ].join(Platform.pathSeparator),
    );
    if (candidate.existsSync()) return candidate;
    final parent = directory.parent;
    if (parent.path == directory.path) break;
    directory = parent;
  }
  throw StateError(
    '找不到 Modu UI 交接稿夹具 "$fileName"：'
    '已从 ${Directory.current.path} 向上查找 $maxUpwardLevels 层，'
    '请从仓库根或 apps/reader 目录运行测试。',
  );
}
