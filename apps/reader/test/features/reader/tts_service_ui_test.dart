import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:legado_cross/features/reader/presentation/tts_service_sheet.dart';
import 'package:legado_cross/features/reader/speech/tts_settings.dart';
import 'package:material_ui/material_ui.dart';

ReaderThemePalette _palette() => ReaderThemes.paper;

class _FakeOfflineStore implements TtsOfflinePackStore {
  final Set<String> installed = <String>{};
  int downloadCalls = 0;
  int deleteCalls = 0;
  bool failDownload = false;

  @override
  final List<OfflineVoicePackView> packs = const <OfflineVoicePackView>[
    OfflineVoicePackView(
      id: 'vits-zh-ll',
      name: '中文多角色离线语音',
      description: '约 113 MB，离线朗读。',
      sizeMegabytes: 113,
      voiceCount: 5,
    ),
  ];

  @override
  Future<Set<String>> installedPackIds() async => Set<String>.of(installed);

  @override
  Future<void> downloadPack(
    String packId, {
    void Function(double? progress)? onProgress,
  }) async {
    downloadCalls++;
    onProgress?.call(0.5);
    if (failDownload) throw StateError('网络中断');
    installed.add(packId);
    onProgress?.call(1.0);
  }

  @override
  Future<void> deletePack(String packId) async {
    deleteCalls++;
    installed.remove(packId);
  }
}

class _Host extends StatefulWidget {
  const _Host({
    required this.initial,
    required this.onChangedEvents,
    this.offlineStore,
    this.statusText,
    this.onRefresh,
    this.loadApiKey,
    this.saveApiKey,
  });

  final TtsServiceSettings initial;
  final List<TtsServiceSettings> onChangedEvents;
  final TtsOfflinePackStore? offlineStore;
  final String? statusText;
  final Future<String?> Function()? onRefresh;
  final Future<String?> Function()? loadApiKey;
  final Future<void> Function(String apiKey)? saveApiKey;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late TtsServiceSettings _settings = widget.initial;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: buildModuTheme(brightness: Brightness.light),
      home: Scaffold(
        body: TtsServiceSheet(
          settings: _settings,
          palette: _palette(),
          offlineStore: widget.offlineStore,
          statusText: widget.statusText,
          onRefreshAvailability: widget.onRefresh,
          loadApiKey: widget.loadApiKey,
          saveApiKey: widget.saveApiKey,
          onSettingsChanged: (next) {
            widget.onChangedEvents.add(next);
            setState(() => _settings = next);
          },
        ),
      ),
    );
  }
}

