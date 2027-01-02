/// 统一设置路由组装（S8）：把各分组业务内容注入设置页骨架。
///
/// 本文件只做组装与入口封装，不复制任何业务面板：
/// - 外观与阅读 → [SettingsAppearanceSection]、导航 → [SettingsNavigationSection]
///   （共享同一份 [ReaderSettings]，修改经 [SettingsRouteConfig.onSettingsChanged]
///   写回）；
/// - Agent 与运行时 → [SettingsAgentSection]（复用接入控制器与运行时更新区）；
/// - 应用更新 → [SettingsAppUpdateSection]（复用应用级更新管理器）；
/// - 后台保活 → [SettingsKeepAliveSection]（复用后台保活控制器）；
/// - 阅读下载与缓存 → [SettingsDownloadCacheSection]（预加载 / 下载 / 缓存与存储）；
/// - 书源与数据 → [SettingsSourcesSection]、关于 → [SettingsAboutSection]。
///
/// 缓存管理入口只保留在「阅读下载与缓存」分区（U-46 迁移）；「书源与数据」
/// 分组不再注入缓存摘要与打开回调，旧入口不渲染。
///
/// 所有分组共用设置页骨架的三档外壳、返回规则与状态保持（见
/// `settings_page.dart` 与 `docs/design/modu-ui-handoff/settings-module/README.md`）。
/// 组装不创建新的控制器、任务或下载路径：控制器由调用方持有并注入，
/// 面板只监听它们的生命周期；面板随设置页销毁而释放。
library;

import 'package:material_ui/material_ui.dart';

import '../../../core/engine/js_evaluator.dart';
import '../../../core/engine/js_source_login_store.dart';
import '../../../services/app_update/app_update_manager.dart';
import '../../../services/app_update/app_update_models.dart' show AppVersion;
import '../../../services/keep_alive/keep_alive_controller.dart';
import '../application/agent_integration_controller.dart';
import '../data/reader_settings.dart';
import 'agent_integration_panel.dart';
import 'reader_theme.dart';
import 'settings_app_update_section.dart';
import 'settings_data_about_section.dart';
import 'settings_keep_alive_section.dart';
import 'settings_download_cache_section.dart';
import 'settings_page.dart';
import 'settings_preferences_section.dart';

/// 设置路由的依赖集合：由壳层持有并注入现有实例与回调。
///
/// [settings] 与 [onSettingsChanged] 必填（外观与阅读、导航两组共享同一份
/// 偏好）；[agentController]、[appUpdateManager]、[keepAliveController] 与
/// 版本/计数/回调按实际可用性注入，缺省分组显示未接入说明而不是新建实例。
@immutable
class SettingsRouteConfig {
  const SettingsRouteConfig({
    required this.settings,
    required this.onSettingsChanged,
    this.settingsListenable,
    this.settingsReader,
    this.agentController,
    this.appUpdateManager,
    this.keepAliveController,
    this.appName = '墨读',
    this.version,
    this.sourceCount,
    this.draftCount,
    this.cacheLabel,
    this.cacheLabelReader,
    this.onOpenSources,
    this.onOpenDrafts,
    this.onOpenCache,
    this.onOpenAbout,
    this.onOpenLicenses,
    this.jsEvaluator,
    this.loginStore,
    this.onOpenLogs,
  });

  /// 当前持久化的阅读设置（外观与阅读、导航两组共享）。
  final ReaderSettings settings;

  /// 设置变更回调：调用方负责持久化并重建注入的 [settings]。
  final ValueChanged<ReaderSettings> onSettingsChanged;

  /// 可选：设置来源的变更通知（如壳层持有的 `ReaderController`）。
  ///
  /// 注入后「外观与阅读」「导航」分组会监听并读取 [settingsReader] 的最新值
  /// 重建，避免设置页一直显示打开路由时的 [settings] 快照；未注入时退回
  /// 静态快照（既有组装与测试不变）。
  final Listenable? settingsListenable;

  /// 可选：读取最新设置的闭包，与 [settingsListenable] 配套；缺省用 [settings]。
  final ReaderSettings Function()? settingsReader;

  /// 当前生效的设置：注入了 [settingsReader] 时读取最新值，否则用快照。
  ReaderSettings get currentSettings => settingsReader?.call() ?? settings;

  /// 现有 Agent 接入控制器；为 null 时 Agent 分组显示未接入说明。
  final AgentIntegrationController? agentController;

  /// 现有应用更新管理器；为 null 时应用更新分组显示未接入说明。
  final AppUpdateManager? appUpdateManager;

  /// 现有后台保活控制器；为 null 时后台保活分组显示未接入说明。
  final KeepAliveController? keepAliveController;

  /// 应用名称（关于分组）。
  final String appName;

  /// 当前应用版本（关于分组）；未知时为 null。
  final AppVersion? version;

