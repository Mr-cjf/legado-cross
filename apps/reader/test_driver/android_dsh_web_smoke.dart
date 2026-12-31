// Android 真实内嵌 WebView 验收入口（专用测试 APK，不进入产品 main）。
// 构建：flutter build apk --debug --target test_driver/android_dsh_web_smoke.dart
// 运行后过滤日志：adb logcat -s flutter | grep ANDROID_DSH_WEB_SMOKE
// 仅观察固定阶段/布尔结论；禁止输出 URL、token、页面正文或原始异常。
// 无模型请求、无真实凭据；独占临时目录，不读取产品数据。
// 本入口不替代 android_dsh_smoke.dart 的 MCP、升级和回退验收。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:legado_cross/app/app_runtime.dart';
import 'package:legado_cross/features/reader/application/agent_integration_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/services/agent_host/agent_host.dart';
import 'package:legado_cross/services/agent_host/runtime_update_backend.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:webview_flutter/webview_flutter.dart';

const _prefix = 'ANDROID_DSH_WEB_SMOKE';
const _readyTimeout = Duration(minutes: 20);
const _renderTimeout = Duration(seconds: 90);

void _log(String fixedMessage) {
  // 只能传入本文件定义的固定消息，不得传入运行时地址或错误内容。
  // ignore: avoid_print
  print('$_prefix $fixedMessage');
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const _WebSmokeApp());
}

class _WebSmokeApp extends StatefulWidget {
  const _WebSmokeApp();

  @override
  State<_WebSmokeApp> createState() => _WebSmokeAppState();
}

