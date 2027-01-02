/// 统一设置页「书源与数据」与「关于」分组内容。
///
/// 本文件只提供可嵌入的设置分组组件，不改动设置骨架、书源页或 Agent 面板：
/// - [SettingsSourcesSection]：书源管理、书源草案，以及可选的缓存管理入口；
///   书源总数读取 [BookSourceRepository]，草案读取 [AgentIntegrationController]，
///   入口点击先交给回调，回调缺省时复用现有 [BookSourcesPage] 或原地展开草案预览；
/// - [SettingsAboutSection]：关于墨读（产品与版本信息，不含检查应用更新）与
///   开源许可；许可入口回调缺省时复用现有 [DshLicensesPage]，按控制器能力决定
///   Android 内嵌 / Windows 桌面上下文；
/// - [settingsDataAboutSection]：按 [SettingsGroupId] 返回对应分组内容，供统一
///   设置页组装（`SettingsPage.groupContent`）直接使用。
///
/// 设计依据见 `docs/design/modu-ui-handoff/settings-module/README.md` 的六组信息
/// 架构：书源与数据（书源管理、书源草案、缓存管理）与关于（关于墨读、开源许可）。
/// 缓存管理是交接稿里的可选提案，只有提供 [SettingsSourcesSection.cacheLabel]
/// 或 [SettingsSourcesSection.onOpenCache] 时才渲染。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/engine/js_evaluator.dart';
import '../../../core/engine/js_source_login_store.dart';
import '../../../core/legado_core.dart' show BookSourceRepository;
import '../../../services/agent/source_draft_models.dart';
import '../../../services/app_update/app_update_models.dart' show AppVersion;
import '../application/agent_integration_controller.dart';
import 'book_sources_page.dart';
import 'draft_review_dialog.dart' show draftOperationLabel, draftStatusLabel;
import 'dsh_licenses_page.dart';
import 'reader_theme.dart';
import 'settings_page.dart';

// ---------------------------------------------------------------------------
// 书源与数据
// ---------------------------------------------------------------------------

/// 「书源与数据」分组：书源管理、书源草案与可选缓存管理。
///
/// - 书源管理行显示书源总数：优先 [sourceCount]，其次异步读取
///   [repository]（或 [controller] 持有的仓库）；读取失败显示「读取失败」，
///   尚未读出显示「—」。点击先调用 [onOpenSources]，缺省时用仓库打开现有
///   [BookSourcesPage]；
/// - 书源草案行显示草案份数：优先 [draftCount]，否则取
///   [AgentIntegrationController.drafts] 数量，并随控制器变化刷新。点击先调用
///   [onOpenDrafts]，缺省时原地展开只读草案预览（名称、操作、状态与地址）；
/// - 缓存管理行只在提供 [cacheLabel] 或 [onOpenCache] 时出现：状态显示分类占用
///   （如 `86 MB`），清理动作由调用方接入并要求二次确认。
class SettingsSourcesSection extends StatefulWidget {
  const SettingsSourcesSection({
    super.key,
    this.controller,
    this.repository,
    this.sourceCount,
    this.draftCount,
    this.cacheLabel,
    this.onOpenSources,
    this.onOpenDrafts,
    this.onOpenCache,
    this.jsEvaluator,
    this.loginStore,
  });

  /// Agent 接入控制器：提供草案列表与默认书源仓库；提供时监听其变化刷新草案数。
  final AgentIntegrationController? controller;

  /// 书源仓库：用于读取书源总数，也用于缺省时打开现有书源管理页。
  final BookSourceRepository? repository;

  /// 直接给出书源总数（优先于仓库读取）。
  final int? sourceCount;

  /// 直接给出草案份数（优先于控制器里的草案数量）。
  final int? draftCount;

  /// 缓存占用文案（如 `86 MB`）；与 [onOpenCache] 同为 null 时不渲染缓存入口。
  final String? cacheLabel;

  /// 打开现有书源管理页；为 null 时用仓库直接打开 [BookSourcesPage]。
  final VoidCallback? onOpenSources;

  /// 进入书源草案处理（如切到 AI 助手面板的草案区）；为 null 时原地展开预览。
  final VoidCallback? onOpenDrafts;

  /// 进入缓存管理（分类占用与二次确认由调用方负责）。
  final VoidCallback? onOpenCache;

  /// 完整 JS 求值器：缺省打开书源管理页时透传，使书源登录脚本可用。
  final JsEvaluator? jsEvaluator;

  /// 书源登录态存储：缺省打开书源管理页时透传，供登录对话框展示登录态。
  final JsSourceLoginStore? loginStore;

