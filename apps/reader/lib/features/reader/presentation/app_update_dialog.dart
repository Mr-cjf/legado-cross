import 'package:material_ui/material_ui.dart';

import '../../../services/app_update/app_update_manager.dart';
import 'reader_theme.dart';
import 'settings_app_update_section.dart';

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
///
/// 状态内容由 [AppUpdateStatusBody] 渲染，动作按钮由
/// [buildAppUpdateActionButtons] 生成：设置分组内嵌的
/// [SettingsAppUpdateSection] 复用同一套文案、下载/授权流程与重开规则，两端
/// 只共用表达方式，不共用任务实例。
class AppUpdateDialog extends StatefulWidget {
  const AppUpdateDialog({super.key, required this.manager});

  final AppUpdateManager manager;

  static const ValueKey<String> dialogKey = ValueKey<String>(
    'app-update-dialog',
  );
  static const ValueKey<String> downloadButtonKey =
      SettingsAppUpdateSection.downloadButtonKey;
  static const ValueKey<String> reopenDownloadButtonKey =
      SettingsAppUpdateSection.reopenDownloadButtonKey;
  static const ValueKey<String> openReleasePageButtonKey =
      SettingsAppUpdateSection.openReleasePageButtonKey;
  static const ValueKey<String> cancelButtonKey =
      SettingsAppUpdateSection.cancelButtonKey;
  static const ValueKey<String> installButtonKey =
      SettingsAppUpdateSection.installButtonKey;
  static const ValueKey<String> continueInstallButtonKey =
      SettingsAppUpdateSection.continueInstallButtonKey;
  static const ValueKey<String> openSettingsButtonKey =
      SettingsAppUpdateSection.openSettingsButtonKey;
  static const ValueKey<String> retryButtonKey =
      SettingsAppUpdateSection.retryButtonKey;
  static const ValueKey<String> retryCountdownKey =
      SettingsAppUpdateSection.retryCountdownKey;
  static const ValueKey<String> progressLabelKey =
      SettingsAppUpdateSection.progressLabelKey;
  static const ValueKey<String> errorKey = SettingsAppUpdateSection.errorKey;
  static const ValueKey<String> notesCardKey =
      AppUpdateStatusBody.notesCardKey;
  static const ValueKey<String> notesToggleKey =
      AppUpdateStatusBody.notesToggleKey;
  static const ValueKey<String> notesExpandAllKey =
      AppUpdateStatusBody.notesExpandAllKey;
  static const ValueKey<String> notesReleaseLinkKey =
      AppUpdateStatusBody.notesReleaseLinkKey;
  static const ValueKey<String> notesEmptyKey = AppUpdateStatusBody.notesEmptyKey;

  /// 打开对话框时是否需要主动发起一次手动检查。
  ///
  /// 规则见 [SettingsAppUpdateSection.shouldCheckOnOpen]：只有尚无检查结果或
  /// 结果已失效的阶段（idle / upToDate / cancelled）才重查；failed 不自动重查，
  /// 保留失败原因与已消耗的重试预算；发现新版本、正在下载/校验、待安装、
  /// 安装授权、等待自动重试、已打开发布页等阶段保持现状，避免每次打开都清掉
  /// 进度或重试预算。
  static bool shouldCheckOnOpen(AppUpdateManagerPhase phase) {
    return SettingsAppUpdateSection.shouldCheckOnOpen(phase);
  }

  @override
  State<AppUpdateDialog> createState() => _AppUpdateDialogState();
}

class _AppUpdateDialogState extends State<AppUpdateDialog>
    with AppUpdateSectionBinding<AppUpdateDialog> {
  AppUpdateManager get _manager => widget.manager;

  @override
  AppUpdateManager get updateManager => _manager;

  @override
  void didUpdateWidget(covariant AppUpdateDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.manager != widget.manager) {
      bindUpdateManager(widget.manager);
    }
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
                      child: AppUpdateStatusBody(manager: _manager),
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

  Widget _buildFooter(AppUpdateManager m) {
    final buttons = buildAppUpdateActionButtons(m, onDismiss: _close);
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