  /// 书源总数（书源与数据分组）；为 null 时由仓库或控制器读取。
  final int? sourceCount;

  /// 书源草案份数；为 null 时取控制器里的草案数量。
  final int? draftCount;

  /// 缓存占用文案（如 `86 MB`）；与 [onOpenCache] 同为 null 时不显示缓存入口。
  final String? cacheLabel;

  /// 可重读的缓存占用摘要（返回如 `86 MB`；读取失败返回「读取失败」）。
  ///
  /// 注入后「阅读下载与缓存」的缓存管理入口在管理页返回（清理后）重读并
  /// 刷新显示，避免入口摘要停留在打开设置路由时的一次性快照。
  final Future<String?> Function()? cacheLabelReader;

  /// 打开现有书源管理页。
  final VoidCallback? onOpenSources;

  /// 进入书源草案处理。
  final VoidCallback? onOpenDrafts;

  /// 进入缓存管理（分类占用与二次确认由调用方负责）；返回的 Future 在管理页
  /// 关闭后完成，供入口行重读摘要。
  final Future<void> Function()? onOpenCache;

  /// 打开关于信息（缺省原地展开产品信息）。
  final VoidCallback? onOpenAbout;

  /// 打开开源许可（缺省复用现有许可页）。
  final VoidCallback? onOpenLicenses;

  /// 完整 JS 求值器：注入「书源与数据」分组缺省打开的书源管理页，使书源
  /// 登录脚本（动态 loginUi 与按钮 action）可用；为 null 时菜单不显示登录入口。
  final JsEvaluator? jsEvaluator;

  /// 书源登录态存储：注入「书源与数据」分组的书源管理页 / 登录对话框。
  final JsSourceLoginStore? loginStore;

  /// 打开「日志与诊断」页；为 null 时「关于」组的入口行整行禁用，辅助文字
  /// 显示「当前版本尚未接入本地诊断」（不新建实例、不触发任何动作）。
  final VoidCallback? onOpenLogs;
}

/// 按分组组装内容；未注入控制器的分组显示就地说明（不新建面板/实例）。
SettingsGroupContentBuilder buildSettingsGroupContent(SettingsRouteConfig config) {
  final builder = _buildGroupContent(config);
  final listenable = config.settingsListenable;
  if (listenable == null) return builder;
  return (context, group) => ListenableBuilder(
    listenable: listenable,
    builder: (context, _) => builder(context, group),
  );
}

SettingsGroupContentBuilder _buildGroupContent(SettingsRouteConfig config) {
  return (context, group) {
    switch (group) {
      case SettingsGroupId.appearance:
        return SettingsAppearanceSection(
          settings: config.currentSettings,
          onChanged: config.onSettingsChanged,
        );
      case SettingsGroupId.navigation:
        return SettingsNavigationSection(
          settings: config.currentSettings,
          onChanged: config.onSettingsChanged,
        );
      case SettingsGroupId.agent:
        final controller = config.agentController;
        if (controller == null) {
          return const SettingsGroupUnavailable(
            key: ValueKey<String>('settings-agent-unavailable'),
            message: 'Agent 接入未初始化：注入现有接入控制器后显示安装与运行时。',
          );
        }
        return SettingsAgentSection(controller: controller);
      case SettingsGroupId.appUpdate:
        final manager = config.appUpdateManager;
        if (manager == null) {
          return const SettingsGroupUnavailable(
            key: ValueKey<String>('settings-app-update-unavailable'),
            message: '应用更新未初始化：注入现有更新管理器后显示检查与安装。',
          );
        }
        return SettingsAppUpdateSection(manager: manager);
      case SettingsGroupId.keepAlive:
        final keepAlive = config.keepAliveController;
        if (keepAlive == null) {
          return const SettingsGroupUnavailable(
            key: ValueKey<String>('settings-keep-alive-unavailable'),
            message: '后台保活未初始化：注入现有保活控制器后显示开关、状态与系统设置入口。',
          );
        }
        return SettingsKeepAliveSection(controller: keepAlive);
      case SettingsGroupId.readDownloadCache:
        return SettingsDownloadCacheSection(
          settings: config.currentSettings,
          onChanged: config.onSettingsChanged,
          cacheLabel: config.cacheLabel,
          cacheLabelReader: config.cacheLabelReader,
          onOpenCache: config.onOpenCache,
        );
      case SettingsGroupId.sources:
        // U-46 迁移：缓存管理入口已迁至「阅读下载与缓存」分区，此处不再注入
        // cacheLabel / onOpenCache（旧入口不渲染，避免重复入口）。
        return SettingsSourcesSection(
          controller: config.agentController,
          sourceCount: config.sourceCount,
          draftCount: config.draftCount,
          onOpenSources: config.onOpenSources,
          onOpenDrafts: config.onOpenDrafts,
          jsEvaluator: config.jsEvaluator,
          loginStore: config.loginStore,
        );
      case SettingsGroupId.about:
        return SettingsAboutSection(
          appName: config.appName,
          version: config.version,
          controller: config.agentController,
          onOpenAbout: config.onOpenAbout,
          onOpenLicenses: config.onOpenLicenses,
          onOpenLogs: config.onOpenLogs,
        );
    }
  };
}

