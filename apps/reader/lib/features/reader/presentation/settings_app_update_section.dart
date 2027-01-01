/// 应用更新组的可嵌入内容：状态展示、版本与进度信息、授权与安装动作。
///
/// 与旧的应用更新对话框共用同一套渲染与重开规则：只监听应用级
/// [AppUpdateManager]，离开页面（销毁组件）不取消下载、安装请求或自动重试；
/// 重新进入时按实际任务状态渲染，不提前报告安装成功。
///
/// 本文件同时提供对话框使用的状态内容 [AppUpdateStatusBody] 与动作按钮生成
/// 函数 [buildAppUpdateActionButtons]，以及两端共用的绑定逻辑
/// [AppUpdateSectionBinding]。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../services/app_update/app_update_manager.dart';
import '../../../services/app_update/app_update_service.dart';
import 'app_update_progress_button.dart';
import 'reader_theme.dart';

/// 把组件绑定到应用级 [AppUpdateManager] 的共用逻辑。
///
/// 对话框与设置分组内容共用同一套规则：
/// - 监听管理器变化并刷新「等待自动重试」倒计时；
/// - 首次显示或切换管理器时，仅在 [SettingsAppUpdateSection.shouldCheckOnOpen]
///   为 true 的阶段于首帧之后发起一次手动检查，避免每次打开都清掉进度或重试
///   预算；
/// - 仅「等待自动重试」阶段每秒刷新倒计时，其它阶段不保留定时器；
/// - 解绑只移除监听：不调用 cancelDownload，也不触碰管理器的其它状态。
mixin AppUpdateSectionBinding<T extends StatefulWidget> on State<T> {
  /// 当前被监听的应用更新管理器。
  AppUpdateManager get updateManager;

  Timer? _retryCountdownTimer;
  AppUpdateManager? _boundManager;

  @override
  void initState() {
    super.initState();
    bindUpdateManager(updateManager);
  }

  @override
  void dispose() {
    _cancelCountdown();
    _boundManager?.removeListener(_onUpdateManagerChanged);
    _boundManager = null;
    super.dispose();
  }

  /// 绑定或切换管理器；重新绑定后按重开规则决定是否发起检查。
  void bindUpdateManager(AppUpdateManager manager) {
    if (identical(_boundManager, manager)) {
      _syncCountdown();
      return;
    }
    _boundManager?.removeListener(_onUpdateManagerChanged);
    _boundManager = manager;
    manager.addListener(_onUpdateManagerChanged);
    if (SettingsAppUpdateSection.shouldCheckOnOpen(manager.phase)) {
      // 首帧之后再发起检查：initState 处于 build 阶段，同步 notify 会触发
      // 上层监听者（如书架页的 ListenableBuilder）在 build 期间 markNeedsBuild。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !identical(_boundManager, manager)) return;
        unawaited(manager.checkNow(manual: true));
      });
    }
    _syncCountdown();
  }

  void _onUpdateManagerChanged() {
    _syncCountdown();
  }

  void _cancelCountdown() {
    _retryCountdownTimer?.cancel();
    _retryCountdownTimer = null;
  }

  /// 仅「等待自动重试」阶段需要每秒刷新倒计时；其余阶段不保留定时器。
  void _syncCountdown() {
    final manager = _boundManager;
    if (manager == null) {
      _cancelCountdown();
      return;
    }
    final waiting = manager.phase == AppUpdateManagerPhase.retryWaiting;
    final remaining = manager.retryRemaining;
    final countdownDue =
        waiting && remaining != null && remaining > Duration.zero;
    if (!countdownDue) {
      _cancelCountdown();
      return;
    }
    _retryCountdownTimer ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final current = _boundManager;
      final next = current?.retryRemaining;
      if (current == null ||
          current.phase != AppUpdateManagerPhase.retryWaiting ||
          next == null ||
          next <= Duration.zero) {
        _cancelCountdown();
      }
      setState(() {});
    });
  }
}

/// 应用更新组的可嵌入内容（设置分组的内嵌形态）。
///
/// 只负责呈现与交互：不持有更新任务，不取消下载，不静默安装。是否显示
/// 「关闭 / 取消更新 / 知道了 / 稍后安装」等仅关闭界面的按钮，由 [onDismiss]
/// 决定；设置分组内嵌时传 `null`，只保留检查、下载、授权与安装动作。
class SettingsAppUpdateSection extends StatefulWidget {
  const SettingsAppUpdateSection({
    super.key,
    required this.manager,
    this.onDismiss,
    this.showSummary = true,
  });

  /// 应用级更新管理器；组件只监听，任务状态由管理器持有。
  final AppUpdateManager manager;

