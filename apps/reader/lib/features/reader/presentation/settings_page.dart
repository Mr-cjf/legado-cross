/// 墨读统一设置页骨架：六组目录、来源参数、返回规则、三档外壳与状态保持。
///
/// 本文件只提供骨架，不接真实业务面板（S8 组装时通过 [SettingsPage.groupContent]
/// 注入各分组内容）。设计依据见
/// `docs/design/modu-ui-handoff/settings-module/README.md`。
///
/// 骨架包含：
/// - 八组目录：[SettingsGroupId]（外观与阅读 / 导航 / Agent 与运行时 /
///   应用更新 / 后台保活 / 阅读下载与缓存 / 书源与数据 / 关于），`id` 即深链与来源参数
///   （`#profile/<id>`）；
/// - 来源参数：[SettingsRequest]（group id、入口来源、滚动位置、触发控件）；
/// - 返回规则：[settingsBackAction] —— 普通详情先退目录，快捷入口直接回来源，
///   外部无来源回设置目录；
/// - 三档外壳：[settingsShellFor] —— 手机 `<600` 全屏（安全区）、平板
///   `600–1199` 居中面板（最大宽 640、高 86%）、桌面 `≥1200` 宽 420 的侧滑面板
///   （按 [SidebarHand] 左右镜像）；
/// - 状态保持：当前选中组保存在 [SettingsPage] 的 State 内，切换分组、跨档重建
///   （同一 State 内布局随宽度切换）与换手都不丢选中组。
///
/// 断点沿用视觉规范 §17.2 的统一口径 600 / 1200（而非 [formFactorFor] 的
/// 600 / 1024；U-16 尚待统一），与 settings-module 交接稿的三档一致。
library;

import 'package:material_ui/material_ui.dart';

import '../data/reader_settings.dart';
import 'reader_theme.dart';

// ---------------------------------------------------------------------------
// 分组目录
// ---------------------------------------------------------------------------

/// 设置分组。`id` 是来源参数（深链 `#profile/<id>`、路由参数与通知载荷）。
///
/// 顺序即目录顺序：外观与阅读、导航、Agent 与运行时、应用更新、后台保活、
/// 阅读下载与缓存、书源与数据、关于。
enum SettingsGroupId {
  appearance('appearance', '外观与阅读', '夜间模式、阅读样式、演示书库'),
  navigation('nav', '导航', '侧边栏位置、悬浮抽屉'),
  agent('agent', 'Agent 与运行时', '接入方式、连接服务、安装与更新'),
  appUpdate('app', '应用更新', '检查应用更新、当前版本、下载与安装'),
  keepAlive('keepalive', '后台保活', '手动开关、通知权限、电池优化'),
  readDownloadCache(
    'downloadcache',
    '阅读下载与缓存',
    '预加载 · 下载范围 · 图片缓存与清理',
  ),
  sources('sources', '书源与数据', '书源管理、书源草案、缓存管理'),
  about('about', '关于', '关于墨读、开源许可');

  const SettingsGroupId(this.id, this.label, this.summary);

  /// 来源参数里的分组 id（`agent`、`app`、`nav` 等）。
  final String id;

  /// 分组标题。
  final String label;

  /// 目录副标题（骨架占位说明；S8 可用 `groupSummary` 注入真实状态）。
  final String summary;

  /// 解析来源参数中的 group id；未知或空值返回 null（落回设置目录）。
  static SettingsGroupId? fromId(String? id) {
    if (id == null) return null;
    final normalized = id.trim().toLowerCase();
    if (normalized.isEmpty) return null;
    for (final group in SettingsGroupId.values) {
      if (group.id == normalized || group.name == normalized) return group;
    }
    return null;
  }
}

// ---------------------------------------------------------------------------
// 来源参数
// ---------------------------------------------------------------------------

/// 设置入口来源。快捷入口（书架 / 助手 / 侧栏）打开分组时返回直接回来源。
enum SettingsEntrySource {
  shelf('书架'),
  assistant('助手'),
  sidebar('侧栏'),
  external('外部'),
  internal('设置目录');

  const SettingsEntrySource(this.label);

  final String label;

  /// 快捷入口：书架、助手、侧栏。外部深链与设置目录内进入不是快捷入口。
  bool get isShortcut =>
      this == SettingsEntrySource.shelf ||
      this == SettingsEntrySource.assistant ||
      this == SettingsEntrySource.sidebar;
}