class _WebSmokeAppState extends State<_WebSmokeApp> {
  final _webKey = GlobalKey();
  WebViewController? _web;
  String _status = '准备 Android WebView 验收';
  bool _mainFrameFailed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_run()));
  }

  Future<void> _run() async {
    AppRuntime? runtime;
    AgentIntegrationController? controller;
    Directory? root;
    final ports = <int>{};
    var passed = false;
    var hostStopped = false;
    var stage = 'platform';
    try {
      if (!Platform.isAndroid) throw StateError('android_only');
      stage = 'runtime';
      final temp = await getTemporaryDirectory();
      // createTemp 避免与旧驱动或另一轮验收争用；不删除任何已有目录。
      root = await Directory('${temp.path}/android_dsh_web_smoke_')
          .createTemp();
      runtime = await AppRuntime.create(
        dataDirectory: root.path,
        runtimeManifest: null,
      );
      controller = AgentIntegrationController(
        host: ServiceHostAgentHost(runtime.host),
        credentials: runtime.credentials,
        draftService: runtime.draftService,
        repository: runtime.services.repository,
        storage: InMemoryReaderStorage(),
        embeddedAgentHost: runtime.embeddedAgentHost,
        runtimeManifest: runtime.runtimeManifest,
        runtimeLocator: runtime.runtimeLocator,
        runtimeInstaller: runtime.runtimeInstaller,
        agentSessionStore: runtime.agentSessionStore,
        agentHostConfigStore: runtime.agentHostConfigStore,
        modelCredentialsStore: runtime.modelCredentialsStore,
        agentHostLayout: runtime.agentHostLayout,
      );
      await controller.init();
      await controller.setRuntimeUpdatePolicy(RuntimeUpdatePolicy.manual);
      if (!controller.embeddedAndroid ||
          runtime.runtimeLocator is! EmbeddedAndroidRuntime) {
        throw StateError('production_android_backend_required');
      }
      _log('[STAGE] runtime productionAndroid=true isolatedData=true');

      stage = 'host_ready';
      await controller.setMode(AgentMode.embedded).timeout(_readyTimeout);
      final deadline = DateTime.now().add(const Duration(seconds: 30));
      while (controller.embeddedWebUri == null) {
        if (controller.embeddedError != null ||
            DateTime.now().isAfter(deadline)) {
          throw StateError('web_not_ready');
        }
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      final uri = controller.embeddedWebUri!;
      if (!controller.embeddedReady ||
          uri.scheme != 'http' ||
          uri.host != '127.0.0.1' ||
          uri.port <= 0) {
        throw StateError('unexpected_web_endpoint');
      }
      ports.add(uri.port);
      ports.add(runtime.host.mcpPort);
      ports.add(runtime.host.debugWsPort ?? 0);
      _log('[STAGE] host_ready webUriReady=true loopback=true');

      stage = 'webview_render';
      final web = WebViewController();
      await web.setJavaScriptMode(JavaScriptMode.unrestricted);
      await web.setNavigationDelegate(
        NavigationDelegate(
          // 仅同源主框架导航；不向日志转发含 token 的回调地址。
          onNavigationRequest: (request) {
            final target = Uri.tryParse(request.url);
            return target != null &&
                    target.scheme == uri.scheme &&
                    target.host == uri.host &&
                    target.port == uri.port
                ? NavigationDecision.navigate
                : NavigationDecision.prevent;
          },
          onWebResourceError: (error) {
            if (error.isForMainFrame == true) _mainFrameFailed = true;
          },
        ),
      );
      if (!mounted) throw StateError('widget_unmounted');
      setState(() {
        _web = web;
        _status = '正在检查真实内嵌 Web UI';
      });
      await WidgetsBinding.instance.endOfFrame;
      await web.loadRequest(uri);
      await _waitForVisibleFrontend(web);
      _log(
        '[STAGE] webview_ok authCardAbsent=true tokenFormAbsent=true '
        'rootNonempty=true frontend=true domVisible=true hitTest=true '
        'nativeViewVisible=true',
      );

      stage = 'close';
      // 先卸载真实平台视图，再走生产关闭流程，避免遗留 WebSocket。
      setState(() => _web = null);
      await WidgetsBinding.instance.endOfFrame;
      await controller
          .setMode(AgentMode.off)
          .timeout(const Duration(seconds: 60));
      if (controller.embeddedWebUri != null) {
        throw StateError('web_uri_not_cleared');
      }
      hostStopped = true;
      await controller.closeWebHosts().timeout(const Duration(seconds: 30));
      await runtime.close().timeout(const Duration(seconds: 60));
      for (final port in ports.where((port) => port > 0)) {
        if (!await _waitPortReleased(port)) {
          throw StateError('port_still_bound');
        }
      }
      _log(
        '[STAGE] close_ok webUriCleared=true webPortFree=true servicePortsFree=true',
      );
      passed = true;
    } catch (_) {
      // 固定 stage 是唯一失败上下文；不输出原始异常、URL 或页面内容。
      _log('[STAGE] failed at=$stage');
    } finally {
      try {
        if (mounted) {
          setState(() => _web = null);
          await WidgetsBinding.instance.endOfFrame;
        }
      } catch (_) {
        passed = false;
      }
      // 启动或渲染失败也必须走生产 stop；先记录可能已分配的端口。
      final remainingWebUri = controller?.embeddedWebUri;
      if (remainingWebUri != null) ports.add(remainingWebUri.port);
      if (runtime != null) {
        ports.add(runtime.host.mcpPort);
        ports.add(runtime.host.debugWsPort ?? 0);
      }
      if (!hostStopped) {
        try {
          await controller
              ?.setMode(AgentMode.off)
              .timeout(const Duration(seconds: 60));
          if (controller?.embeddedWebUri != null) passed = false;
        } catch (_) {
          passed = false;
        }
      }
      try {
        await controller?.closeWebHosts().timeout(const Duration(seconds: 30));
      } catch (_) {
        passed = false;
      }
      try {
        controller?.dispose();
      } catch (_) {
        passed = false;
      }
      try {
        await runtime?.close().timeout(const Duration(seconds: 60));
      } catch (_) {
        passed = false;
      }
      for (final port in ports.where((port) => port > 0)) {
        if (!await _waitPortReleased(port)) passed = false;
      }
      try {
        await root?.delete(recursive: true);
      } catch (_) {
        passed = false;
      }
      _log(
        passed
            ? '[RESULT] PASS webview=verified close=verified'
            : '[RESULT] FAIL',
      );
      if (mounted) setState(() => _status = passed ? 'PASS' : 'FAIL（查看固定阶段日志）');
    }
  }

  Future<void> _waitForVisibleFrontend(WebViewController web) async {
    final deadline = DateTime.now().add(_renderTimeout);
    var consecutive = 0;
    while (DateTime.now().isBefore(deadline)) {
      if (_mainFrameFailed) throw StateError('main_frame_failed');
      final box = _webKey.currentContext?.findRenderObject();
      final nativeVisible =
          mounted &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
          box is RenderBox &&
          box.attached &&
          box.hasSize &&
          box.size.width > 100 &&
          box.size.height > 100;
      // JS 只返回布尔值，不返回标题、正文、location 或任何凭据。
      Object? result;
      try {
        result = await web
            .runJavaScriptReturningResult(_frontendProbe)
            .timeout(const Duration(seconds: 5));
        if (result is String) result = jsonDecode(result);
      } catch (_) {
        // 导航/重载期间 JS context 尚未就绪；仅在总渲染期限内重查。
        result = false;
      }
      consecutive = nativeVisible && result == true ? consecutive + 1 : 0;
      if (consecutive >= 3) return;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    throw StateError('visible_frontend_timeout');
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      appBar: AppBar(title: Text(_status)),
      body: _web == null
          ? Center(child: Text(_status))
          : WebViewWidget(key: _webKey, controller: _web!),
    ),
  );
}