  /// 提供时额外渲染「关闭 / 取消更新 / 知道了 / 稍后安装」等仅关闭界面的
  /// 按钮；为 `null` 时省略它们，只保留检查、下载、授权与安装动作。
  final VoidCallback? onDismiss;

  /// 是否渲染卡片标题与「仅更新阅读 App 本身」的说明。
  final bool showSummary;

  static const ValueKey<String> sectionKey = ValueKey<String>(
    'settings-app-update-section',
  );
  static const ValueKey<String> titleKey = ValueKey<String>(
    'settings-app-update-title',
  );
  static const ValueKey<String> downloadButtonKey = ValueKey<String>(
    'app-update-download-button',
  );
  static const ValueKey<String> reopenDownloadButtonKey = ValueKey<String>(
    'app-update-reopen-download-button',
  );
  static const ValueKey<String> openReleasePageButtonKey = ValueKey<String>(
    'app-update-open-release-page-button',
  );
  static const ValueKey<String> cancelButtonKey = ValueKey<String>(
    'app-update-cancel-button',
  );
  static const ValueKey<String> installButtonKey = ValueKey<String>(
    'app-update-install-button',
  );
  static const ValueKey<String> continueInstallButtonKey = ValueKey<String>(
    'app-update-continue-install-button',
  );
  static const ValueKey<String> openSettingsButtonKey = ValueKey<String>(
    'app-update-open-settings-button',
  );
  static const ValueKey<String> retryButtonKey = ValueKey<String>(
    'app-update-retry-button',
  );
  static const ValueKey<String> retryCountdownKey = ValueKey<String>(
    'app-update-retry-countdown',
  );
  static const ValueKey<String> progressLabelKey = ValueKey<String>(
    'app-update-progress-label',
  );
  static const ValueKey<String> errorKey = ValueKey<String>('app-update-error');

  /// 打开（或重新进入）时是否需要主动发起一次手动检查。
  ///
  /// 只有尚无检查结果或结果已失效的阶段才重查：[idle]、[upToDate]、
  /// [cancelled]。[failed] 不自动重查：保留失败原因与已消耗的重试预算，
  /// 由用户点击「重试」显式重试。发现新版本、正在下载/校验、待安装、
  /// 安装授权、等待自动重试、已打开发布页等阶段保持现状，避免每次打开都
  /// 清掉进度或重试预算。
  static bool shouldCheckOnOpen(AppUpdateManagerPhase phase) {
    return switch (phase) {
      AppUpdateManagerPhase.idle ||
      AppUpdateManagerPhase.upToDate ||
      AppUpdateManagerPhase.cancelled => true,
      AppUpdateManagerPhase.checking ||
      AppUpdateManagerPhase.available ||
      AppUpdateManagerPhase.downloading ||
      AppUpdateManagerPhase.verifying ||
      AppUpdateManagerPhase.readyToInstall ||
      AppUpdateManagerPhase.installing ||
      AppUpdateManagerPhase.permissionRequired ||
      AppUpdateManagerPhase.installerOpened ||
      AppUpdateManagerPhase.restarting ||
      AppUpdateManagerPhase.retryWaiting ||
      AppUpdateManagerPhase.failed ||
      AppUpdateManagerPhase.openingReleasePage ||
      AppUpdateManagerPhase.releasePageOpened => false,
    };
  }

  @override
  State<SettingsAppUpdateSection> createState() =>
      _SettingsAppUpdateSectionState();
}