/// 打开设置时携带的来源参数：深链 group id、入口来源、滚动位置与触发控件。
///
/// 骨架只读取这些参数；保存与恢复由调用方（S8 组装 / 壳层）负责。
@immutable
class SettingsRequest {
  const SettingsRequest({
    this.groupId,
    this.source = SettingsEntrySource.external,
    this.scrollOffset = 0,
    this.triggerLabel,
  });

  /// 来源参数：要直达的分组 id（`#profile/agent` → `'agent'`）；null 表示设置目录。
  final String? groupId;

  /// 来源参数：入口来源，决定返回目的地。
  final SettingsEntrySource source;

  /// 来源参数：上次停留的滚动位置（骨架暂不消费，留给 S8 恢复）。
  final double scrollOffset;

  /// 来源参数：触发设置的控件说明（供读屏与返回提示使用）。
  final String? triggerLabel;

  /// 解析后的分组；未知 id 或空值返回 null（落回设置目录）。
  SettingsGroupId? get group => SettingsGroupId.fromId(groupId);
}

// ---------------------------------------------------------------------------
// 返回规则
// ---------------------------------------------------------------------------

/// 返回动作：普通返回回到设置目录；快捷返回关闭设置、直接回到来源。
enum SettingsBackAction { showDirectory, exit }

/// 返回规则（settings-module 交接稿「外壳、入口与返回」）：
/// - 设置目录上返回 → [SettingsBackAction.exit]；
/// - 快捷入口直达的详情 → [SettingsBackAction.exit]（直接回来源）；
/// - 普通详情（目录内进入）与外部无来源的详情 → [SettingsBackAction.showDirectory]
///   （先退设置目录）。
SettingsBackAction settingsBackAction({
  required SettingsGroupId? selected,
  required SettingsGroupId? shortcutGroup,
}) {
  if (selected == null) return SettingsBackAction.exit;
  if (shortcutGroup != null && selected == shortcutGroup) {
    return SettingsBackAction.exit;
  }
  return SettingsBackAction.showDirectory;
}

// ---------------------------------------------------------------------------
// 三档外壳
// ---------------------------------------------------------------------------

/// 设置页三档外壳。
enum SettingsShell {
  compact,
  medium,
  expanded;

  bool get isCompact => this == SettingsShell.compact;
  bool get isMedium => this == SettingsShell.medium;
  bool get isExpanded => this == SettingsShell.expanded;
}

/// 按窗口实际宽度分档：手机 `<600`、平板 `600–1199`、桌面 `≥1200`。
SettingsShell settingsShellFor(double width) {
  if (width < 600) return SettingsShell.compact;
  if (width < 1200) return SettingsShell.medium;
  return SettingsShell.expanded;
}

/// 手机档内容内边距：20，`W < 360` 时 16。
const double kSettingsPhonePadding = 20;
const double kSettingsPhoneNarrowPadding = 16;

/// 平板档居中面板：最大宽 640、高度 86%。
const double kSettingsMediumMaxWidth = 640;
const double kSettingsMediumHeightFactor = 0.86;

/// 桌面档侧滑面板宽度：420（按手别镜像到左 / 右侧）。
const double kSettingsExpandedWidth = 420;

/// 目录行高：常规 82，手机 80（整行点击，触控 ≥ 44×44）。
const double kSettingsRowHeight = 82;
const double kSettingsPhoneRowHeight = 80;

// ---------------------------------------------------------------------------
// 注入回调
// ---------------------------------------------------------------------------

/// 分组详情内容注入（S8 组装用）。骨架不接真实业务面板。
typedef SettingsGroupContentBuilder = Widget Function(
  BuildContext context,
  SettingsGroupId group,
);

/// 目录行副标题注入（可选）：S8 可替换为真实状态（如书源数量、当前版本）。
typedef SettingsGroupSummaryBuilder = String Function(
  BuildContext context,
  SettingsGroupId group,
);

// ---------------------------------------------------------------------------
// 设置页
// ---------------------------------------------------------------------------