  static const ValueKey<String> sectionKey = ValueKey<String>(
    'settings-sources-section',
  );
  static const ValueKey<String> sourcesRowKey = ValueKey<String>(
    'settings-sources-manage',
  );
  static const ValueKey<String> draftsRowKey = ValueKey<String>(
    'settings-sources-drafts',
  );
  static const ValueKey<String> cacheRowKey = ValueKey<String>(
    'settings-sources-cache',
  );
  static const ValueKey<String> draftsPreviewKey = ValueKey<String>(
    'settings-sources-drafts-preview',
  );
  static const ValueKey<String> hintKey = ValueKey<String>(
    'settings-sources-hint',
  );

  @override
  State<SettingsSourcesSection> createState() => _SettingsSourcesSectionState();
}

class _SettingsSourcesSectionState extends State<SettingsSourcesSection> {
  /// 从仓库读到的书源总数；尚未读出或读取失败时为 null。
  int? _loadedSourceCount;
  bool _loadFailed = false;
  bool _draftsExpanded = false;

  BookSourceRepository? get _repository =>
      widget.repository ?? widget.controller?.repository;

  @override
  void initState() {
    super.initState();
    _loadSourceCount();
  }

  @override
  void didUpdateWidget(covariant SettingsSourcesSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repository != widget.repository ||
        oldWidget.controller != widget.controller ||
        oldWidget.sourceCount != widget.sourceCount) {
      _loadedSourceCount = null;
      _loadFailed = false;
      _loadSourceCount();
    }
  }

  /// 异步读取书源总数；只更新本地显示，不触发任何书源写入。
  Future<void> _loadSourceCount() async {
    if (widget.sourceCount != null) return;
    final repository = _repository;
    if (repository == null) return;
    try {
      final sources = await repository.getAll();
      if (!mounted) return;
      setState(() {
        _loadedSourceCount = sources.length;
        _loadFailed = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadFailed = true;
        _loadedSourceCount = null;
      });
    }
  }

  void _openSources() {
    final onOpen = widget.onOpenSources;
    if (onOpen != null) {
      onOpen();
      return;
    }
    final repository = _repository;
    if (repository == null) return;
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => BookSourcesPage(
            repository: repository,
            jsEvaluator: widget.jsEvaluator,
            loginStore: widget.loginStore,
          ),
        ),
      ),
    );
  }

  void _openDrafts() {
    final onOpen = widget.onOpenDrafts;
    if (onOpen != null) {
      onOpen();
      return;
    }
    setState(() => _draftsExpanded = !_draftsExpanded);
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    if (controller == null) return _buildBody(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    final palette = ModuPalette.of(context);
    final controller = widget.controller;
    final sourceCount = widget.sourceCount ?? _loadedSourceCount;
    final sourceStatus = sourceCount != null
        ? '$sourceCount 个'
        : (_loadFailed ? '读取失败' : '—');
    final draftCount = widget.draftCount ?? controller?.drafts.length;
    final draftStatus = draftCount == null
        ? '—'
        : (draftCount == 0 ? '暂无' : '$draftCount 份');
    final showCache = widget.cacheLabel != null || widget.onOpenCache != null;
    final canExpandDrafts = widget.onOpenDrafts == null;

    return Column(
      key: SettingsSourcesSection.sectionKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _ActionRow(
          key: SettingsSourcesSection.sourcesRowKey,
          icon: Icons.menu_book_outlined,
          title: '书源管理',
          subtitle: '管理、导入与导出书源',
          status: sourceStatus,
          onTap: _openSources,
        ),
        _rowDivider(palette),
        _ActionRow(
          key: SettingsSourcesSection.draftsRowKey,
          icon: Icons.edit_outlined,
          title: '书源草案',
          subtitle: '预览、调试与确认 Agent 提案',
          status: draftStatus,
          chevron: canExpandDrafts && _draftsExpanded
              ? Icons.expand_less
              : Icons.chevron_right,
          onTap: _openDrafts,
        ),
        if (canExpandDrafts && _draftsExpanded)
          _DraftPreview(controller: controller),
        if (showCache) ...<Widget>[
          _rowDivider(palette),
          _ActionRow(
            key: SettingsSourcesSection.cacheRowKey,
            icon: Icons.inventory_2_outlined,
            title: '缓存管理',
            subtitle: '按分类查看占用，清理需确认',
            status: widget.cacheLabel ?? '查看',
            onTap: widget.onOpenCache ?? () {},
          ),
        ],
        const _SectionHint(
          '书源草案由 dsh Agent 通过 MCP 创建；确认保存只在本机 UI 进行。',
          key: SettingsSourcesSection.hintKey,
        ),
      ],
    );
  }
}

