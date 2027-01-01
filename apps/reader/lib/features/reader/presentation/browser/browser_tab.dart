/// 「浏览器」tab（Phase 0）：内嵌网页浏览、把当前页交给 DSH 生成书源，
/// 并在 AI 操作网页时随时暂停或接管。
///
/// 设计依据：`docs/design/modu-ui-handoff/browser-source-generation/`（已确认稿）。
///
/// 状态语义：
/// - 「AI 可操作浏览器」开关默认关：关 = `BrowserService.takeOver()`（AI 工具调用
///   以 `aiPaused` 被拒），开 = `resumeAi()`；
/// - AI 操作中（`BrowserService.agentBusy`）显示赭石横幅与「接管」；
/// - 用户手动操作网页 / 地址栏 / 后退 / 前进 / 刷新时，AI 自动暂停 30 秒
///   （`takeOver()` + 倒计时恢复），继续手动操作重置倒计时；
/// - 点「接管」立即 `takeOver()`，横幅变灰、无接管按钮，30 秒后横幅消失且开关保持开启；
/// - 主按钮仅页面加载成功后可点：取快照 → `BrowserService.submitToDsh(makeSource)` →
///   SnackBar「已交给 DSH，在 AI 助手里让它读取浏览器请求」。
///
/// 平台门禁读 `PlatformCapabilities.browserTab`，不支持平台显示占位提示。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../../app/browser_webview.dart';
import '../../../../core/contracts/source_http_client.dart';
import '../../../../core/platform/platform_capabilities.dart';
import '../../../../services/browser/browser_service.dart';
import '../reader_theme.dart';
import 'browser_toolbar.dart';

/// 空态「打开示例书站」使用的示例地址（保留域，不指向真实站点）。
const String kBrowserExampleUrl = 'https://www.mohai-books.example/';

/// 地址栏内联错误（面向用户的中文提示）。
class BrowserAddressException implements Exception {
  const BrowserAddressException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 把地址栏输入规范化为可导航 URL（仅 http/https；缺协议补 `https://`）。
///
/// 非法时抛出 [BrowserAddressException]；此时调用方应保留原网页。
String normalizeBrowserAddress(String raw) {
  final input = raw.trim();
  if (input.isEmpty) {
    throw const BrowserAddressException('请输入网址。');
  }
  final schemeMatch = RegExp(
    r'^([a-zA-Z][a-zA-Z0-9+.-]*):',
  ).firstMatch(input);
  final String candidate;
  if (schemeMatch != null) {
    final scheme = schemeMatch.group(1)!.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      throw const BrowserAddressException(
        '仅支持 http / https 地址，例如 https://example.com',
      );
    }
    candidate = input;
  } else {
    candidate = 'https://$input';
  }
  try {
    validateBrowserUrl(candidate);
  } on BrowserInvalidUrlException {
    throw const BrowserAddressException('请输入完整网址，例如 https://example.com');
  }
  return candidate;
}

/// AI 操作横幅的三种状态。
enum BrowserAiTone { acting, paused, takenover }

class _HistoryEntry {
  const _HistoryEntry({required this.url, required this.title});

  final String url;
  final String title;
}

/// 「浏览器」tab。
class BrowserTab extends StatefulWidget {
  const BrowserTab({
    super.key,
    required this.browser,
    required this.cookieStore,
    this.capabilities,
    this.controller,
    this.browserViewBuilder,
    this.exampleUrl = kBrowserExampleUrl,
    this.pauseDuration = const Duration(seconds: 30),
  });

  /// 浏览器工具服务（AI 工具与待办队列共用；本页会 attach/detach 页面控制器）。
  final BrowserService browser;

  /// App 侧 Cookie 存储（注入 [BrowserWebViewController] 用于双向同步）。
  final CookieStore cookieStore;

  /// 平台能力覆盖（测试注入）；省略时读 [PlatformCapabilities.current]。
  final PlatformCapabilities? capabilities;

  /// 页面控制器覆盖（测试注入）；省略时由本页创建并在销毁时释放。
  final BrowserWebViewController? controller;

  /// 网页视图构建器覆盖（测试注入假视图）；省略时使用 [BrowserWebView]。
  final Widget Function(BuildContext context, BrowserWebViewController controller)?
  browserViewBuilder;

