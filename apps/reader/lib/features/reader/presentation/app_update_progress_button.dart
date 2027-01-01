import 'package:material_ui/material_ui.dart';

import 'reader_theme.dart';

/// 下载达到 100% 后仍需校验，只有校验通过才能进入 [completed]。
enum AppUpdateProgressButtonPhase { ready, downloading, verifying, completed }

/// 更新动作按钮统一的圆角半径：设计稿规定「取消下载」与进度按钮同用 8px。
const double kAppUpdateActionRadius = 8;

/// 更新动作按钮的最小高度与最小触控热区（设计稿 44px）。
const double kAppUpdateActionMinHeight = 44;

/// 更新动作按钮共用的圆角形状：进度填充与文字都按这条边裁切。
const RoundedRectangleBorder kAppUpdateActionShape = RoundedRectangleBorder(
  borderRadius: BorderRadius.all(Radius.circular(kAppUpdateActionRadius)),
);

/// 覆盖主题默认的 14px 圆角与 46px 高度，让同一行的更新动作按钮保持一致；
/// [overrides] 用于叠加禁用、焦点等状态样式。
ButtonStyle appUpdateActionButtonStyle([ButtonStyle? overrides]) {
  const base = ButtonStyle(
    shape: WidgetStatePropertyAll<OutlinedBorder>(kAppUpdateActionShape),
    minimumSize: WidgetStatePropertyAll<Size>(
      Size(kAppUpdateActionMinHeight, kAppUpdateActionMinHeight),
    ),
    padding: WidgetStatePropertyAll<EdgeInsetsGeometry>(
      EdgeInsets.symmetric(horizontal: 20, vertical: 10),
    ),
  );
  return overrides == null ? base : base.merge(overrides);
}

/// 更新对话框的应用内下载按钮。由调用方驱动阶段，取消或重试时可重置进度。
///
/// 仅 [AppUpdateProgressButtonPhase.ready] 接受点击，传入空的 [onPressed] 可
/// 暂时禁用它。下载、校验和完成阶段始终禁止重复提交。
class AppUpdateProgressButton extends StatelessWidget {
  const AppUpdateProgressButton({
    super.key = const ValueKey<String>('app-update-download-button'),
    required this.onPressed,
    this.focusNode,
    this.phase = AppUpdateProgressButtonPhase.ready,
    this.progress = 0,
  });

  static const fillKey = ValueKey<String>('app-update-download-fill');

  /// 进度填充层的圆角裁剪，避免直角色块盖住按钮圆角。
  static const clipKey = ValueKey<String>('app-update-download-fill-clip');

  final VoidCallback? onPressed;
  final FocusNode? focusNode;
  final AppUpdateProgressButtonPhase phase;

  /// 下载比例 0 到 1，仅在 [AppUpdateProgressButtonPhase.downloading] 时使用。
  final double progress;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final target = switch (phase) {
      AppUpdateProgressButtonPhase.ready => 0.0,
      AppUpdateProgressButtonPhase.downloading => progress.clamp(0.0, 1.0),
      AppUpdateProgressButtonPhase.verifying ||
      AppUpdateProgressButtonPhase.completed => 1.0,
    };

    // 为四个汉字、图标与内边距预留同一宽度，窄屏由父级约束收紧。
    return SizedBox(
      width: 80 + 4 * MediaQuery.textScalerOf(context).scale(15),
      // 离开下载阶段就销毁补间动画，避免快速重下时闪现旧进度。
      child: reduceMotion || phase != AppUpdateProgressButtonPhase.downloading
          ? _button(target, reduceMotion: reduceMotion)
          : TweenAnimationBuilder<double>(
              tween: Tween<double>(end: target),
              duration: ReaderMotion.fast,
              curve: ReaderMotion.enter,
              builder: (_, value, _) => _button(value),
            ),
    );
  }

  static WidgetStateProperty<T?> _focused<T>(T value) {
    return WidgetStateProperty.resolveWith((states) {
      return states.contains(WidgetState.focused) &&
              !states.contains(WidgetState.disabled)
          ? value
          : null;
    });
  }

  Widget _button(double value, {bool reduceMotion = false}) {
    final ready = phase == AppUpdateProgressButtonPhase.ready;
    final downloading = phase == AppUpdateProgressButtonPhase.downloading;
    final completed = phase == AppUpdateProgressButtonPhase.completed;
    final percent = '${(value * 100).round()}%';
    // 读屏播报取目标进度而非补间中间值，避免下载时每帧都触发播报。
    final targetPercent = '${(progress.clamp(0.0, 1.0) * 100).round()}%';
    final label = switch (phase) {
      AppUpdateProgressButtonPhase.ready => '下载更新',
      AppUpdateProgressButtonPhase.downloading => percent,
      AppUpdateProgressButtonPhase.verifying => '校验中',
      AppUpdateProgressButtonPhase.completed => '下载完成',
    };

    return FilledButton(
      focusNode: focusNode,
      onPressed: ready ? onPressed : null,
      // FilledButton 默认 Clip.none：进度填充铺满按钮，不显式裁剪会露出直角色块。
      clipBehavior: Clip.antiAlias,
      style: appUpdateActionButtonStyle(
        ButtonStyle(
          animationDuration: reduceMotion || !ready ? Duration.zero : null,
          splashFactory: reduceMotion ? NoSplash.splashFactory : null,
          side: _focused(
            const BorderSide(
              color: ShelfPalette.accent,
              width: kModuFocusWidth,
            ),
          ),
          backgroundColor: _focused(ShelfPalette.surfaceHighest),
          foregroundColor: ready
              ? _focused(ShelfPalette.text)
              : const WidgetStatePropertyAll(ShelfPalette.onAccent),
          backgroundBuilder: ready
              ? null
              : (context, states, child) {
                  return ClipRRect(
                    key: clipKey,
                    borderRadius: BorderRadius.circular(kAppUpdateActionRadius),
                    child: Stack(
                      fit: StackFit.passthrough,
                      children: [
                        Positioned.fill(
                          child: FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: value,
                            child: ColoredBox(
                              key: fillKey,
                              color: completed
                                  ? ShelfPalette.celadon
                                  : ShelfPalette.accent,
                            ),
                          ),
                        ),
                        // 分界线经过文字时，两侧各用对应背景的高对比前景色。
                        if (downloading)
                          ShaderMask(
                            blendMode: BlendMode.srcIn,
                            shaderCallback: (bounds) => LinearGradient(
                              colors: const [
                                ShelfPalette.onAccent,
                                ShelfPalette.text,
                              ],
                              stops: [value, value],
                            ).createShader(bounds),
                            child: child,
                          )
                        else
                          child!,
                      ],
                    ),
                  );
                },
        ),
      ),
      child: Semantics(
        excludeSemantics: true,
        label: downloading ? '正在下载' : label,
        value: downloading ? targetPercent : null,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (ready || completed) ...[
                Icon(
                  ready ? Icons.download_rounded : Icons.check_rounded,
                  size: 18,
                ),
                const SizedBox(width: 8),
              ],
              Text(label),
            ],
          ),
        ),
      ),
    );
  }
}
