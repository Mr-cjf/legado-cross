/// 统一设置页「后台保活」分组内容。
///
/// 本文件只提供可嵌入的设置分组组件，不改动设置骨架、壳层或原生通道：
/// - [SettingsKeepAliveSection]：手动开关、保活服务状态、平台能力、通知权限、
///   电池优化与系统设置入口；只监听注入的 [KeepAliveController]，不新建服务、
///   不持有偏好，启停与系统跳转全部经由控制器完成。
///
/// 设计依据见 `docs/design/modu-ui-handoff/visual-spec.md` §16.4 与
/// `docs/versions/background-keep-alive/README.md`。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../services/keep_alive/keep_alive_controller.dart';
import 'reader_theme.dart';

/// 「后台保活」分组：手动开关、保活状态与系统设置入口。
///
/// 受控组件：读入 [controller] 并用 [ListenableBuilder] 监听其变化；
/// 用户操作通过控制器方法交回调用方持有的控制器处理；动作返回 false 时
/// 在分组内显示行内提示，不静默吞掉。
class SettingsKeepAliveSection extends StatefulWidget {
  const SettingsKeepAliveSection({super.key, required this.controller});

  /// 后台保活控制器；组件只监听，不负责创建、加载或释放。
  final KeepAliveController controller;

  static const ValueKey<String> sectionKey = ValueKey<String>(
    'settings-keep-alive-section',
  );
  static const ValueKey<String> switchKey = ValueKey<String>(
    'settings-keep-alive-switch',
  );
  static const ValueKey<String> serviceRowKey = ValueKey<String>(
    'settings-keep-alive-service',
  );
  static const ValueKey<String> platformRowKey = ValueKey<String>(
    'settings-keep-alive-platform',
  );
  static const ValueKey<String> notificationRowKey = ValueKey<String>(
    'settings-keep-alive-notification',
  );
  static const ValueKey<String> batteryRowKey = ValueKey<String>(
    'settings-keep-alive-battery',
  );
  static const ValueKey<String> refreshButtonKey = ValueKey<String>(
    'settings-keep-alive-refresh',
  );
  static const ValueKey<String> notificationButtonKey = ValueKey<String>(
    'settings-keep-alive-notification-action',
  );
  static const ValueKey<String> batteryButtonKey = ValueKey<String>(
    'settings-keep-alive-battery-action',
  );
  static const ValueKey<String> appSettingsButtonKey = ValueKey<String>(
    'settings-keep-alive-app-settings',
  );
  static const ValueKey<String> autoStartButtonKey = ValueKey<String>(
    'settings-keep-alive-auto-start',
  );
  static const ValueKey<String> hintKey = ValueKey<String>(
    'settings-keep-alive-hint',
  );
  static const ValueKey<String> errorKey = ValueKey<String>(
    'settings-keep-alive-error',
  );
  static const ValueKey<String> actionMessageKey = ValueKey<String>(
    'settings-keep-alive-action-message',
  );

  @override
  State<SettingsKeepAliveSection> createState() =>
      _SettingsKeepAliveSectionState();
}