Future<void> _pumpHost(
  WidgetTester tester, {
  required TtsServiceSettings initial,
  required List<TtsServiceSettings> events,
  TtsOfflinePackStore? offlineStore,
  String? statusText,
  Future<String?> Function()? onRefresh,
  Future<String?> Function()? loadApiKey,
  Future<void> Function(String apiKey)? saveApiKey,
}) async {
  tester.view.physicalSize = const Size(420, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    _Host(
      initial: initial,
      onChangedEvents: events,
      offlineStore: offlineStore,
      statusText: statusText,
      onRefresh: onRefresh,
      loadApiKey: loadApiKey,
      saveApiKey: saveApiKey,
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('展示四种服务选项、状态行和重新检测结果', (tester) async {
    final events = <TtsServiceSettings>[];
    var refreshCalls = 0;
    await _pumpHost(
      tester,
      initial: const TtsServiceSettings(provider: TtsProvider.system),
      events: events,
      statusText: '系统语音引擎可用',
      onRefresh: () async {
        refreshCalls++;
        return '重新检测完成：系统语音可用';
      },
    );

    expect(find.byKey(const ValueKey<String>('tts-provider-edge')), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('tts-provider-openaiCompatible')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('tts-provider-offline')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('tts-provider-system')),
      findsOneWidget,
    );
    expect(find.text('Edge 在线'), findsWidgets);
    expect(find.text('自定义 OpenAI 兼容'), findsOneWidget);
    expect(find.text('系统 TTS'), findsWidgets);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey<String>('tts-status-text'))).data,
      '系统语音引擎可用',
    );

    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('tts-refresh-availability')),
    );
    await tester.tap(find.byKey(const ValueKey<String>('tts-refresh-availability')));
    await tester.pumpAndSettle();
    expect(refreshCalls, 1);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey<String>('tts-status-text'))).data,
      contains('重新检测完成'),
    );
  });

  testWidgets('未同意在线语音：选择 Edge 弹隐私确认，取消不改，同意后 consent=true', (tester) async {
    final events = <TtsServiceSettings>[];
    await _pumpHost(
      tester,
      initial: const TtsServiceSettings(
        provider: TtsProvider.system,
        onlineConsent: false,
      ),
      events: events,
    );

    await tester.tap(find.byKey(const ValueKey<String>('tts-provider-edge')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('tts-consent-dialog')),
      findsOneWidget,
    );
    expect(find.textContaining('启用在线语音会把朗读句文本发送至第三方语音合成服务'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('tts-consent-cancel')));
    await tester.pumpAndSettle();
    expect(events, isEmpty, reason: '取消不应触发设置变更');
    expect(
      tester.widget<Text>(find.byKey(const ValueKey<String>('tts-current-service'))).data,
      contains('系统 TTS'),
    );

    await tester.tap(find.byKey(const ValueKey<String>('tts-provider-edge')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('tts-consent-confirm')));
    await tester.pumpAndSettle();
    expect(events, hasLength(1));
    expect(events.last.provider, TtsProvider.edge);
    expect(events.last.onlineConsent, isTrue);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey<String>('tts-current-service'))).data,
      contains('Edge 在线'),
    );
  });

  testWidgets('已同意后切换 OpenAI 不弹确认；关闭在线开关回退系统/离线', (tester) async {
    final events = <TtsServiceSettings>[];
    await _pumpHost(
      tester,
      initial: const TtsServiceSettings(
        provider: TtsProvider.edge,
        onlineConsent: true,
      ),
      events: events,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('tts-provider-openaiCompatible')),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('tts-consent-dialog')), findsNothing);
    expect(events.last.provider, TtsProvider.openaiCompatible);
    expect(events.last.onlineConsent, isTrue);

    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('tts-online-consent-switch')),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('tts-online-consent-switch')),
    );
    await tester.pumpAndSettle();
    expect(events.last.onlineConsent, isFalse);
    expect(events.last.provider, TtsProvider.system);
  });

  testWidgets('离线包：未下载提示、下载后可选择、删除后回退；失败显示错误', (tester) async {
    final events = <TtsServiceSettings>[];
    final store = _FakeOfflineStore();
    await _pumpHost(
      tester,
      initial: const TtsServiceSettings(provider: TtsProvider.offline),
      events: events,
      offlineStore: store,
    );

    expect(
      find.byKey(const ValueKey<String>('tts-offline-pack-vits-zh-ll')),
      findsOneWidget,
    );
    expect(find.text('中文多角色离线语音'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('tts-offline-hint-vits-zh-ll')),
      findsOneWidget,
    );
    expect(find.textContaining('未下载'), findsWidgets);
    expect(
      find.byKey(const ValueKey<String>('tts-offline-select-vits-zh-ll')),
      findsNothing,
      reason: '未下载不能选择',
    );

    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('tts-offline-download-vits-zh-ll')),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('tts-offline-download-vits-zh-ll')),
    );
    await tester.pumpAndSettle();
    expect(store.downloadCalls, 1);
    expect(
      find.byKey(const ValueKey<String>('tts-offline-select-vits-zh-ll')),
      findsOneWidget,
    );

    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('tts-offline-select-vits-zh-ll')),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('tts-offline-select-vits-zh-ll')),
    );
    await tester.pumpAndSettle();
    expect(events.last.provider, TtsProvider.offline);
    expect(events.last.offlinePackId, 'vits-zh-ll');

    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('tts-offline-delete-vits-zh-ll')),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('tts-offline-delete-vits-zh-ll')),
    );
    await tester.pumpAndSettle();
    expect(store.deleteCalls, 1);
    expect(events.last.offlinePackId, isNull);
    expect(events.last.provider, TtsProvider.system);
  });

  testWidgets('离线包下载失败显示失败提示', (tester) async {
    final events = <TtsServiceSettings>[];
    final store = _FakeOfflineStore()..failDownload = true;
    await _pumpHost(
      tester,
      initial: const TtsServiceSettings(provider: TtsProvider.offline),
      events: events,
      offlineStore: store,
    );

    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('tts-offline-download-vits-zh-ll')),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('tts-offline-download-vits-zh-ll')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('tts-offline-error-vits-zh-ll')),
      findsOneWidget,
    );
    expect(find.textContaining('下载失败'), findsOneWidget);
  });

  testWidgets('OpenAI 兼容：保存 Base URL / Model 并写入 API Key', (tester) async {
    final events = <TtsServiceSettings>[];
    String? savedKey;
    await _pumpHost(
      tester,
      initial: const TtsServiceSettings(
        provider: TtsProvider.openaiCompatible,
        onlineConsent: true,
      ),
      events: events,
      loadApiKey: () async => null,
      saveApiKey: (key) async {
        savedKey = key;
      },
    );

    await tester.enterText(
      find.byKey(const ValueKey<String>('tts-openai-base-url')),
      'https://api.example.com/v1',
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('tts-openai-model')),
      'tts-1',
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('tts-openai-api-key')),
      'sk-test-key',
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('tts-openai-save')),
    );
    await tester.tap(find.byKey(const ValueKey<String>('tts-openai-save')));
    await tester.pumpAndSettle();
    expect(savedKey, 'sk-test-key');
    expect(events.last.openaiBaseUrl, 'https://api.example.com/v1');
    expect(events.last.openaiModel, 'tts-1');
    expect(
      find.byKey(const ValueKey<String>('tts-openai-message')),
      findsOneWidget,
    );
  });

  testWidgets('系统 TTS 区展示不可用原因与提示', (tester) async {
    final events = <TtsServiceSettings>[];
    await _pumpHost(
      tester,
      initial: const TtsServiceSettings(provider: TtsProvider.system),
      events: events,
      statusText: '本机无可用中文语音，已切换静音跟读',
    );

    expect(
      find.byKey(const ValueKey<String>('tts-system-status')),
      findsOneWidget,
    );
    expect(find.text('本机无可用中文语音，已切换静音跟读'), findsWidgets);
    expect(find.textContaining('系统设置'), findsOneWidget);
  });
}
