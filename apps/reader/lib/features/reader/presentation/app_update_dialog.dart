import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../services/app_update/app_update_service.dart';
import 'reader_theme.dart';

/// 阅读 App 自身更新的界面阶段。
enum AppUpdatePhase {
  checking,
  upToDate,
  available,
  downloading,
  readyToInstall,
  installing,
  permissionRequired,
  installerOpened,
  openingDownload,
  downloadPageOpened,
  failed,
}

/// 失败后「重试」要重新执行的动作。
enum _RetryAction { check, download, install, openDownload }

/// 阅读 App 更新的界面状态机：检查、下载进度、安装授权与失败重试。
///
/// 只负责衔接 [AppUpdateService] 与界面状态；不会自动下载、安装或打开系统设置，
/// 所有会改变设备状态的步骤都由用户按键触发。
class AppUpdateController extends ChangeNotifier {
  AppUpdateController({required this.service});

  final AppUpdateService service;

  AppUpdatePhase phase = AppUpdatePhase.checking;

  /// 当前已安装的阅读 App 版本（读取完成前为 null）。
  AppVersion? currentVersion;

  /// 可用的新版本；没有新版本或尚未检查完成时为 null。
  AppRelease? release;

  /// 已下载字节数与总字节数。
  int received = 0;
  int total = 0;

  /// 面向用户的中文错误说明；不包含原始异常或技术细节。
  String? errorMessage;

  /// 是否已经手动请求过打开系统授权设置页（决定显示「继续安装」）。
  bool settingsRequested = false;

  /// 是否刚由用户取消下载。
  bool cancelledNotice = false;

  /// 是否已请求「去设置」但服务尚未返回。
  bool openingSettings = false;

  _RetryAction? _retryAction;
  int _epoch = 0;
  bool _disposed = false;

  /// 是否有一次检查正在进行。初始阶段同样是 [AppUpdatePhase.checking]，
  /// 因此不能只用 [_isBusy] 判断能否开始检查。
  bool _checkInFlight = false;

  bool get _isBusy =>
      phase == AppUpdatePhase.checking ||
      phase == AppUpdatePhase.downloading ||
      phase == AppUpdatePhase.installing ||
      phase == AppUpdatePhase.openingDownload;

  /// 界面是否应禁用会重复触发的操作按钮。
  bool get isBusy => _isBusy || openingSettings;

  bool get isDownloading => phase == AppUpdatePhase.downloading;

  bool _isCurrent(int epoch) => !_disposed && epoch == _epoch;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// 只展示中文的 [AppUpdateException.message]；其余异常一律使用中文兜底文案，
  /// 避免把堆栈、路径或网络地址等原始内容暴露到界面上。
  String _messageFor(Object error, String fallback) {
    if (error is AppUpdateException) {
      final cleaned = error.message.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (cleaned.isNotEmpty && RegExp(r'[\u4e00-\u9fff]').hasMatch(cleaned)) {
        return cleaned.length > 100 ? '${cleaned.substring(0, 100)}…' : cleaned;
      }
    }
    return fallback;
  }

  void _fail(_RetryAction action, String message) {
    _retryAction = action;
    errorMessage = message;
    phase = AppUpdatePhase.failed;
    _notify();
  }

  /// 立即检查更新（用户点击入口或「重试」时调用一次）。
  Future<void> check() async {
    if (_checkInFlight) return;
    _checkInFlight = true;
    final epoch = ++_epoch;
    phase = AppUpdatePhase.checking;
    errorMessage = null;
    _retryAction = null;
    cancelledNotice = false;
    settingsRequested = false;
    openingSettings = false;
    release = null;
    received = 0;
    total = 0;
    _notify();
    try {
      final current = await service.currentVersion();
      if (!_isCurrent(epoch)) return;
      currentVersion = current;
      _notify();
      final found = await service.check(current);
      if (!_isCurrent(epoch)) return;
      if (found == null) {
        release = null;
        total = 0;
        phase = AppUpdatePhase.upToDate;
      } else {
        release = found;
        total = found.sizeBytes;
        phase = AppUpdatePhase.available;
      }
      _notify();
    } catch (error) {
      if (!_isCurrent(epoch)) return;
      _fail(_RetryAction.check, _messageFor(error, '检查更新失败，请检查网络后重试。'));
    } finally {
      _checkInFlight = false;
    }
  }