class _SettingsAppUpdateSectionState extends State<SettingsAppUpdateSection>
    with AppUpdateSectionBinding<SettingsAppUpdateSection> {
  @override
  AppUpdateManager get updateManager => widget.manager;

  @override
  void didUpdateWidget(covariant SettingsAppUpdateSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.manager != widget.manager) {
      bindUpdateManager(widget.manager);
    }
  }

  @override
  Widget build(BuildContext context) {
    final manager = widget.manager;
    return Container(
      key: SettingsAppUpdateSection.sectionKey,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: ShelfPalette.surfaceHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ShelfPalette.line),
      ),
      child: ListenableBuilder(
        listenable: manager,
        builder: (context, _) {
          final actions = buildAppUpdateActionButtons(
            manager,
            onDismiss: widget.onDismiss,
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.showSummary) ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: ShelfPalette.accent.withValues(alpha: 0.13),
                        border: Border.all(
                          color: ShelfPalette.accent.withValues(alpha: 0.36),
                        ),
                      ),
                      child: const Icon(
                        Icons.system_update_alt_rounded,
                        size: 17,
                        color: ShelfPalette.accent,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            '应用更新',
                            key: SettingsAppUpdateSection.titleKey,
                            style: TextStyle(
                              fontFamilyFallback: kReaderSerifFallback,
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: ShelfPalette.text,
                              letterSpacing: 0.2,
                            ),
                          ),
                          const SizedBox(height: 2),
                          const Text(
                            '仅更新阅读 App 本身，与 AI 助手（dsh）的更新分开。',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: ShelfPalette.muted,
                              height: 1.45,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              AppUpdateStatusBody(manager: manager),
              if (actions.isNotEmpty) ...[
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 10),
                  child: Divider(
                    height: 1,
                    thickness: 1,
                    color: ShelfPalette.line,
                  ),
                ),
                Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: actions,
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// 应用更新状态内容（不含动作按钮）：按阶段展示标题、说明、版本信息、
/// 下载进度与失败原因。
class AppUpdateStatusBody extends StatelessWidget {
  const AppUpdateStatusBody({super.key, required this.manager});

  final AppUpdateManager manager;

  @override
  Widget build(BuildContext context) {
    final m = manager;
    final platform = m.platform;
    final android = platform == AppUpdatePlatform.android;
    final desktopReplace =
        platform.installMethod == AppUpdateInstallMethod.desktopReplace;

    switch (m.phase) {
      case AppUpdateManagerPhase.idle:
      case AppUpdateManagerPhase.checking:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _StatusLine(
              leading: _Spinner(),
              title: '正在检查应用更新…',
              subtitle: '检查只读取官方发布信息，不会自动下载或安装。',
            ),
            const SizedBox(height: 14),
            _InfoCard(
              rows: [
                _InfoData(
                  label: '当前版本',
                  value: _versionLabel(m.currentVersion, fallback: '读取中…'),
                ),
              ],
            ),
          ],
        );

      case AppUpdateManagerPhase.upToDate:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _StatusLine(
              leading: _PhaseIcon(
                icon: Icons.check_circle_rounded,
                color: ShelfPalette.celadon,
              ),
              title: '已是最新版本',
              titleColor: ShelfPalette.celadon,
              subtitle: '当前安装的阅读 App 已是最新版本，无需更新。',
            ),
            const SizedBox(height: 14),
            _InfoCard(
              rows: [
                _InfoData(
                  label: '当前版本',
                  value: _versionLabel(m.currentVersion),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const _HintText('AI 助手（dsh）的运行时版本不在这里显示，请在 AI 助手面板中单独检查。'),
          ],
        );

      case AppUpdateManagerPhase.available:
      case AppUpdateManagerPhase.cancelled:
        final rel = m.release;
        final cancelled = m.phase == AppUpdateManagerPhase.cancelled;
        final subtitle = switch (platform) {
          AppUpdatePlatform.android => '下载完成后会校验安装包，再由你手动确认安装；不会自动下载或安装。',
          AppUpdatePlatform.ios => '将打开官方发布页，用浏览器查看并下载安装包；不会自动下载或安装。',
          AppUpdatePlatform.windows ||
          AppUpdatePlatform.macos ||
          AppUpdatePlatform.linux =>
            '下载并校验完成后，再由你在应用内确认安装；安装时会退出应用、替换当前版本并自动重启。',
        };
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _StatusLine(
              leading: _PhaseIcon(
                icon: cancelled
                    ? Icons.cancel_rounded
                    : Icons.system_update_alt_rounded,
                color: cancelled ? ShelfPalette.muted : ShelfPalette.accent,
              ),
              title: cancelled ? '已取消下载' : '发现新版本',
              titleColor: cancelled ? ShelfPalette.text : ShelfPalette.accent,
              subtitle: cancelled ? '当前版本未受影响；需要时可重新下载更新。' : subtitle,
            ),
            const SizedBox(height: 14),
            _InfoCard(
              rows: [
                _InfoData(
                  label: '当前版本',
                  value: _versionLabel(m.currentVersion),
                ),
                const SizedBox(height: 10),
                _InfoData(
                  label: '新版本',
                  value: rel == null ? '—' : _versionLabel(rel.version),
                  emphasize: true,
                ),
                if (rel != null && !cancelled && platform.hasInAppAsset) ...[
                  const SizedBox(height: 10),
                  _InfoData(
                    label: android ? '安装包大小' : '压缩包大小',
                    value: _formatBytes(rel.sizeBytes),
                  ),
                ],
              ],
            ),
            if (cancelled) ...[
              const SizedBox(height: 12),
              const _HintText('已取消下载，需要时可重新点击下载。'),
            ],
          ],
        );

      case AppUpdateManagerPhase.downloading:
        return _DownloadBody(manager: m, verifying: false);

      case AppUpdateManagerPhase.verifying:
        return _DownloadBody(manager: m, verifying: true);

      case AppUpdateManagerPhase.readyToInstall:
        final rel = m.release;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _StatusLine(
              leading: const _PhaseIcon(
                icon: Icons.verified_rounded,
                color: ShelfPalette.celadon,
              ),
              title: '下载完成，已校验通过',
              titleColor: ShelfPalette.celadon,
              subtitle: desktopReplace
                  ? '点击「安装更新」后将退出本应用，由替换脚本替换当前版本并自动重启。'
                  : '点击「安装更新」后由系统安装界面确认；本应用不会静默安装。',
            ),
            const SizedBox(height: 14),
            _InfoCard(
              rows: [
                _InfoData(
                  label: '当前版本',
                  value: _versionLabel(m.currentVersion),
                ),
                const SizedBox(height: 10),
                _InfoData(
                  label: '新版本',
                  value: rel == null ? '—' : _versionLabel(rel.version),
                  emphasize: true,
                ),
              ],
            ),
          ],
        );

      case AppUpdateManagerPhase.installing:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _StatusLine(
              leading: const _Spinner(),
              title: '正在请求系统安装…',
              subtitle: desktopReplace
                  ? '正在准备退出并替换当前版本，请稍候。'
                  : '如系统弹出安装确认界面，请按提示操作。',
            ),
          ],
        );

      case AppUpdateManagerPhase.permissionRequired:
        final rel = m.release;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _StatusLine(
              leading: _PhaseIcon(
                icon: Icons.lock_rounded,
                color: ShelfPalette.accent,
              ),
              title: '需要允许安装未知应用',
              titleColor: ShelfPalette.accent,
              subtitle: '系统要求先授予「安装未知应用」权限才能继续。请点击「去设置」，在系统设置里为阅读开启该权限。',
            ),
            const SizedBox(height: 14),
            _HintText(
              m.settingsRequested
                  ? '请在系统设置中开启权限后回到这里，点击「继续安装」。'
                  : '本应用不会自行跳转或修改系统权限；授权后回到这里继续安装。',
            ),
            if (m.errorMessage != null) ...[
              const SizedBox(height: 12),
              _ErrorBox(message: m.errorMessage!),
            ],
            const SizedBox(height: 12),
            _InfoCard(
              rows: [
                _InfoData(
                  label: '待安装版本',
                  value: rel == null ? '—' : _versionLabel(rel.version),
                  emphasize: true,
                ),
              ],
            ),
          ],
        );

      case AppUpdateManagerPhase.installerOpened:
        final rel = m.release;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _StatusLine(
              leading: _PhaseIcon(
                icon: Icons.check_circle_rounded,
                color: ShelfPalette.celadon,
              ),
              title: '已交给系统确认',
              titleColor: ShelfPalette.celadon,
              subtitle: '安装请求已交给系统安装界面，请在弹出的系统窗口里完成或取消。若已取消系统安装，可点击「重新安装」再试一次。',
            ),
            const SizedBox(height: 14),
            _InfoCard(
              rows: [
                _InfoData(
                  label: '新版本',
                  value: rel == null ? '—' : _versionLabel(rel.version),
                  emphasize: true,
                ),
              ],
            ),
            const SizedBox(height: 12),
            const _HintText('本应用无法得知系统安装是否完成；只有系统界面能确认最终结果。'),
          ],
        );

      case AppUpdateManagerPhase.restarting:
        final rel = m.release;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _StatusLine(
              leading: const _Spinner(),
              title: '正在重启应用…',
              subtitle: desktopReplace
                  ? '应用即将退出，由替换脚本完成更新替换并重新启动。'
                  : '更新已安装完成，应用会自动重启以生效。',
            ),
            if (rel != null) ...[
              const SizedBox(height: 14),
              _InfoCard(
                rows: [
                  _InfoData(
                    label: '新版本',
                    value: _versionLabel(rel.version),
                    emphasize: true,
                  ),
                ],
              ),
            ],
          ],
        );

      case AppUpdateManagerPhase.retryWaiting:
        final rel = m.release;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _StatusLine(
              leading: const _PhaseIcon(
                icon: Icons.hourglass_top_rounded,
                color: ShelfPalette.accent,
              ),
              title: '操作没有完成，等待自动重试',
              titleColor: ShelfPalette.accent,
              subtitle: _retrySubtitle(m),
            ),
            const SizedBox(height: 12),
            _ErrorBox(message: m.errorMessage ?? '更新没有完成，请稍后重试。'),
            const SizedBox(height: 12),
            Text(
              _countdownText(m),
              key: SettingsAppUpdateSection.retryCountdownKey,
              style: const TextStyle(
                color: ShelfPalette.accent,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                height: 1.45,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 12),
            _InfoCard(
              rows: [
                _InfoData(
                  label: '当前版本',
                  value: _versionLabel(m.currentVersion),
                ),
                if (rel != null) ...[
                  const SizedBox(height: 10),
                  _InfoData(
                    label: '新版本',
                    value: _versionLabel(rel.version),
                    emphasize: true,
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),
            const _HintText('等待期间无需停留在此窗口，关闭后仍会自动重试；也可以点击「立即重试」。'),
          ],
        );

      case AppUpdateManagerPhase.openingReleasePage:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _StatusLine(
              leading: const _Spinner(),
              title: '正在打开发布页面…',
              subtitle: android ? '随后会在浏览器中打开发布页。' : '随后会在浏览器中打开官方发布页。',
            ),
          ],
        );

      case AppUpdateManagerPhase.releasePageOpened:
        final rel = m.release;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _StatusLine(
              leading: _PhaseIcon(
                icon: Icons.open_in_new_rounded,
                color: ShelfPalette.celadon,
              ),
              title: '已请求打开发布页面',
              titleColor: ShelfPalette.celadon,
              subtitle: '请在浏览器中查看发布页并下载安装包。若浏览器没有打开，可点击「再次打开下载页」。',
            ),
            const SizedBox(height: 14),
            _InfoCard(
              rows: [
                _InfoData(
                  label: '新版本',
                  value: rel == null ? '—' : _versionLabel(rel.version),
                  emphasize: true,
                ),
              ],
            ),
          ],
        );

      case AppUpdateManagerPhase.failed:
        final rel = m.release;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _StatusLine(
              leading: _PhaseIcon(
                icon: Icons.error_outline_rounded,
                color: ShelfPalette.danger,
              ),
              title: '操作没有完成',
              titleColor: ShelfPalette.danger,
            ),
            const SizedBox(height: 12),
            _ErrorBox(message: m.errorMessage ?? '更新没有完成，请稍后重试。'),
            const SizedBox(height: 12),
            _InfoCard(
              rows: [
                _InfoData(
                  label: '当前版本',
                  value: _versionLabel(m.currentVersion),
                ),
                if (rel != null) ...[
                  const SizedBox(height: 10),
                  _InfoData(
                    label: '新版本',
                    value: _versionLabel(rel.version),
                    emphasize: true,
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),
            const _HintText('当前已安装的版本未受影响，可点击「重试」再试一次。'),
          ],
        );
    }
  }
}