/// 统一设置页骨架。
///
/// 三档外壳由本组件内部按窗口宽度渲染，因此同一 State 内跨档（宽度变化）
/// 与换手不会销毁 State，选中组保持不变。S8 组装可直接把本组件挂进壳层，
/// 或用 [openSettingsPage] 以全屏路由打开。
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    this.request = const SettingsRequest(),
    this.hand = SidebarHand.left,
    this.groupContent,
    this.groupSummary,
    this.onSelectedGroupChanged,
    this.onClose,
  });

  /// 来源参数：group id 与入口来源。默认打开设置目录、无来源。
  final SettingsRequest request;

  /// 手别偏好：决定桌面档侧滑面板贴左（左手）还是贴右（右手，镜像）。
  final SidebarHand hand;

  /// 分组详情内容注入；为 null 时显示占位（不接真实业务面板）。
  final SettingsGroupContentBuilder? groupContent;

  /// 目录行副标题注入；为 null 时使用 [SettingsGroupId.summary]。
  final SettingsGroupSummaryBuilder? groupSummary;

  /// 选中组变化回调（目录时回调 null）。
  final ValueChanged<SettingsGroupId?>? onSelectedGroupChanged;

  /// 关闭设置（返回来源）回调。为 null 时尝试 `Navigator.maybePop`。
  final VoidCallback? onClose;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  /// 当前选中组；null 表示设置目录。保存在 State 内，跨档重建不丢。
  SettingsGroupId? _selected;

  /// 快捷入口直达的分组。只有当前选中仍是它时，返回才直接退出设置。
  SettingsGroupId? _shortcutGroup;

  @override
  void initState() {
    super.initState();
    _applyRequest();
  }

  @override
  void didUpdateWidget(covariant SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.request.groupId != widget.request.groupId ||
        oldWidget.request.source != widget.request.source) {
      _applyRequest();
    }
  }

  void _applyRequest() {
    final group = widget.request.group;
    _selected = group;
    _shortcutGroup = group != null && widget.request.source.isShortcut
        ? group
        : null;
  }

  SettingsBackAction get _backAction =>
      settingsBackAction(selected: _selected, shortcutGroup: _shortcutGroup);

  void _selectGroup(SettingsGroupId group) {
    setState(() {
      _selected = group;
      // 离开快捷直达分组后视为普通详情：返回先退目录。
      if (_shortcutGroup != group) _shortcutGroup = null;
    });
    widget.onSelectedGroupChanged?.call(group);
  }

  void _showDirectory() {
    setState(() {
      _selected = null;
      _shortcutGroup = null;
    });
    widget.onSelectedGroupChanged?.call(null);
  }

  void _close() {
    final onClose = widget.onClose;
    if (onClose != null) {
      onClose();
      return;
    }
    final navigator = Navigator.of(context);
    if (navigator.canPop()) navigator.maybePop();
  }

  void _handleBack() {
    if (_backAction == SettingsBackAction.showDirectory) {
      _showDirectory();
    } else {
      _close();
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final size = MediaQuery.sizeOf(context);
    final shell = settingsShellFor(size.width);

    final Widget content = _SettingsContent(
      shell: shell,
      selected: _selected,
      backAction: _backAction,
      source: widget.request.source,
      onBack: _handleBack,
      onSelectGroup: _selectGroup,
      groupContent: widget.groupContent,
      groupSummary: widget.groupSummary,
    );

    final Widget body = switch (shell) {
      SettingsShell.compact => _buildCompact(palette, content),
      SettingsShell.medium => _buildMedium(palette, size, content),
      SettingsShell.expanded => _buildExpanded(palette, content),
    };

    // 没注入 onClose 时让系统返回按规则弹出路由：仅在快捷详情 / 目录退出时
    // 交给路由直接 pop；其余情况拦截后先回目录。
    final canPop =
        widget.onClose == null && _backAction == SettingsBackAction.exit;
    return PopScope(
      canPop: canPop,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _handleBack();
      },
      child: body,
    );
  }

  /// 手机档：全屏路由内容，保留安全区（安全区只扣一次）。
  Widget _buildCompact(ModuPalette palette, Widget content) {
    return Scaffold(
      key: const ValueKey('settings-shell-compact'),
      backgroundColor: palette.paper,
      body: SafeArea(child: content),
    );
  }

  /// 平板档：居中面板，最大宽 640、高度 86%，目录与详情共用同一焦点域。
  Widget _buildMedium(ModuPalette palette, Size size, Widget content) {
    final height = size.height * kSettingsMediumHeightFactor;
    return ColoredBox(
      color: ModuPalette.dialogScrim,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: kSettingsMediumMaxWidth,
            ),
            child: SizedBox(
              key: const ValueKey('settings-shell-medium'),
              width: double.infinity,
              height: height,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: palette.line),
                  boxShadow: <BoxShadow>[palette.shadow],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: Material(color: palette.surface, child: content),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 桌面档：420 宽侧滑面板；右手贴右、左手贴左（按手别镜像）。
  Widget _buildExpanded(ModuPalette palette, Widget content) {
    final alignRight = widget.hand == SidebarHand.right;
    return ColoredBox(
      color: ModuPalette.dialogScrim,
      child: Align(
        alignment: alignRight ? Alignment.centerRight : Alignment.centerLeft,
        child: SizedBox(
          key: const ValueKey('settings-shell-expanded'),
          width: kSettingsExpandedWidth,
          height: double.infinity,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: palette.surface,
              border: Border(
                left: alignRight
                    ? BorderSide.none
                    : BorderSide(color: palette.line),
                right: alignRight
                    ? BorderSide(color: palette.line)
                    : BorderSide.none,
              ),
            ),
            child: SafeArea(
              top: true,
              bottom: false,
              child: Material(color: palette.surface, child: content),
            ),
          ),
        ),
      ),
    );
  }
}