  /// 当前失败步骤的重试入口。
  Future<void> retry() async {
    if (phase != AppUpdatePhase.failed) return;
    switch (_retryAction ?? _RetryAction.check) {
      case _RetryAction.check:
        await check();
      case _RetryAction.download:
        await download();
      case _RetryAction.install:
        await install();
      case _RetryAction.openDownload:
        await openDownload();
    }
  }

  /// 手动开始下载；下载完成后由服务校验，再进入可安装状态。
  Future<void> download() async {
    final target = release;
    if (target == null) {
      await check();
      return;
    }
    if (_isBusy) return;
    final epoch = ++_epoch;
    phase = AppUpdatePhase.downloading;
    errorMessage = null;
    _retryAction = null;
    cancelledNotice = false;
    received = 0;
    total = target.sizeBytes;
    _notify();
    try {
      await service.download(
        target,
        onProgress: (got, all) {
          if (!_isCurrent(epoch)) return;
          received = got < 0 ? 0 : got;
          total = all > 0 ? all : target.sizeBytes;
          _notify();
        },
      );
      if (!_isCurrent(epoch)) return;
      final verifiedTotal = total > 0 ? total : target.sizeBytes;
      total = verifiedTotal;
      if (received > verifiedTotal) received = verifiedTotal;
      phase = AppUpdatePhase.readyToInstall;
      _notify();
    } catch (error) {
      if (!_isCurrent(epoch)) return;
      _fail(_RetryAction.download, _messageFor(error, '下载更新失败，请检查网络后重试。'));
    }
  }

  /// 取消正在进行的下载，回到可重新下载的状态。
  void cancelDownload() {
    if (phase != AppUpdatePhase.downloading) return;
    _epoch++;
    _requestCancel();
    received = 0;
    total = release?.sizeBytes ?? 0;
    cancelledNotice = true;
    phase = AppUpdatePhase.available;
    _notify();
  }

  /// 对话框关闭前调用：若仍在下载则立刻通知服务停止。
  void cancelIfDownloading() {
    if (phase != AppUpdatePhase.downloading) return;
    _epoch++;
    _requestCancel();
    received = 0;
    total = release?.sizeBytes ?? 0;
    phase = AppUpdatePhase.available;
  }

  void _requestCancel() {
    try {
      service.cancelDownload();
    } catch (_) {
      // 取消底层下载失败时忽略：界面回到可重试状态，旧结果会因 epoch 变化被丢弃。
    }
  }

  /// 请求系统安装已下载并校验的更新包。
  Future<void> install() async {
    final target = release;
    if (target == null || _isBusy) return;
    final epoch = ++_epoch;
    phase = AppUpdatePhase.installing;
    errorMessage = null;
    _retryAction = null;
    _notify();
    try {
      final status = await service.install(target);
      if (!_isCurrent(epoch)) return;
      settingsRequested = false;
      switch (status) {
        case AppInstallStatus.permissionRequired:
          phase = AppUpdatePhase.permissionRequired;
        case AppInstallStatus.installerOpened:
          phase = AppUpdatePhase.installerOpened;
      }
      _notify();
    } catch (error) {
      if (!_isCurrent(epoch)) return;
      _fail(_RetryAction.install, _messageFor(error, '无法开始安装，请稍后重试。'));
    }
  }

  /// 用户点击「去设置」时请求系统打开授权页；绝不自动调用。
  Future<void> openSettings() async {
    if (openingSettings || phase != AppUpdatePhase.permissionRequired) return;
    final epoch = ++_epoch;
    openingSettings = true;
    errorMessage = null;
    _notify();
    String? failure;
    try {
      await service.openInstallSettings();
    } catch (error) {
      failure = _messageFor(error, '无法打开系统设置，请手动前往系统设置，为阅读开启「安装未知应用」权限。');
    }
    openingSettings = false;
    if (!_isCurrent(epoch)) return;
    settingsRequested = true;
    if (failure != null) errorMessage = failure;
    _notify();
  }

