/// 「浏览器」tab 的工具行：后退 / 前进 / 刷新（加载中变停止）+ 地址栏 +
/// 2px 不定进度条 + 内联地址错误。
///
/// 宽屏下 [trailing] 放「交给 DSH 生成书源」主按钮（与地址栏同一行）；窄屏由
/// BrowserTab 把主按钮移到底部工具条，[trailing] 传 null。
library;

import 'package:material_ui/material_ui.dart';

import '../reader_theme.dart';

/// 浏览器工具行。
class BrowserToolbar extends StatelessWidget {
  const BrowserToolbar({
    super.key,
    required this.addressController,
    required this.addressFocusNode,
    required this.isLoading,
    required this.canGoBack,
    required this.canGoForward,
    required this.onBack,
    required this.onForward,
    required this.onReload,
    required this.onStop,
    required this.onSubmitted,
    this.onChanged,
    this.addressError,
    this.trailing,
  });

  final TextEditingController addressController;
  final FocusNode addressFocusNode;

  /// 是否正在加载：刷新按钮变停止，并显示 2px 不定进度条。
  final bool isLoading;

  final bool canGoBack;
  final bool canGoForward;
  final VoidCallback onBack;
  final VoidCallback onForward;
  final VoidCallback onReload;
  final VoidCallback onStop;
  final ValueChanged<String> onSubmitted;
  final ValueChanged<String>? onChanged;

  /// 内联地址错误（仅 http/https 校验失败时非空）。
  final String? addressError;

  /// 工具行右侧附加控件（宽屏主按钮）。
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final errorText = addressError?.trim() ?? '';
    final hasError = errorText.isNotEmpty;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            _ToolIconButton(
              key: const ValueKey<String>('browser-back'),
              icon: Icons.arrow_back,
              tooltip: '后退',
              onPressed: canGoBack ? onBack : null,
              palette: palette,
            ),
            _ToolIconButton(
              key: const ValueKey<String>('browser-forward'),
              icon: Icons.arrow_forward,
              tooltip: '前进',
              onPressed: canGoForward ? onForward : null,
              palette: palette,
            ),
            _ToolIconButton(
              key: const ValueKey<String>('browser-reload'),
              icon: isLoading ? Icons.close : Icons.refresh,
              tooltip: isLoading ? '停止加载' : '刷新',
              onPressed: isLoading ? onStop : onReload,
              palette: palette,
            ),
            const SizedBox(width: 6),
            Expanded(child: _buildAddressField(palette, hasError)),
            if (trailing != null) ...<Widget>[
              const SizedBox(width: 12),
              trailing!,
            ],
          ],
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 2,
          child: isLoading
              ? ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    key: const ValueKey<String>('browser-progress'),
                    minHeight: 2,
                    color: palette.accent,
                    backgroundColor: Colors.transparent,
                    semanticsLabel: '页面加载进度',
                  ),
                )
              : null,
        ),
        if (hasError)
          Padding(
            padding: const EdgeInsets.only(top: 6, left: 2, right: 2),
            child: Row(
              key: const ValueKey<String>('browser-address-error'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(Icons.error_outline, size: 14, color: palette.errorInk),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    errorText,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.5,
                      color: palette.errorInk,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildAddressField(ModuPalette palette, bool hasError) {
    return ListenableBuilder(
      listenable: addressFocusNode,
      builder: (context, _) {
        final focused = addressFocusNode.hasFocus;
        final borderColor = hasError
            ? palette.errorInk
            : (focused ? palette.green : palette.line);
        final glowColor = hasError
            ? palette.errorInk.withValues(alpha: 0.14)
            : (focused ? palette.greenSoft : Colors.transparent);
        return Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: palette.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: borderColor),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: glowColor,
                spreadRadius: 3,
                blurRadius: 0,
              ),
            ],
          ),
          child: Row(
            children: <Widget>[
              Icon(Icons.public_outlined, size: 18, color: palette.muted),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  key: const ValueKey<String>('browser-address'),
                  controller: addressController,
                  focusNode: addressFocusNode,
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.go,
                  autocorrect: false,
                  enableSuggestions: false,
                  textAlignVertical: TextAlignVertical.center,
                  style: TextStyle(fontSize: 14, color: palette.ink),
                  cursorColor: palette.green,
                  decoration: InputDecoration(
                    isCollapsed: true,
                    border: InputBorder.none,
                    contentPadding: EdgeInsets.zero,
                    hintText: '输入网址，例如 example.com',
                    hintStyle: TextStyle(fontSize: 14, color: palette.muted),
                  ),
                  onChanged: onChanged,
                  onSubmitted: onSubmitted,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ToolIconButton extends StatelessWidget {
  const _ToolIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    required this.palette,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final ModuPalette palette;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: onPressed,
      tooltip: tooltip,
      icon: Icon(icon, size: 20),
      color: palette.ink,
      disabledColor: palette.ink.withValues(alpha: 0.34),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 44, height: 44),
      style: IconButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        backgroundColor: Colors.transparent,
      ),
    );
  }
}