/// 按当前阶段生成应用更新动作按钮。
///
/// [onDismiss] 为 `null`（设置分组内嵌）时省略「关闭 / 取消更新 / 知道了 /
/// 稍后安装」等仅关闭界面的按钮，其余动作（检查、下载、取消下载、授权、继续
/// 安装、重新安装、立即重试、再次打开下载页、重试）与对话框完全一致。
List<Widget> buildAppUpdateActionButtons(
  AppUpdateManager m, {
  VoidCallback? onDismiss,
}) {
  final platform = m.platform;
  final buttons = <Widget>[];
  final dismiss = onDismiss;

  switch (m.phase) {
    case AppUpdateManagerPhase.idle:
    case AppUpdateManagerPhase.checking:
      if (dismiss != null) {
        buttons.add(
          TextButton(
            style: appUpdateActionButtonStyle(),
            onPressed: dismiss,
            child: const Text('关闭'),
          ),
        );
      }

    case AppUpdateManagerPhase.upToDate:
      buttons.add(
        OutlinedButton.icon(
          style: appUpdateActionButtonStyle(),
          onPressed: m.isBusy
              ? null
              : () => unawaited(m.checkNow(manual: true)),
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('重新检查'),
        ),
      );
      if (dismiss != null) {
        buttons.add(
          FilledButton.icon(
            style: appUpdateActionButtonStyle(),
            onPressed: dismiss,
            icon: const Icon(Icons.check_rounded, size: 18),
            label: const Text('知道了'),
          ),
        );
      }

    case AppUpdateManagerPhase.available:
    case AppUpdateManagerPhase.cancelled:
      if (dismiss != null) {
        buttons.add(
          TextButton(
            style: appUpdateActionButtonStyle(),
            onPressed: dismiss,
            child: const Text('取消更新'),
          ),
        );
      }
      if (platform.hasInAppAsset) {
        // Android 与桌面（desktopReplace）都走应用内下载：下载 → 校验 → 完成。
        buttons.add(
          AppUpdateProgressButton(
            key: SettingsAppUpdateSection.downloadButtonKey,
            phase: AppUpdateProgressButtonPhase.ready,
            onPressed: m.isBusy ? null : () => unawaited(m.download()),
          ),
        );
      } else {
        // 仅 iOS（externalReleasePage）没有应用内资产，改为打开发布页。
        buttons.add(
          FilledButton.icon(
            style: appUpdateActionButtonStyle(),
            key: SettingsAppUpdateSection.openReleasePageButtonKey,
            onPressed: m.isBusy ? null : () => unawaited(m.openReleasePage()),
            icon: const Icon(Icons.open_in_new_rounded, size: 18),
            label: const Text('打开发布页'),
          ),
        );
      }

    case AppUpdateManagerPhase.downloading:
      if (dismiss != null) {
        buttons.add(
          TextButton(
            style: appUpdateActionButtonStyle(),
            onPressed: dismiss,
            child: const Text('关闭'),
          ),
        );
      }
      buttons.add(
        OutlinedButton.icon(
          style: appUpdateActionButtonStyle(),
          key: SettingsAppUpdateSection.cancelButtonKey,
          onPressed: () => unawaited(m.cancelDownload()),
          icon: const Icon(Icons.close_rounded, size: 18),
          label: const Text('取消下载'),
        ),
      );
      buttons.add(
        AppUpdateProgressButton(
          key: SettingsAppUpdateSection.downloadButtonKey,
          phase: AppUpdateProgressButtonPhase.downloading,
          progress: m.progress,
          onPressed: null,
        ),
      );

    case AppUpdateManagerPhase.verifying:
      if (dismiss != null) {
        buttons.add(
          TextButton(
            style: appUpdateActionButtonStyle(),
            onPressed: dismiss,
            child: const Text('关闭'),
          ),
        );
      }
      buttons.add(
        OutlinedButton.icon(
          style: appUpdateActionButtonStyle(),
          key: SettingsAppUpdateSection.cancelButtonKey,
          onPressed: () => unawaited(m.cancelDownload()),
          icon: const Icon(Icons.close_rounded, size: 18),
          label: const Text('取消下载'),
        ),
      );
      buttons.add(
        const AppUpdateProgressButton(
          key: SettingsAppUpdateSection.downloadButtonKey,
          phase: AppUpdateProgressButtonPhase.verifying,
          onPressed: null,
        ),
      );

    case AppUpdateManagerPhase.readyToInstall:
      if (dismiss != null) {
        buttons.add(
          TextButton(
            style: appUpdateActionButtonStyle(),
            onPressed: dismiss,
            child: const Text('稍后安装'),
          ),
        );
      }
      buttons.add(
        const AppUpdateProgressButton(
          key: SettingsAppUpdateSection.downloadButtonKey,
          phase: AppUpdateProgressButtonPhase.completed,
          onPressed: null,
        ),
      );
      buttons.add(
        FilledButton.icon(
          style: appUpdateActionButtonStyle(),
          key: SettingsAppUpdateSection.installButtonKey,
          onPressed: m.isBusy ? null : () => unawaited(m.install()),
          icon: const Icon(Icons.system_update_alt_rounded, size: 18),
          label: const Text('安装更新'),
        ),
      );

    case AppUpdateManagerPhase.installing:
      if (dismiss != null) {
        buttons.add(
          TextButton(
            style: appUpdateActionButtonStyle(),
            onPressed: dismiss,
            child: const Text('关闭'),
          ),
        );
      }
      buttons.add(
        FilledButton.icon(
          style: appUpdateActionButtonStyle(),
          onPressed: null,
          icon: const _ButtonSpinner(),
          label: const Text('正在请求安装…'),
        ),
      );

    case AppUpdateManagerPhase.permissionRequired:
      if (dismiss != null) {
        buttons.add(
          TextButton(
            style: appUpdateActionButtonStyle(),
            onPressed: dismiss,
            child: const Text('关闭'),
          ),
        );
      }
      if (!m.settingsRequested) {
        buttons.add(
          FilledButton.icon(
            style: appUpdateActionButtonStyle(),
            key: SettingsAppUpdateSection.openSettingsButtonKey,
            onPressed: m.openingSettings
                ? null
                : () => unawaited(m.openInstallSettings()),
            icon: m.openingSettings
                ? const _ButtonSpinner()
                : const Icon(Icons.settings_rounded, size: 18),
            label: Text(m.openingSettings ? '正在打开设置…' : '去设置'),
          ),
        );
      } else {
        buttons.add(
          OutlinedButton.icon(
            style: appUpdateActionButtonStyle(),
            key: SettingsAppUpdateSection.openSettingsButtonKey,
            onPressed: m.openingSettings
                ? null
                : () => unawaited(m.openInstallSettings()),
            icon: m.openingSettings
                ? const _ButtonSpinner(color: ShelfPalette.text)
                : const Icon(Icons.settings_rounded, size: 18),
            label: const Text('重新打开设置'),
          ),
        );
        buttons.add(
          FilledButton.icon(
            style: appUpdateActionButtonStyle(),
            key: SettingsAppUpdateSection.continueInstallButtonKey,
            onPressed: m.isBusy ? null : () => unawaited(m.install()),
            icon: const Icon(Icons.system_update_alt_rounded, size: 18),
            label: const Text('继续安装'),
          ),
        );
      }

    case AppUpdateManagerPhase.installerOpened:
      if (dismiss != null) {
        buttons.add(
          TextButton(
            style: appUpdateActionButtonStyle(),
            onPressed: dismiss,
            child: const Text('关闭'),
          ),
        );
      }
      buttons.add(
        FilledButton.icon(
          style: appUpdateActionButtonStyle(),
          key: SettingsAppUpdateSection.installButtonKey,
          onPressed: m.isBusy ? null : () => unawaited(m.install()),
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('重新安装'),
        ),
      );

    case AppUpdateManagerPhase.restarting:
      if (dismiss != null) {
        buttons.add(
          TextButton(
            style: appUpdateActionButtonStyle(),
            onPressed: dismiss,
            child: const Text('关闭'),
          ),
        );
      }

    case AppUpdateManagerPhase.retryWaiting:
      if (dismiss != null) {
        buttons.add(
          TextButton(
            style: appUpdateActionButtonStyle(),
            onPressed: dismiss,
            child: const Text('关闭'),
          ),
        );
      }
      if (m.pendingOperation == AppUpdateOperation.download) {
        buttons.add(
          OutlinedButton.icon(
            style: appUpdateActionButtonStyle(),
            key: SettingsAppUpdateSection.cancelButtonKey,
            onPressed: () => unawaited(m.cancelDownload()),
            icon: const Icon(Icons.close_rounded, size: 18),
            label: const Text('取消下载'),
          ),
        );
      }
      buttons.add(
        FilledButton.icon(
          style: appUpdateActionButtonStyle(),
          key: SettingsAppUpdateSection.retryButtonKey,
          onPressed: () => unawaited(m.retryNow()),
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('立即重试'),
        ),
      );

    case AppUpdateManagerPhase.openingReleasePage:
      if (dismiss != null) {
        buttons.add(
          TextButton(
            style: appUpdateActionButtonStyle(),
            onPressed: dismiss,
            child: const Text('关闭'),
          ),
        );
      }

    case AppUpdateManagerPhase.releasePageOpened:
      if (dismiss != null) {
        buttons.add(
          TextButton(
            style: appUpdateActionButtonStyle(),
            onPressed: dismiss,
            child: const Text('关闭'),
          ),
        );
      }
      buttons.add(
        OutlinedButton.icon(
          style: appUpdateActionButtonStyle(),
          key: SettingsAppUpdateSection.reopenDownloadButtonKey,
          onPressed: m.isBusy ? null : () => unawaited(m.openReleasePage()),
          icon: const Icon(Icons.open_in_new_rounded, size: 18),
          label: const Text('再次打开下载页'),
        ),
      );

    case AppUpdateManagerPhase.failed:
      if (dismiss != null) {
        buttons.add(
          TextButton(
            style: appUpdateActionButtonStyle(),
            onPressed: dismiss,
            child: const Text('关闭'),
          ),
        );
      }
      buttons.add(
        FilledButton.icon(
          style: appUpdateActionButtonStyle(),
          key: SettingsAppUpdateSection.retryButtonKey,
          onPressed: () => unawaited(m.retryNow()),
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('重试'),
        ),
      );
  }
  return buttons;
}