// 排除登录壳和空白 React 容器；内容必须落在视口内且没有被遮挡。
// 不依赖品牌标题；引导数据、可见应用结构和多个可交互控件必须同时存在。
const _frontendProbe = r'''
(() => {
  if (document.readyState !== 'complete' || document.visibilityState !== 'visible' ||
      !window.__DSH_BOOT__ || typeof window.__DSH_BOOT__ !== 'object' ||
      document.querySelector('#auth-card, #token-form, input[type="password"], ' +
        'form[action*="/auth"], form[action*="/login"], input[name="token"]')) return false;
  const root = document.querySelector('#root');
  if (!root || !root.children.length || root.innerText.trim().length < 40 ||
      root.querySelectorAll('*').length < 10) return false;
  const visible = (el) => {
    for (let node = el; node; node = node.parentElement) {
      const style = getComputedStyle(node);
      if (style.display === 'none' || style.visibility !== 'visible' ||
          Number(style.opacity) === 0) return false;
    }
    const r = el.getBoundingClientRect();
    const left = Math.max(0, r.left), top = Math.max(0, r.top);
    const right = Math.min(innerWidth, r.right), bottom = Math.min(innerHeight, r.bottom);
    if (right - left < 8 || bottom - top < 8) return false;
    const hit = document.elementFromPoint((left + right) / 2, (top + bottom) / 2);
    return !!hit && el.contains(hit);
  };
  const controls = [...root.querySelectorAll(
    'button, textarea, input:not([type="hidden"]), select, a[href], ' +
    '[role="button"], [contenteditable="true"]')];
  const visibleControls = controls.filter(el =>
    !el.matches(':disabled') && !el.closest('[inert], [aria-disabled="true"]') &&
    visible(el));
  const applicationRegions = [...root.querySelectorAll(
    'nav, aside, main, [role="navigation"], [role="main"], [role="application"]')];
  const fullFrontend = applicationRegions.some(region => visible(region) &&
    visibleControls.filter(control => region.contains(control)).length >= 2);
  return visible(root) && visibleControls.length >= 3 && fullFrontend;
})()
''';

Future<bool> _waitPortReleased(int port) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (DateTime.now().isBefore(deadline)) {
    try {
      final socket = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        port,
      );
      await socket.close();
      return true;
    } catch (_) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }
  return false;
}