/// 草案只读预览：列出控制器当前持有的草案，不在此确认、调试或取消。
///
/// 完整处理留给 AI 助手面板；这里只用于设置分组内先看清有哪些待处理草案。
class _DraftPreview extends StatelessWidget {
  const _DraftPreview({required this.controller});

  final AgentIntegrationController? controller;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final drafts = controller?.drafts ?? const <SourceDraft>[];
    return Container(
      key: SettingsSourcesSection.draftsPreviewKey,
      margin: const EdgeInsets.only(top: 4, bottom: 4),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            '草案预览',
            style: _serif(palette, size: 14, weight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          if (controller == null)
            Text(
              '未接入书源草案控制器，无法预览草案内容。',
              style: _sans(palette, size: 12, color: palette.muted),
            )
          else if (drafts.isEmpty)
            Text(
              '暂无草案。让 dsh Agent 通过 MCP 创建或调试书源后，在此预览。',
              style: _sans(palette, size: 12, color: palette.muted),
            )
          else
            for (final draft in drafts)
              _DraftPreviewRow(draft: draft, palette: palette),
        ],
      ),
    );
  }
}

class _DraftPreviewRow extends StatelessWidget {
  const _DraftPreviewRow({required this.draft, required this.palette});

  final SourceDraft draft;
  final ModuPalette palette;