class _SettingsKeepAliveSectionState
    extends State<SettingsKeepAliveSection> {
  String? _actionMessage;

  KeepAliveController get controller => widget.controller;

  Future<void> _handleRefresh() async {
    await controller.refreshAndReconcile();
    if (!mounted) return;
    setState(() => _actionMessage = null);
  }

  Future<void> _handleNotificationPermission() async {
    await controller.requestNotificationPermission();
    if (!mounted) return;
    setState(() => _actionMessage = null);
  }

  /// 执行返回 bool 的系统入口动作；失败（或回退也失败）时显示行内提示。
  Future<void> _runBooleanAction(
    Future<bool> Function() action, {
    required String failureMessage,
    Future<bool> Function()? fallback,
  }) async {
    var ok = false;
    try {
      ok = await action();
    } catch (_) {
      ok = false;
    }
    // action 返回 false 或抛异常时都回退到备用入口。
    if (!ok && fallback != null) {
      try {
        ok = await fallback();
      } catch (_) {
        ok = false;
      }
    }
    if (!mounted) return;
    setState(() => _actionMessage = ok ? null : failureMessage);
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final status = controller.status;
        final support = status?.support;
        final android =
            support == KeepAlivePlatformSupport.androidForegroundService;
        final ios =
            support == KeepAlivePlatformSupport.iosLimitedBackgroundTask;
        final unsupported = support == KeepAlivePlatformSupport.unsupported;
        final busy = controller.busy;
        final running = controller.nativeRunning;
        final notificationsAllowed = status?.notificationsAllowed;
        final ignoringBattery = status?.ignoringBatteryOptimizations;
        final lastError = controller.lastError;

        final platformLabel = switch (support) {
          KeepAlivePlatformSupport.androidForegroundService => 'Android 前台服务',
          KeepAlivePlatformSupport.iosLimitedBackgroundTask => 'iOS 仅系统有限后台时间',
          KeepAlivePlatformSupport.unsupported => '不支持',
          null => '未知/查询失败',
        };
        final serviceLabel = status == null ? '未知' : (running ? '运行中' : '未运行');
        final notificationLabel = switch (notificationsAllowed) {
          true => '已允许',
          false => '未允许',
          null => '未知',
        };
        final batteryLabel = switch (ignoringBattery) {
          true => '已忽略',
          false => '未忽略',
          null => '未知',
        };
        final platformHint = switch (support) {
          KeepAlivePlatformSupport.iosLimitedBackgroundTask =>
            'iOS 仅能在切到后台后获得有限时长，不能长期保活。',
          KeepAlivePlatformSupport.androidForegroundService =>
            'Android 通过前台服务保持运行；系统仍可能停止服务，开启后可能增加耗电。',
          KeepAlivePlatformSupport.unsupported => '桌面端与 Web 不支持后台保活。',
          null => '尚未查询到原生状态，请点击「刷新状态」重试。',
        };
        final switchSubtitle = android
            ? '手动开启后会在后台保持应用运行'
            : ios
            ? '仅 Android 生效；iOS 由系统限制后台运行时长'
            : unsupported
            ? '仅 Android 生效；当前平台不支持后台保活'
            : '仅 Android 生效；状态未知时可先刷新状态';
        final actionMessage = _actionMessage;

        return Column(
          key: SettingsKeepAliveSection.sectionKey,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SwitchListTile(
              key: SettingsKeepAliveSection.switchKey,
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              value: controller.manualEnabled,
              onChanged: busy || !android
                  ? null
                  : (value) => unawaited(controller.setManualEnabled(value)),
              title: Text(
                '后台保活',
                style: _serif(palette, size: 16, weight: FontWeight.w700),
              ),
              subtitle: Text(
                switchSubtitle,
                style: _sans(palette, size: 12, color: palette.muted),
              ),
            ),
            _rowDivider(palette),
            _StatusRow(
              key: SettingsKeepAliveSection.serviceRowKey,
              label: '保活服务',
              value: serviceLabel,
              highlight: status != null && running,
            ),
            _rowDivider(palette),
            _StatusRow(
              key: SettingsKeepAliveSection.platformRowKey,
              label: '平台能力',
              value: platformLabel,
            ),
            if (android) ...<Widget>[
              _rowDivider(palette),
              _StatusRow(
                key: SettingsKeepAliveSection.notificationRowKey,
                label: '通知权限',
                value: notificationLabel,
                highlight: notificationsAllowed == true,
              ),
              _rowDivider(palette),
              _StatusRow(
                key: SettingsKeepAliveSection.batteryRowKey,
                label: '电池优化',
                value: batteryLabel,
                highlight: ignoringBattery == true,
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                _ActionButton(
                  key: SettingsKeepAliveSection.refreshButtonKey,
                  icon: Icons.refresh_rounded,
                  label: '刷新状态',
                  onPressed: busy
                      ? null
                      : () => unawaited(_handleRefresh()),
                ),
                if (android && notificationsAllowed != true)
                  _ActionButton(
                    key: SettingsKeepAliveSection.notificationButtonKey,
                    icon: Icons.notifications_active_outlined,
                    label: '申请通知权限',
                    onPressed: busy
                        ? null
                        : () => unawaited(_handleNotificationPermission()),
                  ),
                if (android && notificationsAllowed == true)
                  _ActionButton(
                    key: SettingsKeepAliveSection.notificationButtonKey,
                    icon: Icons.notifications_outlined,
                    label: '打开通知设置',
                    onPressed: busy
                        ? null
                        : () => unawaited(
                            _runBooleanAction(
                              controller.openNotificationSettings,
                              failureMessage: '未打开通知设置，请到系统设置手动允许通知。',
                            ),
                          ),
                  ),
                if (android)
                  _ActionButton(
                    key: SettingsKeepAliveSection.batteryButtonKey,
                    icon: Icons.battery_saver_outlined,
                    label: '忽略电池优化',
                    onPressed: busy || ignoringBattery == true
                        ? null
                        : () => unawaited(
                            _runBooleanAction(
                              controller.requestIgnoreBatteryOptimization,
                              failureMessage: '未发起忽略电池优化请求，请到系统设置手动允许。',
                            ),
                          ),
                  ),
                if (android)
                  _ActionButton(
                    key: SettingsKeepAliveSection.appSettingsButtonKey,
                    icon: Icons.settings_outlined,
                    label: '打开应用设置',
                    onPressed: busy
                        ? null
                        : () => unawaited(
                            _runBooleanAction(
                              controller.openAppSettings,
                              failureMessage: '未打开应用设置，请到系统设置手动调整。',
                            ),
                          ),
                  ),
                if (android)
                  _ActionButton(
                    key: SettingsKeepAliveSection.autoStartButtonKey,
                    icon: Icons.power_settings_new_rounded,
                    label: '自启动设置',
                    onPressed: busy
                        ? null
                        : () => unawaited(
                            _runBooleanAction(
                              controller.openAutoStartSettings,
                              failureMessage: '未打开自启动设置，请到系统设置手动允许。',
                              fallback: controller.openAppSettings,
                            ),
                          ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            _HintText(platformHint, key: SettingsKeepAliveSection.hintKey),
            const _HintText('应用更新下载/安装、内嵌 Agent 运行时安装与运行期间会自动开启前台服务。'),
            if (android) const _HintText('忽略电池优化可能增加耗电，需在系统对话框中确认。'),
            if (android && notificationsAllowed == false)
              const _HintText('未允许通知时，前台服务可能没有通知栏提示，服务是否运行以上方状态为准。'),
            if (lastError != null && lastError.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                child: Text(
                  lastError.trim(),
                  key: SettingsKeepAliveSection.errorKey,
                  style: _sans(
                    palette,
                    size: 12,
                    weight: FontWeight.w600,
                    color: palette.errorInk,
                  ),
                ),
              ),
            if (actionMessage != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                child: Text(
                  actionMessage,
                  key: SettingsKeepAliveSection.actionMessageKey,
                  style: _sans(
                    palette,
                    size: 12,
                    weight: FontWeight.w600,
                    color: palette.errorInk,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// 状态行：左侧名称、右侧当前状态值。
class _StatusRow extends StatelessWidget {
  const _StatusRow({
    super.key,
    required this.label,
    required this.value,
    this.highlight = false,
  });

  final String label;
  final String value;

  /// 值为真值态（运行中 / 已允许 / 已忽略）时用主题绿色强调。
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: kModuMinTapTarget),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                label,
                style: _sans(palette, size: 13, color: palette.muted),
              ),
            ),
            const SizedBox(width: 12),
            Text(
              value,
              style: _sans(
                palette,
                size: 13,
                weight: FontWeight.w600,
                color: highlight ? palette.green : palette.text,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 系统设置与权限动作按钮：最小触控高度 44，窄屏或文字放大时由 [Wrap] 换行。
class _ActionButton extends StatelessWidget {
  const _ActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 18),
      label: Text(label),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, kModuMinTapTarget),
        padding: const EdgeInsets.symmetric(horizontal: 14),
      ),
    );
  }
}

class _HintText extends StatelessWidget {
  const _HintText(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
      child: Text(
        text,
        style: _sans(palette, size: 12, color: palette.muted).copyWith(height: 1.5),
      ),
    );
  }
}

Widget _rowDivider(ModuPalette palette) {
  return Divider(height: 1, thickness: 1, color: palette.line);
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