/// 「等待自动重试」的说明：按失败的操作区分提示。
String _retrySubtitle(AppUpdateManager m) {
  return switch (m.pendingOperation) {
    AppUpdateOperation.download => '下载被中断，将自动重试；已下载的数据会尽量保留。',
    AppUpdateOperation.install => '系统安装请求没有成功，将自动重试；也可以立即重试。',
    AppUpdateOperation.openDownload ||
    AppUpdateOperation.openReleasePage => '打开网页没有成功，将自动重试；也可以立即重试。',
    AppUpdateOperation.check || null => '检查更新没有成功，将自动重试；也可以立即重试。',
  };
}

/// 倒计时文案：`重试第 n/3 次，x 秒后`；已到期显示「即将重试」。
String _countdownText(AppUpdateManager m) {
  final remaining = m.retryRemaining;
  final seconds = remaining == null
      ? 0
      : (remaining.inMilliseconds / 1000).ceil();
  final attempt = '重试第 ${m.retryCount}/${m.maxRetries} 次';
  return seconds > 0 ? '$attempt，$seconds 秒后' : '$attempt，即将重试';
}

/// 版本展示：`1.3.0（build 130）`；没有 build 号时只显示版本名。
String _versionLabel(AppVersion? version, {String fallback = '—'}) {
  if (version == null) return fallback;
  final build = version.build;
  return build == null ? version.version : '${version.version}（build $build）';
}