  /// Windows：交给系统打开官方下载页（ZIP），由用户手动下载安装。
  Future<void> openDownload() async {
    final target = release;
    if (target == null || _isBusy) return;
    final epoch = ++_epoch;
    phase = AppUpdatePhase.openingDownload;
    errorMessage = null;
    _retryAction = null;
    _notify();
    try {
      await service.openDownload(target);
      if (!_isCurrent(epoch)) return;
      phase = AppUpdatePhase.downloadPageOpened;
      _notify();
    } catch (error) {
      if (!_isCurrent(epoch)) return;
      _fail(_RetryAction.openDownload, _messageFor(error, '无法打开下载页面，请稍后重试。'));
    }
  }

  @override
  void dispose() {
    if (phase == AppUpdatePhase.downloading) {
      _epoch++;
      _requestCancel();
    }
    _disposed = true;
    super.dispose();
  }
}

/// 弹出阅读 App 更新对话框；检查在对话框打开后立即开始。
Future<void> showAppUpdateDialog(
  BuildContext context, {
  required AppUpdateService service,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => AppUpdateDialog(service: service),
  );
}

/// 阅读 App 自身的更新对话框（与 AI 助手 dsh 的更新分开）。
class AppUpdateDialog extends StatefulWidget {
  const AppUpdateDialog({super.key, required this.service});

  final AppUpdateService service;

  static const ValueKey<String> dialogKey = ValueKey<String>(
    'app-update-dialog',
  );
  static const ValueKey<String> downloadButtonKey = ValueKey<String>(
    'app-update-download-button',
  );
  static const ValueKey<String> reopenDownloadButtonKey = ValueKey<String>(
    'app-update-reopen-download-button',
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
  static const ValueKey<String> progressLabelKey = ValueKey<String>(
    'app-update-progress-label',
  );
  static const ValueKey<String> errorKey = ValueKey<String>('app-update-error');

  @override
  State<AppUpdateDialog> createState() => _AppUpdateDialogState();
}

class _AppUpdateDialogState extends State<AppUpdateDialog> {
  late final AppUpdateController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AppUpdateController(service: widget.service);
    unawaited(_controller.check());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _close() {
    _controller.cancelIfDownloading();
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
            listenable: _controller,
            builder: (context, _) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildHeader(),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(22, 4, 22, 20),
                      child: _buildBody(_controller),
                    ),
                  ),
                  _buildFooter(_controller),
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