/// 目录行副标题：用真实状态替换骨架占位说明（缺失项回退骨架默认副标题）。
SettingsGroupSummaryBuilder buildSettingsGroupSummary(
  SettingsRouteConfig config,
) {
  return (context, group) {
    final version = config.version;
    switch (group) {
      case SettingsGroupId.appearance:
        final settings = config.currentSettings;
        final night = isReaderNightModeEnabled(settings);
        final fontSize = settings.fontSize.round();
        return '夜间模式${night ? '已开启' : '未开启'} · 阅读样式 $fontSize px';
      case SettingsGroupId.navigation:
        final hand = config.currentSettings.sidebarHand == SidebarHand.right
            ? '右手'
            : '左手';
        return '侧边栏位置：$hand · 悬浮抽屉操作说明';
      case SettingsGroupId.agent:
        return group.summary;
      case SettingsGroupId.appUpdate:
        return version == null ? group.summary : '当前版本 $version · 检查并安装更新';
      case SettingsGroupId.keepAlive:
        final keepAlive = config.keepAliveController;
        if (keepAlive == null) return group.summary;
        return '保活服务${keepAlive.nativeRunning ? '运行中' : '未运行'} · 通知与电池优化';
      case SettingsGroupId.readDownloadCache:
        final settings = config.currentSettings;
        final preload = settings.preloadChapterCount == 0
            ? '预加载关闭'
            : '预加载 ${settings.preloadChapterCount} 章';
        final scope = settings.downloadIncludeImages
            ? '整本下载包含图片'
            : '整本下载仅正文';
        return '$preload · $scope';
      case SettingsGroupId.sources:
        final sources = config.sourceCount;
        // 「书源与数据」分组不再渲染缓存入口，回退文案也不提缓存管理。
        if (sources == null) return '书源管理、书源草案';
        final drafts = config.draftCount ?? 0;
        return '书源 $sources 个 · 书源草案 $drafts 份';
      case SettingsGroupId.about:
        return version == null
            ? group.summary
            : '${config.appName} $version · 开源许可';
    }
  };
}

/// 组装统一设置页（未挂路由的形态，便于嵌入壳层或直接测试）。
SettingsPage buildSettingsRoute({
  Key? key,
  required SettingsRouteConfig config,
  SettingsRequest request = const SettingsRequest(),
  SidebarHand hand = SidebarHand.left,
  ValueChanged<SettingsGroupId?>? onSelectedGroupChanged,
  VoidCallback? onClose,
}) {
  return SettingsPage(
    key: key,
    request: request,
    hand: hand,
    groupContent: buildSettingsGroupContent(config),
    groupSummary: buildSettingsGroupSummary(config),
    onSelectedGroupChanged: onSelectedGroupChanged,
    onClose: onClose,
  );
}

/// 打开统一设置路由：支持快捷入口直达分组（[group]）与来源标记（[source]）。
///
/// - [group] 为 null 或未知 id 时落到设置目录；
/// - [source] 为书架 / 助手 / 侧栏等快捷来源且直达分组时，返回直接回来源；
/// - 关闭设置（返回来源）后 `Future` 完成；页面销毁时其上各分组面板一并释放。
Future<void> openSettingsRoute(
  BuildContext context, {
  required SettingsRouteConfig config,
  SettingsGroupId? group,
  SettingsEntrySource source = SettingsEntrySource.external,
  double scrollOffset = 0,
  String? triggerLabel,
  SidebarHand hand = SidebarHand.left,
  ValueChanged<SettingsGroupId?>? onSelectedGroupChanged,
}) {
  return openSettingsPage(
    context,
    request: SettingsRequest(
      groupId: group?.id,
      source: source,
      scrollOffset: scrollOffset,
      triggerLabel: triggerLabel,
    ),
    hand: hand,
    groupContent: buildSettingsGroupContent(config),
    groupSummary: buildSettingsGroupSummary(config),
    onSelectedGroupChanged: onSelectedGroupChanged,
  );
}

/// 分组未注入依赖时的就地说明（不占位、不新建实例）。
class SettingsGroupUnavailable extends StatelessWidget {
  const SettingsGroupUnavailable({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: ShelfPalette.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: ShelfPalette.line),
      ),
      child: Text(
        message,
        style: const TextStyle(
          fontFamilyFallback: kShelfSansFallback,
          fontSize: 12,
          height: 1.5,
          color: ShelfPalette.muted,
        ),
      ),
    );
  }
}