  @override
  Widget build(BuildContext context) {
    final name = draft.name.trim();
    final statusColor = switch (draft.status) {
      DraftStatus.verified || DraftStatus.applied => palette.green,
      DraftStatus.failed => palette.errorInk,
      DraftStatus.stale => palette.accent,
      DraftStatus.unverified => palette.muted,
    };
    return Padding(
      key: ValueKey<String>('settings-source-draft-${draft.id}'),
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  name.isEmpty ? '（未命名书源）' : name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _sans(
                    palette,
                    size: 13,
                    weight: FontWeight.w600,
                    color: palette.text,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                draftStatusLabel(draft.status),
                style: _sans(
                  palette,
                  size: 11.5,
                  weight: FontWeight.w700,
                  color: statusColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            '${draftOperationLabel(draft.operation)} · ${draft.bookSourceUrl}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: _sans(palette, size: 11.5, color: palette.muted),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 关于
// ---------------------------------------------------------------------------

/// 「关于」分组：关于墨读（产品与版本信息）与开源许可。
///
/// - 关于墨读行显示当前应用版本（[AppVersion]，可来自应用更新管理器），点击
///   原地展开产品信息；这里只展示产品、版本与许可信息，不包含检查应用更新，
///   更新入口保留在「应用更新」分组；
/// - 开源许可行点击先调用 [onOpenLicenses]，缺省时复用现有 [DshLicensesPage]：
///   按 [controller] 的能力决定 Android 内嵌组件与 Windows 桌面运行时上下文，
///   与 Agent 接入面板底部入口使用同一套可见性判定。
class SettingsAboutSection extends StatefulWidget {
  const SettingsAboutSection({
    super.key,
    this.appName = '墨读',
    this.version,
    this.controller,
    this.onOpenAbout,
    this.onOpenLicenses,
    this.onOpenLogs,
  });

  /// 应用名称（产品信息展示）。
  final String appName;

  /// 当前应用版本；未知时为 null，状态显示「查看」。
  final AppVersion? version;

  /// Agent 接入控制器：用于计算许可页面的内嵌组件上下文。
  final AgentIntegrationController? controller;

  /// 打开关于信息的自定义入口；为 null 时原地展开产品信息。
  final VoidCallback? onOpenAbout;

  /// 打开开源许可的自定义入口；为 null 时直接打开 [DshLicensesPage]。
  final VoidCallback? onOpenLicenses;

  /// 打开「日志与诊断」页；为 null 时入口行整行禁用并提示未接入
  /// （行保留、不隐藏、不触发任何动作）。
  final VoidCallback? onOpenLogs;

  static const ValueKey<String> sectionKey = ValueKey<String>(
    'settings-about-section',
  );
  static const ValueKey<String> aboutRowKey = ValueKey<String>(
    'settings-about-about-app',
  );
  static const ValueKey<String> infoKey = ValueKey<String>(
    'settings-about-info',
  );
  static const ValueKey<String> licensesRowKey = ValueKey<String>(
    'settings-about-licenses',
  );
  static const ValueKey<String> logsRowKey = ValueKey<String>(
    'settings-about-logs',
  );

  @override
  State<SettingsAboutSection> createState() => _SettingsAboutSectionState();
}

class _SettingsAboutSectionState extends State<SettingsAboutSection> {
  bool _infoExpanded = false;

  void _openAbout() {
    final onOpen = widget.onOpenAbout;
    if (onOpen != null) {
      onOpen();
      return;
    }
    setState(() => _infoExpanded = !_infoExpanded);
  }

  void _openLicenses() {
    final onOpen = widget.onOpenLicenses;
    if (onOpen != null) {
      onOpen();
      return;
    }
    final controller = widget.controller;
    final androidEmbedded = showAndroidDshLicensesEntry(
      embeddedAndroid: controller?.embeddedAndroid ?? false,
    );
    final windowsDesktop = showWindowsDshLicensesEntry(
      embeddedAndroid: controller?.embeddedAndroid ?? false,
      runtimeUpdatesSupported: controller?.runtimeUpdatesSupported ?? false,
      mobileRuntime: controller?.mobileRuntime ?? false,
    );
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => DshLicensesPage(
            androidEmbedded: androidEmbedded,
            windowsDesktop: windowsDesktop,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final version = widget.version;
    final versionLabel = version == null ? '查看' : _versionLabel(version);
    final canExpand = widget.onOpenAbout == null;

    return Column(
      key: SettingsAboutSection.sectionKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _ActionRow(
          key: SettingsAboutSection.aboutRowKey,
          icon: Icons.info_outline,
          title: '关于墨读',
          subtitle: '产品信息与当前版本',
          status: versionLabel,
          chevron: canExpand && _infoExpanded
              ? Icons.expand_less
              : Icons.chevron_right,
          onTap: _openAbout,
        ),
        if (canExpand && _infoExpanded)
          _AboutInfo(appName: widget.appName, version: version),
        _rowDivider(palette),
        _ActionRow(
          key: SettingsAboutSection.licensesRowKey,
          icon: Icons.library_books_outlined,
          title: '开源许可',
          subtitle: '应用与运行时第三方许可',
          status: '查看',
          onTap: _openLicenses,
        ),
        _rowDivider(palette),
        _ActionRow(
          key: SettingsAboutSection.logsRowKey,
          icon: Icons.monitor_heart_outlined,
          title: '日志与诊断',
          subtitle: widget.onOpenLogs == null
              ? '当前版本尚未接入本地诊断'
              : '管理本地记录与诊断包',
          status: widget.onOpenLogs == null ? '' : '查看',
          enabled: widget.onOpenLogs != null,
          onTap: widget.onOpenLogs,
        ),
        const _SectionHint('检查应用更新保留在「应用更新」分组；本组只展示产品、版本与许可信息。'),
      ],
    );
  }
}

/// 产品信息卡：应用名称、当前版本、构建号与产品说明。
class _AboutInfo extends StatelessWidget {
  const _AboutInfo({required this.appName, required this.version});

  final String appName;
  final AppVersion? version;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final build = version?.build;
    return Container(
      key: SettingsAboutSection.infoKey,
      margin: const EdgeInsets.only(top: 4, bottom: 4),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            '产品信息',
            style: _serif(palette, size: 14, weight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          _InfoLine(label: '应用名称', value: appName, palette: palette),
          const SizedBox(height: 6),
          _InfoLine(
            label: '当前版本',
            value: version == null ? '—' : _versionLabel(version!),
            palette: palette,
          ),
          const SizedBox(height: 6),
          _InfoLine(
            label: '构建号',
            value: build == null ? '—' : '$build',
            palette: palette,
          ),
          const SizedBox(height: 10),
          Text(
            '本地优先的阅读应用：书源、发现、书架、阅读样式与内置 AI 助手（dsh）。',
            style: _sans(palette, size: 12, color: palette.text).copyWith(
              height: 1.55,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '应用更新与运行时更新在各自分组处理；本组不发起下载、安装或回退。',
            style: _sans(palette, size: 12, color: palette.muted).copyWith(
              height: 1.55,
            ),
          ),
        ],
      ),
    );
  }
}

/// 信息行：左侧标签、右侧取值。
class _InfoLine extends StatelessWidget {
  const _InfoLine({
    required this.label,
    required this.value,
    required this.palette,
  });

  final String label;
  final String value;
  final ModuPalette palette;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(label, style: _sans(palette, size: 12, color: palette.muted)),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: _sans(
              palette,
              size: 13,
              weight: FontWeight.w600,
              color: palette.text,
            ),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 按分组注入
// ---------------------------------------------------------------------------

/// 按设置分组返回「书源与数据」「关于」分组内容；其余四个分组返回 null。
///
/// 供统一设置页组装（`SettingsPage.groupContent`）直接使用：
/// ```dart
/// groupContent: (context, group) =>
///     settingsPreferencesSection(group, settings: settings, onChanged: onChanged) ??
///     settingsDataAboutSection(
///       group,
///       controller: agentController,
///       version: appUpdateManager.currentVersion,
///     ) ??
///     const SizedBox.shrink(),
/// ```
Widget? settingsDataAboutSection(
  SettingsGroupId group, {
  AgentIntegrationController? controller,
  String? cacheLabel,
  AppVersion? version,
  VoidCallback? onOpenSources,
  VoidCallback? onOpenDrafts,
  VoidCallback? onOpenCache,
  VoidCallback? onOpenAbout,
  VoidCallback? onOpenLicenses,
  JsEvaluator? jsEvaluator,
  JsSourceLoginStore? loginStore,
  VoidCallback? onOpenLogs,
}) {
  return switch (group) {
    SettingsGroupId.sources => SettingsSourcesSection(
      controller: controller,
      cacheLabel: cacheLabel,
      onOpenSources: onOpenSources,
      onOpenDrafts: onOpenDrafts,
      onOpenCache: onOpenCache,
      jsEvaluator: jsEvaluator,
      loginStore: loginStore,
    ),
    SettingsGroupId.about => SettingsAboutSection(
      version: version,
      controller: controller,
      onOpenAbout: onOpenAbout,
      onOpenLicenses: onOpenLicenses,
      onOpenLogs: onOpenLogs,
    ),
    SettingsGroupId.appearance ||
    SettingsGroupId.navigation ||
    SettingsGroupId.agent ||
    SettingsGroupId.appUpdate ||
    SettingsGroupId.keepAlive ||
    SettingsGroupId.readDownloadCache => null,
  };
}

// ---------------------------------------------------------------------------
// 分组行与文字样式
// ---------------------------------------------------------------------------

/// 整行可点的设置行：线性图标、标题、说明、当前状态与尾部箭头。
///
/// 与偏好分组行保持同一视觉口径（整行点击、触控 ≥ 44×44、图标圆底）。
class _ActionRow extends StatelessWidget {
  const _ActionRow({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.status,
    required this.onTap,
    this.chevron = Icons.chevron_right,
    this.enabled = true,
  }) : assert(!enabled || onTap != null);

  final IconData icon;
  final String title;
  final String subtitle;
  final String status;
  final VoidCallback? onTap;
  final IconData chevron;

  /// 为 false 时整行禁用：不响应点击与键盘激活，尾部状态与箭头不显示，
  /// 文字降为弱化色（设计稿「关于 · 未接入」）。
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final content = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: kSettingsRowHeight),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
        child: Row(
          children: <Widget>[
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: enabled ? palette.greenSoft : palette.soft,
                border: Border.all(color: palette.line),
              ),
              child: Icon(
                icon,
                size: 18,
                color: enabled ? palette.green : palette.muted,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Text(
                    title,
                    style: _serif(
                      palette,
                      size: 16,
                      weight: FontWeight.w700,
                      color: enabled ? null : palette.muted,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    style: _sans(palette, size: 12, color: palette.muted),
                  ),
                ],
              ),
            ),
            if (enabled) ...<Widget>[
              const SizedBox(width: 10),
              Text(
                status,
                style: _sans(
                  palette,
                  size: 13,
                  weight: FontWeight.w600,
                  color: palette.green,
                ),
              ),
              const SizedBox(width: 6),
              Icon(chevron, size: 20, color: palette.muted),
            ],
          ],
        ),
      ),
    );
    final onTap = this.onTap;
    if (!enabled || onTap == null) {
      return Semantics(
        container: true,
        button: true,
        enabled: false,
        label: '$title，$subtitle',
        child: content,
      );
    }
    return ModuAction(
      label: '$title，$status',
      onPressed: onTap,
      child: content,
    );
  }
}

class _SectionHint extends StatelessWidget {
  const _SectionHint(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
      child: Text(
        text,
        style: _sans(
          palette,
          size: 12,
          color: palette.muted,
        ).copyWith(height: 1.5),
      ),
    );
  }
}

Widget _rowDivider(ModuPalette palette) {
  return Divider(height: 1, thickness: 1, color: palette.line);
}

/// 版本展示：`1.3.0（build 130）`；没有 build 号时只显示版本名。
String _versionLabel(AppVersion version) {
  final build = version.build;
  return build == null ? version.version : '${version.version}（build $build）';
}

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