/// 字节数转成易读的 MB / KB / B。
String _formatBytes(int bytes) {
  if (bytes <= 0) return '大小未知';
  const kib = 1024;
  const mib = kib * 1024;
  if (bytes >= mib) return '${(bytes / mib).toStringAsFixed(1)} MB';
  if (bytes >= kib) return '${(bytes / kib).toStringAsFixed(0)} KB';
  return '$bytes B';
}

class _DownloadBody extends StatelessWidget {
  const _DownloadBody({required this.manager, required this.verifying});

  final AppUpdateManager manager;
  final bool verifying;

  @override
  Widget build(BuildContext context) {
    final total = manager.totalBytes;
    final received = manager.bytesReceived;
    final unknownTotal = total <= 0;
    final fraction = verifying
        ? 1.0
        : unknownTotal
        ? 0.0
        : (received / total).clamp(0.0, 1.0).toDouble();
    final percent = (fraction * 100).round();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _StatusLine(
          leading: const _Spinner(),
          title: verifying ? '正在校验下载内容…' : '正在下载并校验更新…',
          subtitle: verifying
              ? '下载已完成，正在校验安装包；校验通过后才能安装。'
              : '下载过程可随时取消；关闭此窗口不会停止下载。',
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: ShelfPalette.bgDeep.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: ShelfPalette.line),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      verifying ? '校验中' : (unknownTotal ? '正在下载…' : '已下载'),
                      style: const TextStyle(
                        color: ShelfPalette.muted,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  if (verifying || !unknownTotal)
                    Text(
                      verifying ? '校验中' : '$percent%',
                      key: SettingsAppUpdateSection.progressLabelKey,
                      style: const TextStyle(
                        color: ShelfPalette.accent,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        height: 1.1,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: verifying ? 1 : (unknownTotal ? null : fraction),
                  minHeight: 8,
                  color: ShelfPalette.accent,
                  backgroundColor: ShelfPalette.surfaceHighest,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                unknownTotal
                    ? '正在接收更新数据…'
                    : '${_formatBytes(received)} / ${_formatBytes(total)}',
                style: const TextStyle(
                  color: ShelfPalette.muted,
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        const _HintText('校验完成前不会开始安装；如果校验失败，会保留当前版本并提示重试。'),
      ],
    );
  }
}

class _Spinner extends StatelessWidget {
  const _Spinner();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      width: 18,
      height: 18,
      child: CircularProgressIndicator(
        strokeWidth: 2.2,
        color: ShelfPalette.accent,
      ),
    );
  }
}