/// 以全屏路由打开统一设置页（返回时 `Future` 完成）。
///
/// 三档外壳由 [SettingsPage] 内部按宽度渲染，跨档不会重建 State。
Future<void> openSettingsPage(
  BuildContext context, {
  SettingsRequest request = const SettingsRequest(),
  SidebarHand hand = SidebarHand.left,
  SettingsGroupContentBuilder? groupContent,
  SettingsGroupSummaryBuilder? groupSummary,
  ValueChanged<SettingsGroupId?>? onSelectedGroupChanged,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => SettingsPage(
        request: request,
        hand: hand,
        groupContent: groupContent,
        groupSummary: groupSummary,
        onSelectedGroupChanged: onSelectedGroupChanged,
      ),
    ),
  );
}

// ---------------------------------------------------------------------------
// 内容（顶栏 + 目录 / 详情）
// ---------------------------------------------------------------------------

double _horizontalPaddingFor(SettingsShell shell, double width) {
  switch (shell) {
    case SettingsShell.compact:
      return width < 360 ? kSettingsPhoneNarrowPadding : kSettingsPhonePadding;
    case SettingsShell.medium:
      return 24;
    case SettingsShell.expanded:
      return 20;
  }
}

class _SettingsContent extends StatelessWidget {
  const _SettingsContent({
    required this.shell,
    required this.selected,
    required this.backAction,
    required this.source,
    required this.onBack,
    required this.onSelectGroup,
    this.groupContent,
    this.groupSummary,
  });

  final SettingsShell shell;
  final SettingsGroupId? selected;
  final SettingsBackAction backAction;
  final SettingsEntrySource source;
  final VoidCallback onBack;
  final ValueChanged<SettingsGroupId> onSelectGroup;
  final SettingsGroupContentBuilder? groupContent;
  final SettingsGroupSummaryBuilder? groupSummary;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final horizontalPadding = _horizontalPaddingFor(shell, width);
    final group = selected;

    final String backText;
    final IconData backIcon;
    final String backSemanticsLabel;
    if (group == null) {
      backText = '关闭';
      backIcon = Icons.close;
      backSemanticsLabel = '关闭设置';
    } else if (backAction == SettingsBackAction.showDirectory) {
      // 普通详情：左上「设置」返回分组列表。
      backText = '设置';
      backIcon = Icons.arrow_back;
      backSemanticsLabel = '返回设置目录';
    } else if (source.isShortcut) {
      // 快捷入口：返回直接回来源。
      backText = '返回';
      backIcon = Icons.arrow_back;
      backSemanticsLabel = '返回${source.label}';
    } else {
      backText = '关闭';
      backIcon = Icons.close;
      backSemanticsLabel = '关闭设置';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _SettingsTopBar(
          title: group?.label ?? '设置',
          backText: backText,
          backIcon: backIcon,
          backSemanticsLabel: backSemanticsLabel,
          onBack: onBack,
        ),
        Expanded(
          child: group == null
              ? _SettingsDirectory(
                  horizontalPadding: horizontalPadding,
                  rowHeight: shell.isCompact
                      ? kSettingsPhoneRowHeight
                      : kSettingsRowHeight,
                  onSelectGroup: onSelectGroup,
                  summaryBuilder: groupSummary,
                )
              : _SettingsGroupDetail(
                  group: group,
                  horizontalPadding: horizontalPadding,
                  builder: groupContent,
                ),
        ),
      ],
    );
  }
}

class _SettingsTopBar extends StatelessWidget {
  const _SettingsTopBar({
    required this.title,
    required this.backText,
    required this.backIcon,
    required this.backSemanticsLabel,
    required this.onBack,
  });