  /// 空态「打开示例书站」使用的地址。
  final String exampleUrl;

  /// 手动操作触发的 AI 暂停时长（默认 30 秒）。
  final Duration pauseDuration;

  @override
  State<BrowserTab> createState() => _BrowserTabState();
}

class _BrowserTabState extends State<BrowserTab> {
  late final BrowserWebViewController _controller;
  late final bool _ownsController;
  late final TextEditingController _addressController;
  late final FocusNode _addressFocusNode;

  final List<_HistoryEntry> _history = <_HistoryEntry>[];
  int _historyIndex = -1;
  bool _navigating = false;
  String? _addressError;

  bool _aiEnabled = false;
  BrowserAiTone? _aiTone;
  Timer? _pauseTimer;
  int _pauseSecondsLeft = 0;
  DateTime? _lastManualResetAt;
  bool _wasAgentBusy = false;
  bool _handingOff = false;

  PlatformCapabilities get _capabilities =>
      widget.capabilities ?? PlatformCapabilities.current;

  bool get _supported => _capabilities.browserTab.isAvailable;

  @override
  void initState() {
    super.initState();
    _addressController = TextEditingController();
    _addressFocusNode = FocusNode();
    final injected = widget.controller;
    _ownsController = injected == null;
    _controller =
        injected ?? BrowserWebViewController(cookieStore: widget.cookieStore);
    _controller.addListener(_onControllerChanged);
    _controller.onUserInteraction = _noteManualInteraction;
    if (_supported) {
      // 开关默认关：先接管，AI 工具在用户明确开启前一律被拒（aiPaused）。
      widget.browser.takeOver();
      widget.browser.attachController(_controller);
      // 同一个控制器同时实现 Cookie 同步适配器：让 AI 的 open / syncCookies
      // 能完成 App ↔ WebView 双向同步。
      widget.browser.attachCookieSync(_controller);
    }
    _wasAgentBusy = widget.browser.agentBusy;
    widget.browser.addListener(_onBrowserChanged);
  }