class _ButtonSpinner extends StatelessWidget {
  const _ButtonSpinner({this.color = ShelfPalette.onAccent});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 15,
      height: 15,
      child: CircularProgressIndicator(strokeWidth: 2, color: color),
    );
  }
}

class _PhaseIcon extends StatelessWidget {
  const _PhaseIcon({required this.icon, required this.color});

  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color.withValues(alpha: 0.12),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Icon(icon, size: 18, color: color),
    );
  }
}

class _StatusLine extends StatelessWidget {
  const _StatusLine({
    required this.leading,
    required this.title,
    this.subtitle,
    this.titleColor = ShelfPalette.text,
  });

  final Widget leading;
  final String title;
  final String? subtitle;
  final Color titleColor;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(padding: const EdgeInsets.only(top: 3), child: leading),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: titleColor,
                  height: 1.4,
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 4),
                Text(
                  subtitle!,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: ShelfPalette.muted,
                    height: 1.55,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _InfoCard extends StatelessWidget {
  const _InfoCard({required this.rows});

  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ShelfPalette.bgDeep.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: ShelfPalette.line),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: rows,
      ),
    );
  }
}

class _InfoData extends StatelessWidget {
  const _InfoData({
    required this.label,
    required this.value,
    this.emphasize = false,
  });

  final String label;
  final String value;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            color: ShelfPalette.muted,
            fontSize: 12,
            height: 1.5,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: TextStyle(
              color: emphasize ? ShelfPalette.accent : ShelfPalette.text,
              fontSize: 13.5,
              fontWeight: emphasize ? FontWeight.w700 : FontWeight.w500,
              height: 1.45,
            ),
          ),
        ),
      ],
    );
  }
}

class _HintText extends StatelessWidget {
  const _HintText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(
        color: ShelfPalette.muted,
        fontSize: 12,
        height: 1.55,
      ),
    );
  }
}

class _ErrorBox extends StatelessWidget {
  const _ErrorBox({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: SettingsAppUpdateSection.errorKey,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: ShelfPalette.danger.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: ShelfPalette.danger.withValues(alpha: 0.38)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(
              Icons.error_outline_rounded,
              size: 17,
              color: ShelfPalette.danger,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: ShelfPalette.danger,
                fontSize: 13,
                fontWeight: FontWeight.w600,
                height: 1.45,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
