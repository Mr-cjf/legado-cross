import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../services/app_update/app_update_manager.dart';
import '../../../services/app_update/app_update_service.dart';
import 'app_update_progress_button.dart';
import 'reader_theme.dart';

/// 弹出阅读 App 更新对话框。
///
/// 对话框只监听应用级 [AppUpdateManager]，自身不持有更新状态；关闭对话框只关
/// 界面，不会停止正在进行的下载、安装请求或自动重试。
Future<void> showAppUpdateDialog(
  BuildContext context, {
  required AppUpdateManager manager,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => AppUpdateDialog(manager: manager),
  );
}

/// 阅读 App 自身的更新对话框（与 AI 助手 dsh 的更新分开）。
class AppUpdateDialog extends StatefulWidget {
  const AppUpdateDialog({super.key, required this.manager});

  final AppUpdateManager manager;

  static const ValueKey<String> dialogKey = ValueKey<String>(
    'app-update-dialog',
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

  /// 打开对话框时是否需要主动发起一次手动检查。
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
  State<AppUpdateDialog> createState() => _AppUpdateDialogState();
}

class _AppUpdateDialogState extends State<AppUpdateDialog> {
  Timer? _countdownTimer;

  AppUpdateManager get _manager => widget.manager;

  @override
  void initState() {
    super.initState();
    _manager.addListener(_onManagerChanged);
    if (AppUpdateDialog.shouldCheckOnOpen(_manager.phase)) {
      // 首帧之后再发起检查：initState 处于 build 阶段，同步 notify 会触发
      // 上层监听者（如书架页的 ListenableBuilder）在 build 期间 markNeedsBuild。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(_manager.checkNow(manual: true));
      });
    }
    _syncCountdown();
  }

  @override
  void didUpdateWidget(covariant AppUpdateDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.manager != widget.manager) {
      oldWidget.manager.removeListener(_onManagerChanged);
      widget.manager.addListener(_onManagerChanged);
      final manager = widget.manager;
      if (AppUpdateDialog.shouldCheckOnOpen(manager.phase)) {
        // 与 initState 一致：首帧之后再发起检查，避免在 build 阶段同步 notify。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || widget.manager != manager) return;
          unawaited(manager.checkNow(manual: true));
        });
      }
      _syncCountdown();
    }
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    _manager.removeListener(_onManagerChanged);
    super.dispose();
  }

  void _onManagerChanged() {
    _syncCountdown();
  }

  /// 仅「等待自动重试」阶段需要每秒刷新倒计时；其余阶段不保留定时器。
  void _syncCountdown() {
    final waiting = _manager.phase == AppUpdateManagerPhase.retryWaiting;
    final remaining = _manager.retryRemaining;
    final countdownDue = waiting && remaining != null && remaining > Duration.zero;
    if (!countdownDue) {
      _countdownTimer?.cancel();
      _countdownTimer = null;
      return;
    }
    _countdownTimer ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final next = _manager.retryRemaining;
      if (_manager.phase != AppUpdateManagerPhase.retryWaiting ||
          next == null ||
          next <= Duration.zero) {
        _countdownTimer?.cancel();
        _countdownTimer = null;
      }
      setState(() {});
    });
  }

  /// 关闭只关界面：不调用 cancelDownload，也不触碰 manager 的其他状态。
  void _close() {
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 520,
          maxHeight: media.size.height * 0.86,
        ),
        child: Container(
          key: AppUpdateDialog.dialogKey,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: ShelfPalette.surface,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: ShelfPalette.line),
            boxShadow: const [
              BoxShadow(
                color: Color(0x80000000),
                blurRadius: 42,
                offset: Offset(0, 18),
              ),
            ],
          ),
          child: ListenableBuilder(
            listenable: _manager,
            builder: (context, _) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildHeader(),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(22, 4, 22, 20),
                      child: _buildBody(_manager),
                    ),
                  ),
                  _buildFooter(_manager),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 18, 10, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: ShelfPalette.accent.withValues(alpha: 0.13),
              border: Border.all(
                color: ShelfPalette.accent.withValues(alpha: 0.36),
              ),
            ),
            child: const Icon(
              Icons.system_update_alt_rounded,
              size: 20,
              color: ShelfPalette.accent,
            ),
          ),
          const SizedBox(width: 12),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '阅读应用更新',
                  style: TextStyle(
                    fontFamilyFallback: kReaderSerifFallback,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: ShelfPalette.text,
                    letterSpacing: 0.2,
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  '仅更新阅读 App 本身，与 AI 助手（dsh）的更新分开。',
                  style: TextStyle(
                    fontSize: 12,
                    color: ShelfPalette.muted,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '关闭',
            onPressed: _close,
            icon: const Icon(
              Icons.close_rounded,
              size: 21,
              color: ShelfPalette.muted,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(AppUpdateManager m) {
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
          AppUpdatePlatform.android =>
            '下载完成后会校验安装包，再由你手动确认安装；不会自动下载或安装。',
          AppUpdatePlatform.ios =>
            '将打开官方发布页，用浏览器查看并下载安装包；不会自动下载或安装。',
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
              key: AppUpdateDialog.retryCountdownKey,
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
              subtitle: android
                  ? '随后会在浏览器中打开发布页。'
                  : '随后会在浏览器中打开官方发布页。',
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

  Widget _buildFooter(AppUpdateManager m) {
    final platform = m.platform;
    final buttons = <Widget>[];

    switch (m.phase) {
      case AppUpdateManagerPhase.idle:
      case AppUpdateManagerPhase.checking:
        buttons.add(TextButton(onPressed: _close, child: const Text('关闭')));

      case AppUpdateManagerPhase.upToDate:
        buttons.add(
          OutlinedButton.icon(
            onPressed: m.isBusy
                ? null
                : () => unawaited(m.checkNow(manual: true)),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('重新检查'),
          ),
        );
        buttons.add(
          FilledButton.icon(
            onPressed: _close,
            icon: const Icon(Icons.check_rounded, size: 18),
            label: const Text('知道了'),
          ),
        );

      case AppUpdateManagerPhase.available:
      case AppUpdateManagerPhase.cancelled:
        buttons.add(TextButton(onPressed: _close, child: const Text('取消更新')));
        if (platform.hasInAppAsset) {
          // Android 与桌面（desktopReplace）都走应用内下载：下载 → 校验 → 完成。
          buttons.add(
            AppUpdateProgressButton(
              key: AppUpdateDialog.downloadButtonKey,
              phase: AppUpdateProgressButtonPhase.ready,
              onPressed: m.isBusy ? null : () => unawaited(m.download()),
            ),
          );
        } else {
          // 仅 iOS（externalReleasePage）没有应用内资产，改为打开发布页。
          buttons.add(
            FilledButton.icon(
              key: AppUpdateDialog.openReleasePageButtonKey,
              onPressed: m.isBusy ? null : () => unawaited(m.openReleasePage()),
              icon: const Icon(Icons.open_in_new_rounded, size: 18),
              label: const Text('打开发布页'),
            ),
          );
        }

      case AppUpdateManagerPhase.downloading:
        buttons.add(TextButton(onPressed: _close, child: const Text('关闭')));
        buttons.add(
          OutlinedButton.icon(
            key: AppUpdateDialog.cancelButtonKey,
            onPressed: () => unawaited(m.cancelDownload()),
            icon: const Icon(Icons.close_rounded, size: 18),
            label: const Text('取消下载'),
          ),
        );
        buttons.add(
          AppUpdateProgressButton(
            key: AppUpdateDialog.downloadButtonKey,
            phase: AppUpdateProgressButtonPhase.downloading,
            progress: m.progress,
            onPressed: null,
          ),
        );

      case AppUpdateManagerPhase.verifying:
        buttons.add(TextButton(onPressed: _close, child: const Text('关闭')));
        buttons.add(
          OutlinedButton.icon(
            key: AppUpdateDialog.cancelButtonKey,
            onPressed: () => unawaited(m.cancelDownload()),
            icon: const Icon(Icons.close_rounded, size: 18),
            label: const Text('取消下载'),
          ),
        );
        buttons.add(
          const AppUpdateProgressButton(
            key: AppUpdateDialog.downloadButtonKey,
            phase: AppUpdateProgressButtonPhase.verifying,
            onPressed: null,
          ),
        );

      case AppUpdateManagerPhase.readyToInstall:
        buttons.add(TextButton(onPressed: _close, child: const Text('稍后安装')));
        buttons.add(
          const AppUpdateProgressButton(
            key: AppUpdateDialog.downloadButtonKey,
            phase: AppUpdateProgressButtonPhase.completed,
            onPressed: null,
          ),
        );
        buttons.add(
          FilledButton.icon(
            key: AppUpdateDialog.installButtonKey,
            onPressed: m.isBusy ? null : () => unawaited(m.install()),
            icon: const Icon(Icons.system_update_alt_rounded, size: 18),
            label: const Text('安装更新'),
          ),
        );

      case AppUpdateManagerPhase.installing:
        buttons.add(TextButton(onPressed: _close, child: const Text('关闭')));
        buttons.add(
          FilledButton.icon(
            onPressed: null,
            icon: const _ButtonSpinner(),
            label: const Text('正在请求安装…'),
          ),
        );

      case AppUpdateManagerPhase.permissionRequired:
        buttons.add(TextButton(onPressed: _close, child: const Text('关闭')));
        if (!m.settingsRequested) {
          buttons.add(
            FilledButton.icon(
              key: AppUpdateDialog.openSettingsButtonKey,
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
              key: AppUpdateDialog.openSettingsButtonKey,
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
              key: AppUpdateDialog.continueInstallButtonKey,
              onPressed: m.isBusy ? null : () => unawaited(m.install()),
              icon: const Icon(Icons.system_update_alt_rounded, size: 18),
              label: const Text('继续安装'),
            ),
          );
        }

      case AppUpdateManagerPhase.installerOpened:
        buttons.add(TextButton(onPressed: _close, child: const Text('关闭')));
        buttons.add(
          FilledButton.icon(
            key: AppUpdateDialog.installButtonKey,
            onPressed: m.isBusy ? null : () => unawaited(m.install()),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('重新安装'),
          ),
        );

      case AppUpdateManagerPhase.restarting:
        buttons.add(TextButton(onPressed: _close, child: const Text('关闭')));

      case AppUpdateManagerPhase.retryWaiting:
        buttons.add(TextButton(onPressed: _close, child: const Text('关闭')));
        if (m.pendingOperation == AppUpdateOperation.download) {
          buttons.add(
            OutlinedButton.icon(
              key: AppUpdateDialog.cancelButtonKey,
              onPressed: () => unawaited(m.cancelDownload()),
              icon: const Icon(Icons.close_rounded, size: 18),
              label: const Text('取消下载'),
            ),
          );
        }
        buttons.add(
          FilledButton.icon(
            key: AppUpdateDialog.retryButtonKey,
            onPressed: () => unawaited(m.retryNow()),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('立即重试'),
          ),
        );

      case AppUpdateManagerPhase.openingReleasePage:
        buttons.add(TextButton(onPressed: _close, child: const Text('关闭')));

      case AppUpdateManagerPhase.releasePageOpened:
        buttons.add(TextButton(onPressed: _close, child: const Text('关闭')));
        buttons.add(
          OutlinedButton.icon(
            key: AppUpdateDialog.reopenDownloadButtonKey,
            onPressed: m.isBusy
                ? null
                : () => unawaited(m.openReleasePage()),
            icon: const Icon(Icons.open_in_new_rounded, size: 18),
            label: const Text('再次打开下载页'),
          ),
        );

      case AppUpdateManagerPhase.failed:
        buttons.add(TextButton(onPressed: _close, child: const Text('关闭')));
        buttons.add(
          FilledButton.icon(
            key: AppUpdateDialog.retryButtonKey,
            onPressed: () => unawaited(m.retryNow()),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('重试'),
          ),
        );
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(22, 14, 22, 18),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: ShelfPalette.line)),
      ),
      child: Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: buttons,
      ),
    );
  }
}

/// 「等待自动重试」的说明：按失败的操作区分提示。
String _retrySubtitle(AppUpdateManager m) {
  return switch (m.pendingOperation) {
    AppUpdateOperation.download => '下载被中断，将自动重试；已下载的数据会尽量保留。',
    AppUpdateOperation.install => '系统安装请求没有成功，将自动重试；也可以立即重试。',
    AppUpdateOperation.openDownload || AppUpdateOperation.openReleasePage =>
      '打开网页没有成功，将自动重试；也可以立即重试。',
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
                      verifying
                          ? '校验中'
                          : (unknownTotal ? '正在下载…' : '已下载'),
                      style: const TextStyle(
                        color: ShelfPalette.muted,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  if (verifying || !unknownTotal)
                    Text(
                      verifying ? '校验中' : '$percent%',
                      key: AppUpdateDialog.progressLabelKey,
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
      key: AppUpdateDialog.errorKey,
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