  @override
  void dispose() {
    _cancelPauseTimer();
    widget.browser.removeListener(_onBrowserChanged);
    _controller.removeListener(_onControllerChanged);
    if (_controller.onUserInteraction == _noteManualInteraction) {
      _controller.onUserInteraction = null;
    }
    if (_supported && _ownsController) {
      widget.browser.detachCookieSync();
      widget.browser.detachController();
    }
    if (_ownsController) {
      _controller.dispose();
    }
    _addressController.dispose();
    _addressFocusNode.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // 控制器状态
  // ---------------------------------------------------------------------------

  void _onControllerChanged() {
    if (!mounted) return;
    final c = _controller;
    if (c.phase == BrowserLoadPhase.loaded && c.url.isNotEmpty) {
      _recordHistory(c.url, c.title);
      _addressError = null;
    }
    if (c.url.isNotEmpty &&
        c.phase != BrowserLoadPhase.idle &&
        !_addressFocusNode.hasFocus &&
        _addressController.text != c.url) {
      _setAddressText(c.url);
    }
    setState(() {});
  }

  void _recordHistory(String url, String title) {
    final entry = _HistoryEntry(url: url, title: title);
    if (_historyIndex >= 0 &&
        _historyIndex < _history.length &&
        _history[_historyIndex].url == url) {
      _history[_historyIndex] = entry;
      return;
    }
    if (_historyIndex >= 0 &&
        _historyIndex + 1 < _history.length &&
        _history[_historyIndex + 1].url == url) {
      _historyIndex += 1;
      _history[_historyIndex] = entry;
      return;
    }
    if (_historyIndex > 0 && _history[_historyIndex - 1].url == url) {
      _historyIndex -= 1;
      _history[_historyIndex] = entry;
      return;
    }
    final next = _historyIndex + 1;
    if (next < _history.length) {
      _history.removeRange(next, _history.length);
    }
    _history.add(entry);
    _historyIndex = _history.length - 1;
  }

  void _setAddressText(String text) {
    _addressController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  String _pageTitle(BrowserLoadPhase phase, String title, String url) {
    switch (phase) {
      case BrowserLoadPhase.idle:
        return '浏览器';
      case BrowserLoadPhase.loading:
        return '正在加载…';
      case BrowserLoadPhase.failed:
        return '无法打开网页';
      case BrowserLoadPhase.loaded:
        if (title.trim().isNotEmpty) return title.trim();
        final host = Uri.tryParse(url)?.host ?? '';
        return host.isEmpty ? '浏览器' : host;
    }
  }

  // ---------------------------------------------------------------------------
  // 地址栏与导航
  // ---------------------------------------------------------------------------

  void _onAddressChanged(String value) {
    _noteManualInteraction();
    if (_addressError != null) {
      setState(() => _addressError = null);
    }
  }

  Future<void> _openAddress(String raw) async {
    final String target;
    try {
      target = normalizeBrowserAddress(raw);
    } on BrowserAddressException catch (error) {
      if (!mounted) return;
      // 非法地址：红框 + 内联提示，保留原网页。
      setState(() => _addressError = error.message);
      return;
    }
    _noteManualInteraction();
    if (!mounted) return;
    await _loadTarget(target);
  }

  Future<void> _loadTarget(String target) async {
    if (_navigating) {
      try {
        await _controller.stopLoading();
      } catch (_) {
        // 旧加载取消失败不影响新导航。
      }
    }
    if (!mounted) return;
    setState(() => _addressError = null);
    _setAddressText(target);
    _addressFocusNode.unfocus();
    _navigating = true;
    try {
      try {
        await _controller.syncAppCookiesToWebView(target);
      } catch (_) {
        // Cookie 同步失败不阻断导航。
      }
      await _controller.loadUrl(target);
    } on BrowserCancelledException {
      // 用户停止 / 接管：控制器已回到上一成功页或空态。
    } on BrowserException catch (error) {
      if (!mounted) return;
      if (_controller.phase != BrowserLoadPhase.failed) {
        _controller.reportLoadFailed(
          BrowserLoadFailure(
            url: target,
            code: error.code.name,
            description: error.message,
          ),
        );
      }
    } catch (_) {
      if (!mounted) return;
      if (_controller.phase != BrowserLoadPhase.failed) {
        _controller.reportLoadFailed(
          BrowserLoadFailure(url: target, code: 'ERR_LOAD_FAILED'),
        );
      }
    } finally {
      _navigating = false;
    }
    if (!mounted) return;
    final c = _controller;
    if (c.phase == BrowserLoadPhase.loaded) {
      try {
        await _controller.syncWebViewCookiesToApp(c.url);
      } catch (_) {
        // Cookie 回写失败不阻断页面。
      }
    }
  }

  void _goBack() {
    if (_historyIndex <= 0) return;
    _noteManualInteraction();
    _historyIndex -= 1;
    unawaited(_loadTarget(_history[_historyIndex].url));
  }

  void _goForward() {
    if (_historyIndex < 0 || _historyIndex >= _history.length - 1) return;
    _noteManualInteraction();
    _historyIndex += 1;
    unawaited(_loadTarget(_history[_historyIndex].url));
  }

  void _reload() {
    _noteManualInteraction();
    final current = _controller.url.isNotEmpty
        ? _controller.url
        : _addressController.text.trim();
    if (current.isEmpty) {
      _addressFocusNode.requestFocus();
      return;
    }
    unawaited(_loadTarget(current));
  }

  void _stop() {
    _noteManualInteraction();
    unawaited(_controller.stopLoading());
  }

  void _retry() {
    _noteManualInteraction();
    final target = _controller.url.isNotEmpty
        ? _controller.url
        : _addressController.text.trim();
    if (target.isEmpty) {
      _editAddress();
      return;
    }
    unawaited(_loadTarget(target));
  }

  void _editAddress() {
    _addressFocusNode.requestFocus();
    final text = _addressController.text;
    _addressController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: text.length,
    );
  }

  void _openExample() {
    unawaited(_openAddress(widget.exampleUrl));
  }

  // ---------------------------------------------------------------------------
  // AI 可操作浏览器：开关 / 手动暂停 / 接管
  // ---------------------------------------------------------------------------

  void _onBrowserChanged() {
    final busy = widget.browser.agentBusy;
    final started = busy && !_wasAgentBusy;
    _wasAgentBusy = busy;
    if (!mounted) return;
    setState(() {
      if (!_aiEnabled) {
        _aiTone = null;
      } else if (_aiTone == BrowserAiTone.acting && !busy) {
        _aiTone = null;
      } else if (_aiTone == null && started) {
        _aiTone = BrowserAiTone.acting;
      }
    });
  }

  void _setAiEnabled(bool enabled) {
    if (enabled == _aiEnabled) return;
    final wasActive = _aiTone != null;
    if (enabled) {
      _cancelPauseTimer();
      setState(() {
        _aiEnabled = true;
        _aiTone = null;
        _pauseSecondsLeft = 0;
      });
      widget.browser.resumeAi();
    } else {
      _cancelPauseTimer();
      setState(() {
        _aiEnabled = false;
        _aiTone = null;
        _pauseSecondsLeft = 0;
      });
      widget.browser.takeOver();
      if (wasActive) {
        _showSnack('已关闭 AI 可操作浏览器，AI 操作已结束');
      }
    }
  }

  void _noteManualInteraction() {
    if (!mounted || !_aiEnabled) return;
    if (_aiTone == BrowserAiTone.takenover) return;
    final now = DateTime.now();
    final last = _lastManualResetAt;
    if (_aiTone == BrowserAiTone.paused) {
      if (last != null &&
          now.difference(last) < const Duration(milliseconds: 800)) {
        return;
      }
      _lastManualResetAt = now;
      _startPauseCountdown(BrowserAiTone.paused);
      return;
    }
    if (_aiTone == BrowserAiTone.acting || widget.browser.agentBusy) {
      _lastManualResetAt = now;
      widget.browser.takeOver();
      _startPauseCountdown(BrowserAiTone.paused);
    }
  }

  void _takeOver() {
    _lastManualResetAt = null;
    widget.browser.takeOver();
    _startPauseCountdown(BrowserAiTone.takenover);
  }

  void _startPauseCountdown(BrowserAiTone tone) {
    _cancelPauseTimer();
    final seconds = widget.pauseDuration.inSeconds;
    setState(() {
      _aiTone = tone;
      _pauseSecondsLeft = seconds;
    });
    if (seconds <= 0) {
      _finishPause();
      return;
    }
    _pauseTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_pauseSecondsLeft <= 1) {
        timer.cancel();
        _pauseTimer = null;
        _finishPause();
        return;
      }
      setState(() => _pauseSecondsLeft -= 1);
    });
  }

  void _finishPause() {
    if (!mounted) return;
    setState(() {
      _aiTone = null;
      _pauseSecondsLeft = 0;
    });
    // 倒计时结束：恢复 AI 授权（开关保持开启），但不自动恢复已取消的操作。
    if (_aiEnabled) {
      widget.browser.resumeAi();
    }
  }

  void _cancelPauseTimer() {
    _pauseTimer?.cancel();
    _pauseTimer = null;
  }

  // ---------------------------------------------------------------------------
  // 交给 DSH 生成书源
  // ---------------------------------------------------------------------------

  Future<void> _handOffToDsh() async {
    if (_handingOff || !_controller.canHandoff) return;
    setState(() => _handingOff = true);
    try {
      BrowserSnapshot snapshot;
      try {
        snapshot = await widget.browser.snapshot();
      } on BrowserException catch (error) {
        if (error.code != BrowserErrorCode.aiPaused) rethrow;
        // 开关默认关时 BrowserService 以 aiPaused 拒绝所有页面操作；用户主动
        // 「交给 DSH」不属于 AI 操作，直接读页面控制器快照。
        snapshot = await _controller.snapshot();
      }
      final pageUrl = snapshot.url.trim().isNotEmpty
          ? snapshot.url.trim()
          : _controller.url;
      final pageTitle = snapshot.title.trim().isNotEmpty
          ? snapshot.title.trim()
          : _controller.title;
      widget.browser.submitToDsh(
        kind: PendingBrowserRequestKind.makeSource,
        url: pageUrl,
        title: pageTitle,
        text: snapshot.text,
      );
      _showSnack('已交给 DSH，在 AI 助手里让它读取浏览器请求');
    } on BrowserException catch (error) {
      _showSnack('交给 DSH 失败：${error.message}');
    } catch (_) {
      _showSnack('交给 DSH 失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _handingOff = false);
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 4)),
    );
  }

  // ---------------------------------------------------------------------------
  // 构建
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final caps = _capabilities;
    if (!caps.browserTab.isAvailable) {
      return _BrowserNotice(
        key: const ValueKey<String>('browser-unsupported-platform'),
        icon: Icons.desktop_access_disabled_outlined,
        title: '当前平台暂不支持内嵌浏览器',
        message: caps.browserTab == CapabilityStatus.planned
            ? '当前平台的内嵌浏览器仍在规划中；Android、iOS、Windows 与 macOS 已可用。'
            : '当前平台没有可用的内嵌网页组件；Android、iOS、Windows 与 macOS 已可用。',
      );
    }

    final palette = ModuPalette.of(context);
    final compact = MediaQuery.sizeOf(context).width < 600;
    final c = _controller;
    final queueCount = widget.browser
        .listPendingRequests()
        .where((r) => r.status == PendingBrowserRequestStatus.pending)
        .length;
    final pageTitle = _pageTitle(c.phase, c.title, c.url);
    final canHandoff = c.canHandoff && !_handingOff;

    final handoff = _PrimaryActionButton(
      buttonKey: const ValueKey<String>('browser-handoff'),
      label: '交给 DSH 生成书源',
      icon: compact ? null : Icons.auto_awesome_outlined,
      onPressed: canHandoff ? () => unawaited(_handOffToDsh()) : null,
      tooltip: c.canHandoff ? null : '先打开一个网页，才能交给 DSH 生成书源',
      palette: palette,
      expand: compact,
      compact: compact,
    );

    return ColoredBox(
      color: palette.paper,
      child: Column(
        children: <Widget>[
          Expanded(
            child: Padding(
              padding: compact
                  ? const EdgeInsets.fromLTRB(12, 2, 12, 0)
                  : const EdgeInsets.fromLTRB(26, 18, 26, 0),
              child: Column(
                children: <Widget>[
                  BrowserToolbar(
                    addressController: _addressController,
                    addressFocusNode: _addressFocusNode,
                    isLoading: c.isLoading,
                    canGoBack: _historyIndex > 0,
                    canGoForward:
                        _historyIndex >= 0 && _historyIndex < _history.length - 1,
                    onBack: _goBack,
                    onForward: _goForward,
                    onReload: _reload,
                    onStop: _stop,
                    onSubmitted: (value) => unawaited(_openAddress(value)),
                    onChanged: _onAddressChanged,
                    addressError: _addressError,
                    trailing: compact ? null : handoff,
                  ),
                  const SizedBox(height: 8),
                  _buildContextRow(
                    palette: palette,
                    compact: compact,
                    pageTitle: pageTitle,
                    queueCount: queueCount,
                  ),
                  if (_aiTone != null) ...<Widget>[
                    const SizedBox(height: 10),
                    _AiBanner(
                      tone: _aiTone!,
                      secondsLeft: _pauseSecondsLeft,
                      compact: compact,
                      onTakeOver: _takeOver,
                      palette: palette,
                    ),
                  ],
                  SizedBox(height: compact ? 8 : 10),
                  Expanded(child: _buildViewport(palette, compact)),
                  if (compact) const SizedBox(height: 8),
                ],
              ),
            ),
          ),
          if (compact) _buildDock(palette, handoff),
        ],
      ),
    );
  }

  Widget _buildContextRow({
    required ModuPalette palette,
    required bool compact,
    required String pageTitle,
    required int queueCount,
  }) {
    return Container(
      padding: EdgeInsets.only(top: 4, bottom: compact ? 8 : 10),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: palette.line)),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Row(
                children: <Widget>[
                  Flexible(
                    child: Text(
                      pageTitle,
                      key: const ValueKey<String>('browser-page-title'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: kReaderSerifFallback.first,
                        fontFamilyFallback: kReaderSerifFallback,
                        fontSize: compact ? 15 : 17,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.3,
                        color: palette.ink,
                      ),
                    ),
                  ),
                  if (queueCount > 0) ...<Widget>[
                    const SizedBox(width: 10),
                    _QueueChip(count: queueCount, palette: palette),
                  ],
                ],
              ),
            ),
          ),
          if (!compact)
            _AiToggle(
              value: _aiEnabled,
              onChanged: _setAiEnabled,
              palette: palette,
              compact: false,
            ),
        ],
      ),
    );
  }

  Widget _buildViewport(ModuPalette palette, bool compact) {
    final radius = compact
        ? BorderRadius.circular(12)
        : const BorderRadius.vertical(top: Radius.circular(14));
    final c = _controller;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: radius,
        border: Border.all(color: palette.line),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          // 网页视图始终挂载：保留页面上下文，也让 AI 工具随时可用。
          _buildWebView(),
          if (c.phase == BrowserLoadPhase.idle)
            _EmptyState(onOpenExample: _openExample, palette: palette),
          if (c.phase == BrowserLoadPhase.loading)
            _LoadingState(host: c.host, palette: palette),
          if (c.phase == BrowserLoadPhase.failed)
            _ErrorState(
              failure: c.failure,
              onRetry: _retry,
              onEditAddress: _editAddress,
              palette: palette,
            ),
        ],
      ),
    );
  }

  Widget _buildWebView() {
    final builder = widget.browserViewBuilder;
    if (builder != null) return builder(context, _controller);
    return BrowserWebView(controller: _controller);
  }

  Widget _buildDock(ModuPalette palette, Widget handoff) {
    final toggle = _AiToggle(
      value: _aiEnabled,
      onChanged: _setAiEnabled,
      palette: palette,
      compact: true,
    );
    return Container(
      decoration: BoxDecoration(
        color: palette.surface,
        border: Border(top: BorderSide(color: palette.line)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth < 336) {
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Align(alignment: Alignment.centerLeft, child: toggle),
                    const SizedBox(height: 6),
                    handoff,
                  ],
                );
              }
              return Row(
                children: <Widget>[
                  toggle,
                  const SizedBox(width: 8),
                  Expanded(child: handoff),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 子组件
// -----------------------------------------------------------------------------

class _PrimaryActionButton extends StatelessWidget {
  const _PrimaryActionButton({
    required this.buttonKey,
    required this.label,
    required this.onPressed,
    required this.palette,
    this.icon,
    this.tooltip,
    this.expand = false,
    this.compact = false,
  });

  final Key buttonKey;
  final String label;
  final VoidCallback? onPressed;
  final ModuPalette palette;
  final IconData? icon;
  final String? tooltip;
  final bool expand;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final content = Row(
      mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        if (icon != null) ...<Widget>[
          Icon(icon, size: 18),
          const SizedBox(width: 8),
        ],
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: compact ? 13 : 14,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
    final button = FilledButton(
      key: buttonKey,
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: palette.green,
        foregroundColor: palette.onGreen,
        disabledBackgroundColor: palette.green.withValues(alpha: 0.42),
        disabledForegroundColor: palette.onGreen,
        minimumSize: const Size(0, 44),
        padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
      child: content,
    );
    if (tooltip == null) return button;
    return Tooltip(message: tooltip!, child: button);
  }
}

class _AiToggle extends StatelessWidget {
  const _AiToggle({
    required this.value,
    required this.onChanged,
    required this.palette,
    required this.compact,
  });

  final bool value;
  final ValueChanged<bool> onChanged;
  final ModuPalette palette;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => onChanged(!value),
      borderRadius: BorderRadius.circular(10),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Padding(
          padding: EdgeInsets.only(left: compact ? 0 : 8, right: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                'AI 可操作浏览器',
                style: TextStyle(
                  fontSize: compact ? 12 : 13,
                  fontWeight: FontWeight.w500,
                  color: palette.text,
                ),
              ),
              const SizedBox(width: 6),
              Transform.scale(
                scale: 0.8,
                child: Switch(
                  key: const ValueKey<String>('browser-ai-switch'),
                  value: value,
                  onChanged: onChanged,
                  activeThumbColor: palette.onGreen,
                  activeTrackColor: palette.green,
                  inactiveThumbColor: const Color(0xFFFBFAF2),
                  inactiveTrackColor: palette.line,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  trackOutlineColor: WidgetStatePropertyAll<Color>(
                    Colors.transparent,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QueueChip extends StatelessWidget {
  const _QueueChip({required this.count, required this.palette});

  final int count;
  final ModuPalette palette;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey<String>('browser-queue-chip'),
      height: 24,
      padding: const EdgeInsets.symmetric(horizontal: 9),
      decoration: BoxDecoration(
        color: palette.accentSoft,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(Icons.inbox_outlined, size: 13, color: palette.ink),
          const SizedBox(width: 4),
          Text(
            '待办 $count',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: palette.ink,
            ),
          ),
        ],
      ),
    );
  }
}

class _AiBanner extends StatelessWidget {
  const _AiBanner({
    required this.tone,
    required this.secondsLeft,
    required this.compact,
    required this.onTakeOver,
    required this.palette,
  });

  final BrowserAiTone tone;
  final int secondsLeft;
  final bool compact;
  final VoidCallback onTakeOver;
  final ModuPalette palette;

  @override
  Widget build(BuildContext context) {
    final Color background;
    final Color bar;
    final Color iconColor;
    final IconData icon;
    final String title;
    final String subtitle;
    switch (tone) {
      case BrowserAiTone.acting:
        background = palette.accentSoft;
        bar = palette.accent;
        iconColor = palette.green;
        icon = Icons.auto_awesome_outlined;
        title = 'AI 正在操作…';
        subtitle = '正在浏览器里执行操作，你随时可以接管。';
      case BrowserAiTone.paused:
        background = palette.greenSoft;
        bar = palette.green;
        iconColor = palette.green;
        icon = Icons.pause_circle_outline;
        title = 'AI 已暂停 · $secondsLeft 秒后继续';
        subtitle = '继续手动操作会重新计时。';
      case BrowserAiTone.takenover:
        background = palette.soft;
        bar = palette.muted;
        iconColor = palette.muted;
        icon = Icons.pan_tool_outlined;
        title = '已接管浏览器 · AI 暂停 $secondsLeft 秒';
        subtitle = 'AI 工具已立即返回「用户已接管」。';
    }
    return Container(
      key: const ValueKey<String>('browser-ai-banner'),
      padding: EdgeInsets.fromLTRB(10, compact ? 6 : 8, compact ? 6 : 8, compact ? 6 : 8),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 3,
            height: compact ? 28 : 32,
            decoration: BoxDecoration(
              color: bar,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Container(
            width: compact ? 28 : 32,
            height: compact ? 28 : 32,
            decoration: BoxDecoration(
              color: palette.surface,
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: compact ? 15 : 17, color: iconColor),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  title,
                  style: TextStyle(
                    fontSize: compact ? 13 : 14,
                    fontWeight: FontWeight.w600,
                    height: 1.4,
                    color: palette.ink,
                  ),
                ),
                if (!compact) ...<Widget>[
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.45,
                      color: palette.muted,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (tone != BrowserAiTone.takenover) ...<Widget>[
            const SizedBox(width: 8),
            FilledButton(
              key: const ValueKey<String>('browser-takeover'),
              onPressed: onTakeOver,
              style: FilledButton.styleFrom(
                backgroundColor: palette.accent,
                foregroundColor: palette.onGreen,
                minimumSize: const Size(0, 44),
                padding: const EdgeInsets.symmetric(horizontal: 18),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                textStyle: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: const Text('接管'),
            ),
          ],
        ],
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.onOpenExample, required this.palette});

  final VoidCallback onOpenExample;
  final ModuPalette palette;

  @override
  Widget build(BuildContext context) {
    return _StatePanel(
      key: const ValueKey<String>('browser-empty'),
      palette: palette,
      children: <Widget>[
        _StateGlyph(
          icon: Icons.web_asset_outlined,
          color: palette.muted,
          background: palette.soft,
        ),
        const SizedBox(height: 16),
        _StateTitle(text: '还没有打开网页', palette: palette),
        const SizedBox(height: 8),
        _StateText(
          text: '在地址栏输入网址开始浏览。仅支持 http 与 https 页面；只输入域名会自动补上 https://。',
          palette: palette,
        ),
        const SizedBox(height: 18),
        FilledButton(
          key: const ValueKey<String>('browser-open-example'),
          onPressed: onOpenExample,
          style: FilledButton.styleFrom(
            backgroundColor: palette.green,
            foregroundColor: palette.onGreen,
            minimumSize: const Size(0, 44),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          child: const Text('打开示例书站'),
        ),
      ],
    );
  }
}

class _LoadingState extends StatelessWidget {
  const _LoadingState({required this.host, required this.palette});

  final String host;
  final ModuPalette palette;

  @override
  Widget build(BuildContext context) {
    return _StatePanel(
      key: const ValueKey<String>('browser-loading'),
      palette: palette,
      children: <Widget>[
        SizedBox(
          width: 30,
          height: 30,
          child: CircularProgressIndicator(
            strokeWidth: 3,
            color: palette.accent,
            backgroundColor: palette.line,
          ),
        ),
        const SizedBox(height: 16),
        _StateTitle(text: '正在加载…', palette: palette),
        if (host.isNotEmpty) ...<Widget>[
          const SizedBox(height: 10),
          _StateDetail(text: host, palette: palette),
        ],
      ],
    );
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({
    required this.failure,
    required this.onRetry,
    required this.onEditAddress,
    required this.palette,
  });

  final BrowserLoadFailure? failure;
  final VoidCallback onRetry;
  final VoidCallback onEditAddress;
  final ModuPalette palette;

  @override
  Widget build(BuildContext context) {
    final detail = failure?.detail ?? '';
    return _StatePanel(
      key: const ValueKey<String>('browser-error'),
      palette: palette,
      children: <Widget>[
        _StateGlyph(
          icon: Icons.error_outline,
          color: palette.errorInk,
          background: palette.errorInk.withValues(alpha: 0.12),
        ),
        const SizedBox(height: 16),
        _StateTitle(text: '网页加载失败', palette: palette),
        const SizedBox(height: 8),
        _StateText(text: '请检查网络连接，或确认网址是否正确。', palette: palette),
        if (detail.isNotEmpty) ...<Widget>[
          const SizedBox(height: 10),
          _StateDetail(text: detail, palette: palette),
        ],
        const SizedBox(height: 18),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.center,
          children: <Widget>[
            FilledButton(
              key: const ValueKey<String>('browser-retry'),
              onPressed: onRetry,
              style: FilledButton.styleFrom(
                backgroundColor: palette.green,
                foregroundColor: palette.onGreen,
                minimumSize: const Size(0, 44),
                padding: const EdgeInsets.symmetric(horizontal: 18),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              child: const Text('重试'),
            ),
            OutlinedButton(
              key: const ValueKey<String>('browser-edit-address'),
              onPressed: onEditAddress,
              style: OutlinedButton.styleFrom(
                foregroundColor: palette.ink,
                backgroundColor: palette.surface,
                side: BorderSide(color: palette.line),
                minimumSize: const Size(0, 44),
                padding: const EdgeInsets.symmetric(horizontal: 18),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              child: const Text('修改网址'),
            ),
          ],
        ),
      ],
    );
  }
}

class _StatePanel extends StatelessWidget {
  const _StatePanel({
    super.key,
    required this.palette,
    required this.children,
  });

  final ModuPalette palette;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: palette.surface,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: children,
          ),
        ),
      ),
    );
  }
}

class _StateGlyph extends StatelessWidget {
  const _StateGlyph({
    required this.icon,
    required this.color,
    required this.background,
  });

  final IconData icon;
  final Color color;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 64,
      height: 64,
      decoration: BoxDecoration(color: background, shape: BoxShape.circle),
      child: Icon(icon, size: 30, color: color),
    );
  }
}

class _StateTitle extends StatelessWidget {
  const _StateTitle({required this.text, required this.palette});

  final String text;
  final ModuPalette palette;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      textAlign: TextAlign.center,
      style: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w700,
        height: 1.5,
        color: palette.ink,
      ),
    );
  }
}

class _StateText extends StatelessWidget {
  const _StateText({required this.text, required this.palette});

  final String text;
  final ModuPalette palette;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 300),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 13, height: 1.65, color: palette.muted),
      ),
    );
  }
}

class _StateDetail extends StatelessWidget {
  const _StateDetail({required this.text, required this.palette});

  final String text;
  final ModuPalette palette;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 11, color: palette.muted),
      ),
    );
  }
}

/// 平台能力不支持时的占位提示。
class _BrowserNotice extends StatelessWidget {
  const _BrowserNotice({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return SizedBox.expand(
      child: ColoredBox(
        color: palette.paper,
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(icon, size: 40, color: palette.muted),
                    const SizedBox(height: 16),
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: palette.ink,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      message,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: palette.muted),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