  final String title;
  final String backText;
  final IconData backIcon;
  final String backSemanticsLabel;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 12, 8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(
          children: <Widget>[
            ModuAction(
              key: const ValueKey('settings-back'),
              label: backSemanticsLabel,
              onPressed: onBack,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(backIcon, size: 18, color: palette.green),
                    const SizedBox(width: 4),
                    Text(
                      backText,
                      style: _sans(
                        palette,
                        size: 13,
                        weight: FontWeight.w600,
                        color: palette.green,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _serif(palette, size: 20, weight: FontWeight.w700),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SettingsDirectory extends StatelessWidget {
  const _SettingsDirectory({
    required this.horizontalPadding,
    required this.rowHeight,
    required this.onSelectGroup,
    this.summaryBuilder,
  });

  final double horizontalPadding;
  final double rowHeight;
  final ValueChanged<SettingsGroupId> onSelectGroup;
  final SettingsGroupSummaryBuilder? summaryBuilder;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return ListView.separated(
      key: const ValueKey('settings-directory'),
      padding: EdgeInsets.fromLTRB(horizontalPadding, 4, horizontalPadding, 24),
      itemCount: SettingsGroupId.values.length,
      separatorBuilder: (_, _) => Divider(height: 1, color: palette.line),
      itemBuilder: (context, index) {
        final group = SettingsGroupId.values[index];
        final summary = summaryBuilder?.call(context, group) ?? group.summary;
        return _SettingsGroupRow(
          key: ValueKey<String>('settings-group-${group.id}'),
          group: group,
          summary: summary,
          minHeight: rowHeight,
          onTap: () => onSelectGroup(group),
        );
      },
    );
  }
}

class _SettingsGroupRow extends StatelessWidget {
  const _SettingsGroupRow({
    super.key,
    required this.group,
    required this.summary,
    required this.minHeight,
    required this.onTap,
  });

  final SettingsGroupId group;
  final String summary;
  final double minHeight;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return ModuAction(
      label: '${group.label}，$summary',
      onPressed: onTap,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: minHeight),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Text(
                      group.label,
                      style: _serif(palette, size: 16, weight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      summary,
                      style: _sans(palette, size: 12, color: palette.muted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Icon(Icons.chevron_right, size: 20, color: palette.muted),
            ],
          ),
        ),
      ),
    );
  }
}

class _SettingsGroupDetail extends StatelessWidget {
  const _SettingsGroupDetail({
    required this.group,
    required this.horizontalPadding,
    this.builder,
  });

  final SettingsGroupId group;
  final double horizontalPadding;
  final SettingsGroupContentBuilder? builder;

  @override
  Widget build(BuildContext context) {
    final injected = builder?.call(context, group);
    return SingleChildScrollView(
      key: ValueKey<String>('settings-detail-${group.id}'),
      padding: EdgeInsets.fromLTRB(horizontalPadding, 8, horizontalPadding, 24),
      child: injected ?? _SettingsGroupPlaceholder(group: group),
    );
  }
}

/// 占位：S8 组装前不接真实业务面板，只说明该分组内容待注入。
class _SettingsGroupPlaceholder extends StatelessWidget {
  const _SettingsGroupPlaceholder({required this.group});

  final SettingsGroupId group;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return Container(
      key: ValueKey<String>('settings-placeholder-${group.id}'),
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '${group.label} · 内容待接入',
            style: _serif(palette, size: 15, weight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Text(
            '本分组的具体设置项由 S8 组装注入，骨架不接真实业务面板。',
            style: _sans(palette, size: 12, color: palette.muted),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 文字样式
// ---------------------------------------------------------------------------

TextStyle _sans(
  ModuPalette palette, {
  double size = 14,
  FontWeight weight = FontWeight.w400,
  Color? color,
}) {
  return TextStyle(
    fontFamily: kShelfSansFallback.first,
    fontFamilyFallback: kShelfSansFallback,
    fontSize: size,
    fontWeight: weight,
    color: color ?? palette.text,
    height: 1.4,
  );
}

TextStyle _serif(
  ModuPalette palette, {
  double size = 16,
  FontWeight weight = FontWeight.w700,
  Color? color,
}) {
  return TextStyle(
    fontFamily: kReaderSerifFallback.first,
    fontFamilyFallback: kReaderSerifFallback,
    fontSize: size,
    fontWeight: weight,
    color: color ?? palette.ink,
    height: 1.3,
  );
}