  Widget _buildBody(AppUpdateController c) {
    switch (c.phase) {
      case AppUpdatePhase.checking:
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
                  value: _versionLabel(c.currentVersion, fallback: '读取中…'),
                ),
              ],
            ),
          ],
        );

      case AppUpdatePhase.upToDate:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _StatusLine(
              leading: const _PhaseIcon(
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
                  value: _versionLabel(c.currentVersion),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const _HintText('AI 助手（dsh）的运行时版本不在这里显示，请在 AI 助手面板中单独检查。'),
          ],
        );

      case AppUpdatePhase.available:
        final rel = c.release;
        final android = c.service.platform == AppUpdatePlatform.android;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _StatusLine(
              leading: const _PhaseIcon(
                icon: Icons.system_update_alt_rounded,
                color: ShelfPalette.accent,
              ),
              title: '发现新版本',
              titleColor: ShelfPalette.accent,
              subtitle: android
                  ? '下载完成后会校验安装包，再由你手动确认安装；不会自动下载或安装。'
                  : '将打开官方发布页，用浏览器下载 Windows 版 ZIP 压缩包后手动安装；不会自动下载或安装。',
            ),
            const SizedBox(height: 14),
            _InfoCard(
              rows: [
                _InfoData(
                  label: '当前版本',
                  value: _versionLabel(c.currentVersion),
                ),
                const SizedBox(height: 10),
                _InfoData(
                  label: '新版本',
                  value: rel == null ? '—' : _versionLabel(rel.version),
                  emphasize: true,
                ),
                const SizedBox(height: 10),
                _InfoData(
                  label: android ? '安装包大小' : '压缩包大小',
                  value: _formatBytes(rel?.sizeBytes ?? 0),
                ),
              ],
            ),
            if (c.cancelledNotice) ...[
              const SizedBox(height: 12),
              const _HintText('已取消下载，需要时可重新点击下载。'),
            ],
          ],
        );

      case AppUpdatePhase.downloading:
        return _DownloadBody(controller: c);

      case AppUpdatePhase.readyToInstall:
        final rel = c.release;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _StatusLine(
              leading: _PhaseIcon(
                icon: Icons.verified_rounded,
                color: ShelfPalette.celadon,
              ),
              title: '下载完成，已校验通过',
              titleColor: ShelfPalette.celadon,
              subtitle: '点击「安装更新」后由系统安装界面确认；本应用不会静默安装。',
            ),
            const SizedBox(height: 14),
            _InfoCard(
              rows: [
                _InfoData(
                  label: '当前版本',
                  value: _versionLabel(c.currentVersion),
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

      case AppUpdatePhase.installing:
        return const Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _StatusLine(
              leading: _Spinner(),
              title: '正在请求系统安装…',
              subtitle: '如系统弹出安装确认界面，请按提示操作。',
            ),
          ],
        );

      case AppUpdatePhase.permissionRequired:
        final rel = c.release;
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
              c.settingsRequested
                  ? '请在系统设置中开启权限后回到这里，点击「继续安装」。'
                  : '本应用不会自行跳转或修改系统权限；授权后回到这里继续安装。',
            ),
            if (c.errorMessage != null) ...[
              const SizedBox(height: 12),
              _ErrorBox(message: c.errorMessage!),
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

      case AppUpdatePhase.installerOpened:
        final rel = c.release;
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

      case AppUpdatePhase.openingDownload:
        return const Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _StatusLine(
              leading: _Spinner(),
              title: '正在打开下载页面…',
              subtitle: '随后会在浏览器中打开官方发布页。',
            ),
          ],
        );

      case AppUpdatePhase.downloadPageOpened:
        final rel = c.release;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _StatusLine(
              leading: _PhaseIcon(
                icon: Icons.open_in_new_rounded,
                color: ShelfPalette.celadon,
              ),
              title: '已请求打开下载页面',
              titleColor: ShelfPalette.celadon,
              subtitle: '请在浏览器中下载 Windows 版 ZIP 压缩包，解压后按官方说明手动替换或运行。若浏览器没有打开，可点击「再次打开下载页」。',
            ),
            const SizedBox(height: 14),
            _InfoCard(
              rows: [
                _InfoData(
                  label: '新版本',
                  value: rel == null ? '—' : _versionLabel(rel.version),
                  emphasize: true,
                ),
                if (rel != null) ...[
                  const SizedBox(height: 10),
                  _InfoData(label: '压缩包大小', value: _formatBytes(rel.sizeBytes)),
                ],
              ],
            ),
          ],
        );

      case AppUpdatePhase.failed:
        final rel = c.release;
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
            _ErrorBox(message: c.errorMessage ?? '更新没有完成，请稍后重试。'),
            const SizedBox(height: 12),
            _InfoCard(
              rows: [
                _InfoData(
                  label: '当前版本',
                  value: _versionLabel(c.currentVersion),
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

  Widget _buildFooter(AppUpdateController c) {
    final buttons = <Widget>[];
    switch (c.phase) {
      case AppUpdatePhase.checking:
        buttons.add(TextButton(onPressed: _close, child: const Text('关闭')));

      case AppUpdatePhase.upToDate:
        buttons.add(
          OutlinedButton.icon(
            onPressed: c.isBusy ? null : c.check,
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

      case AppUpdatePhase.available:
        final android = c.service.platform == AppUpdatePlatform.android;
        buttons.add(TextButton(onPressed: _close, child: const Text('暂不更新')));
        buttons.add(
          FilledButton.icon(
            key: AppUpdateDialog.downloadButtonKey,
            onPressed: c.isBusy
                ? null
                : (android ? c.download : c.openDownload),
            icon: Icon(
              android ? Icons.download_rounded : Icons.open_in_new_rounded,
              size: 18,
            ),
            label: Text(android ? '下载更新' : '下载 Windows 版'),
          ),
        );

      case AppUpdatePhase.downloading:
        buttons.add(
          OutlinedButton.icon(
            key: AppUpdateDialog.cancelButtonKey,
            onPressed: c.cancelDownload,
            icon: const Icon(Icons.close_rounded, size: 18),
            label: const Text('取消下载'),
          ),
        );

      case AppUpdatePhase.readyToInstall:
        buttons.add(TextButton(onPressed: _close, child: const Text('稍后安装')));
        buttons.add(
          FilledButton.icon(
            key: AppUpdateDialog.installButtonKey,
            onPressed: c.isBusy ? null : c.install,
            icon: const Icon(Icons.system_update_alt_rounded, size: 18),
            label: const Text('安装更新'),
          ),
        );

      case AppUpdatePhase.installing:
        buttons.add(TextButton(onPressed: _close, child: const Text('关闭')));
        buttons.add(
          FilledButton.icon(
            onPressed: null,
            icon: const _ButtonSpinner(),
            label: const Text('正在请求安装…'),
          ),
        );

      case AppUpdatePhase.permissionRequired:
        buttons.add(TextButton(onPressed: _close, child: const Text('关闭')));
        if (!c.settingsRequested) {
          buttons.add(
            FilledButton.icon(
              key: AppUpdateDialog.openSettingsButtonKey,
              onPressed: c.openingSettings ? null : c.openSettings,
              icon: c.openingSettings
                  ? const _ButtonSpinner()
                  : const Icon(Icons.settings_rounded, size: 18),
              label: Text(c.openingSettings ? '正在打开设置…' : '去设置'),
            ),
          );
        } else {
          buttons.add(
            OutlinedButton.icon(
              key: AppUpdateDialog.openSettingsButtonKey,
              onPressed: c.openingSettings ? null : c.openSettings,
              icon: c.openingSettings
                  ? const _ButtonSpinner(color: ShelfPalette.text)
                  : const Icon(Icons.settings_rounded, size: 18),
              label: const Text('重新打开设置'),
            ),
          );
          buttons.add(
            FilledButton.icon(
              key: AppUpdateDialog.continueInstallButtonKey,
              onPressed: c.isBusy ? null : c.install,
              icon: const Icon(Icons.system_update_alt_rounded, size: 18),
              label: const Text('继续安装'),
            ),
          );
        }

      case AppUpdatePhase.installerOpened:
        buttons.add(TextButton(onPressed: _close, child: const Text('关闭')));
        buttons.add(
          FilledButton.icon(
            key: AppUpdateDialog.installButtonKey,
            onPressed: c.isBusy ? null : c.install,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('重新安装'),
          ),
        );

      case AppUpdatePhase.openingDownload:
        buttons.add(TextButton(onPressed: _close, child: const Text('关闭')));

      case AppUpdatePhase.downloadPageOpened:
        buttons.add(TextButton(onPressed: _close, child: const Text('关闭')));
        buttons.add(
          OutlinedButton.icon(
            key: AppUpdateDialog.reopenDownloadButtonKey,
            onPressed: c.isBusy ? null : c.openDownload,
            icon: const Icon(Icons.open_in_new_rounded, size: 18),
            label: const Text('再次打开下载页'),
          ),
        );

      case AppUpdatePhase.failed:
        buttons.add(TextButton(onPressed: _close, child: const Text('关闭')));
        buttons.add(
          FilledButton.icon(
            key: AppUpdateDialog.retryButtonKey,
            onPressed: c.isBusy ? null : c.retry,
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
  const _DownloadBody({required this.controller});

  final AppUpdateController controller;

  @override
  Widget build(BuildContext context) {
    final total = controller.total;
    final received = controller.received;
    final unknownTotal = total <= 0;
    final fraction = unknownTotal
        ? 0.0
        : (received / total).clamp(0.0, 1.0).toDouble();
    final percent = (fraction * 100).round();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _StatusLine(
          leading: _Spinner(),
          title: '正在下载并校验更新…',
          subtitle: '下载过程可随时取消；关闭此窗口也会停止下载。',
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
                      unknownTotal ? '正在下载…' : '已下载',
                      style: const TextStyle(
                        color: ShelfPalette.muted,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  if (!unknownTotal)
                    Text(
                      '$percent%',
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
                  value: unknownTotal ? null : fraction,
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
