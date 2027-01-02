/// 集中式平台能力矩阵单测（`PlatformCapabilities` / `CapabilityStatus`）。
///
/// 覆盖设计文档 `docs/design/platform-adaptation-layer.md` §3.2 的初始矩阵快照：
/// android / ios / windows / macos / linux 五端 + 鸿蒙两形态（phone / tablet 与
/// 2in1）+ unknown；`forTarget` 桥接、默认设备形态、`CapabilityStatus.isAvailable`
/// 语义、`current` 与 `platformIdForCurrent()` 的一致性、可 `const` 构造，以及
/// 诊断码常量取值（`contracts/platform_diagnostic.dart`）。
library;

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/platform_diagnostic.dart';
import 'package:legado_cross/core/platform/platform_capabilities.dart';
import 'package:legado_cross/core/platform/platform_id.dart';

/// 把能力矩阵按能力位名展开成快照（键序固定为设计矩阵的列序）。
Map<String, String> _snapshot(PlatformCapabilities caps) {
  return <String, String>{
    'sourceWebView': caps.sourceWebView.name,
    'browserAwait': caps.browserAwait.name,
    'aiAssistantWebView': caps.aiAssistantWebView.name,
    'browserTab': caps.browserTab.name,
    'embeddedAgentRuntime': caps.embeddedAgentRuntime.name,
    'appUpdateInstall': caps.appUpdateInstall.name,
    'sourceLoginExternal': caps.sourceLoginExternal.name,
    'systemProxyRead': caps.systemProxyRead.name,
    'diagnosticsSave': caps.diagnosticsSave.name,
  };
}

void main() {
  group('能力矩阵快照（设计 §3.2 初始矩阵）', () {
    final cases =
        <
          ({
            String label,
            PlatformId platform,
            TargetFormFactor? requestedFormFactor,
            TargetFormFactor expectedFormFactor,
            Map<String, String> expected,
          })
        >[
          (
            label: 'android',
            platform: PlatformId.android,
            requestedFormFactor: null,
            expectedFormFactor: TargetFormFactor.phone,
            expected: <String, String>{
              'sourceWebView': 'available',
              'browserAwait': 'available',
              'aiAssistantWebView': 'available',
              'browserTab': 'available',
              'embeddedAgentRuntime': 'available',
              'appUpdateInstall': 'available',
              'sourceLoginExternal': 'available',
              'systemProxyRead': 'available',
              'diagnosticsSave': 'available',
            },
          ),
          (
            label: 'ios',
            platform: PlatformId.ios,
            requestedFormFactor: null,
            expectedFormFactor: TargetFormFactor.phone,
            expected: <String, String>{
              'sourceWebView': 'unavailable',
              'browserAwait': 'available',
              'aiAssistantWebView': 'available',
              'browserTab': 'available',
              'embeddedAgentRuntime': 'unavailable',
              'appUpdateInstall': 'unavailable',
              'sourceLoginExternal': 'planned',
              'systemProxyRead': 'unavailable',
              'diagnosticsSave': 'available',
            },
          ),
          (
            label: 'windows',
            platform: PlatformId.windows,
            requestedFormFactor: null,
            expectedFormFactor: TargetFormFactor.desktop,
            expected: <String, String>{
              'sourceWebView': 'unavailable',
              'browserAwait': 'available',
              'aiAssistantWebView': 'available',
              'browserTab': 'available',
              'embeddedAgentRuntime': 'available',
              'appUpdateInstall': 'available',
              'sourceLoginExternal': 'planned',
              'systemProxyRead': 'available',
              'diagnosticsSave': 'available',
            },
          ),
          (
            label: 'macos',
            platform: PlatformId.macos,
            requestedFormFactor: null,
            expectedFormFactor: TargetFormFactor.desktop,
            expected: <String, String>{
              'sourceWebView': 'unavailable',
              'browserAwait': 'available',
              'aiAssistantWebView': 'available',
              'browserTab': 'available',
              'embeddedAgentRuntime': 'unavailable',
              'appUpdateInstall': 'available',
              'sourceLoginExternal': 'planned',
              'systemProxyRead': 'available',
              'diagnosticsSave': 'planned',
            },
          ),
          (
            label: 'linux',
            platform: PlatformId.linux,
            requestedFormFactor: null,
            expectedFormFactor: TargetFormFactor.desktop,
            expected: <String, String>{
              'sourceWebView': 'unavailable',
              'browserAwait': 'planned',
              'aiAssistantWebView': 'planned',
              'browserTab': 'planned',
              'embeddedAgentRuntime': 'unavailable',
              'appUpdateInstall': 'available',
              'sourceLoginExternal': 'planned',
              'systemProxyRead': 'available',
              'diagnosticsSave': 'available',
            },
          ),
          (
            label: 'ohos phone（默认形态）',
            platform: PlatformId.ohos,
            requestedFormFactor: null,
            expectedFormFactor: TargetFormFactor.phone,
            expected: <String, String>{
              'sourceWebView': 'planned',
              'browserAwait': 'planned',
              'aiAssistantWebView': 'planned',
              'browserTab': 'planned',
              'embeddedAgentRuntime': 'unavailable',
              'appUpdateInstall': 'planned',
              'sourceLoginExternal': 'planned',
              'systemProxyRead': 'planned',
              'diagnosticsSave': 'unavailable',
            },
          ),
          (
            label: 'ohos tablet',
            platform: PlatformId.ohos,
            requestedFormFactor: TargetFormFactor.tablet,
            expectedFormFactor: TargetFormFactor.tablet,
            expected: <String, String>{
              'sourceWebView': 'planned',
              'browserAwait': 'planned',
              'aiAssistantWebView': 'planned',
              'browserTab': 'planned',
              'embeddedAgentRuntime': 'unavailable',
              'appUpdateInstall': 'planned',
              'sourceLoginExternal': 'planned',
              'systemProxyRead': 'planned',
              'diagnosticsSave': 'unavailable',
            },
          ),
          (
            label: 'ohos 2in1',
            platform: PlatformId.ohos,
            requestedFormFactor: TargetFormFactor.twoInOne,
            expectedFormFactor: TargetFormFactor.twoInOne,
            expected: <String, String>{
              'sourceWebView': 'planned',
              'browserAwait': 'planned',
              'aiAssistantWebView': 'planned',
              'browserTab': 'planned',
              'embeddedAgentRuntime': 'unavailable',
              'appUpdateInstall': 'planned',
              'sourceLoginExternal': 'planned',
              'systemProxyRead': 'planned',
              'diagnosticsSave': 'unavailable',
            },
          ),
          (
            label: 'unknown',
            platform: PlatformId.unknown,
            requestedFormFactor: null,
            expectedFormFactor: TargetFormFactor.phone,
            expected: <String, String>{
              'sourceWebView': 'unavailable',
              'browserAwait': 'unavailable',
              'aiAssistantWebView': 'unavailable',
              'browserTab': 'unavailable',
              'embeddedAgentRuntime': 'unavailable',
              'appUpdateInstall': 'unavailable',
              'sourceLoginExternal': 'unavailable',
              'systemProxyRead': 'unavailable',
              'diagnosticsSave': 'unavailable',
            },
          ),
        ];

    for (final c in cases) {
      test('${c.label}：能力位快照与默认形态', () {
        final caps = PlatformCapabilities.forPlatform(
          c.platform,
          formFactor: c.requestedFormFactor,
        );
        expect(caps.platform, c.platform);
        expect(_snapshot(caps), c.expected);
        expect(
          caps.formFactor,
          c.expectedFormFactor,
          reason: '${c.label} 的设备形态',
        );
      });
    }

    test('unknown 平台全部为 unavailable（保守降级）', () {
      final caps = PlatformCapabilities.forPlatform(PlatformId.unknown);
      expect(_snapshot(caps).values, everyElement('unavailable'));
      expect(
        <CapabilityStatus>[
          caps.sourceWebView,
          caps.browserAwait,
          caps.aiAssistantWebView,
          caps.browserTab,
          caps.embeddedAgentRuntime,
          caps.appUpdateInstall,
          caps.sourceLoginExternal,
          caps.systemProxyRead,
          caps.diagnosticsSave,
        ].any((status) => status.isAvailable),
        isFalse,
      );
    });

    test('ohos 仅 planned / unavailable，不含 available', () {
      for (final formFactor in <TargetFormFactor?>[
        null,
        TargetFormFactor.tablet,
        TargetFormFactor.twoInOne,
      ]) {
        final caps = PlatformCapabilities.forPlatform(
          PlatformId.ohos,
          formFactor: formFactor,
        );
        expect(
          _snapshot(caps).values,
          isNot(contains('available')),
          reason: 'ohos(${formFactor?.name ?? 'default'}) 不应有 available',
        );
      }
    });

    test('formFactor 不改变任何能力位取值', () {
      for (final platform in PlatformId.values) {
        final base = _snapshot(PlatformCapabilities.forPlatform(platform));
        for (final formFactor in TargetFormFactor.values) {
          expect(
            _snapshot(
              PlatformCapabilities.forPlatform(
                platform,
                formFactor: formFactor,
              ),
            ),
            base,
            reason: '${platform.name} 在 ${formFactor.name} 下能力位不应变化',
          );
        }
      }
    });
  });

  group('诊断包保存能力位（diagnosticsSave）', () {
    test(
      'Android/iOS/Windows/Linux：代码支持 file_picker.saveFile（运行待验证）→ available',
      () {
        for (final platform in <PlatformId>[
          PlatformId.android,
          PlatformId.ios,
          PlatformId.windows,
          PlatformId.linux,
        ]) {
          final caps = PlatformCapabilities.forPlatform(platform);
          expect(
            caps.diagnosticsSave,
            CapabilityStatus.available,
            reason: '${platform.name} 的 diagnosticsSave',
          );
          expect(
            caps.diagnosticsSave.isAvailable,
            isTrue,
            reason: '${platform.name} 的 diagnosticsSave.isAvailable',
          );
        }
      },
    );

    test('macOS：源码支持但 read-only entitlements 阻断 → planned', () {
      for (final formFactor in <TargetFormFactor?>[
        null,
        TargetFormFactor.desktop,
      ]) {
        final caps = PlatformCapabilities.forPlatform(
          PlatformId.macos,
          formFactor: formFactor,
        );
        expect(
          caps.diagnosticsSave,
          CapabilityStatus.planned,
          reason: 'macos(${formFactor?.name ?? 'default'}) 的 diagnosticsSave',
        );
        expect(caps.diagnosticsSave.isAvailable, isFalse);
      }
    });

    test('HarmonyOS（phone/tablet/2in1）：未适配 → unavailable（P0 禁用导出）', () {
      for (final formFactor in <TargetFormFactor?>[
        null,
        TargetFormFactor.tablet,
        TargetFormFactor.twoInOne,
      ]) {
        final caps = PlatformCapabilities.forPlatform(
          PlatformId.ohos,
          formFactor: formFactor,
        );
        expect(
          caps.diagnosticsSave,
          CapabilityStatus.unavailable,
          reason: 'ohos(${formFactor?.name ?? 'default'}) 的 diagnosticsSave',
        );
        expect(caps.diagnosticsSave.isAvailable, isFalse);
      }
    });

    test('unknown：保守降级 unavailable', () {
      expect(
        PlatformCapabilities.forPlatform(PlatformId.unknown).diagnosticsSave,
        CapabilityStatus.unavailable,
      );
    });

    test('三态到诊断码映射（消费侧约定）：available 无诊断码，planned/unavailable 复用既有诊断码', () {
      String? codeFor(CapabilityStatus status) => switch (status) {
        CapabilityStatus.available => null,
        CapabilityStatus.planned =>
          PlatformDiagnosticCode.platformCapabilityPlanned,
        CapabilityStatus.unavailable =>
          PlatformDiagnosticCode.platformCapabilityUnavailable,
      };

      expect(codeFor(CapabilityStatus.available), isNull);
      expect(codeFor(CapabilityStatus.planned), 'platform_capability_planned');
      expect(
        codeFor(CapabilityStatus.unavailable),
        'platform_capability_unavailable',
      );

      expect(
        codeFor(
          PlatformCapabilities.forPlatform(PlatformId.android).diagnosticsSave,
        ),
        isNull,
      );
      expect(
        codeFor(
          PlatformCapabilities.forPlatform(PlatformId.macos).diagnosticsSave,
        ),
        'platform_capability_planned',
      );
      expect(
        codeFor(
          PlatformCapabilities.forPlatform(PlatformId.ohos).diagnosticsSave,
        ),
        'platform_capability_unavailable',
      );
    });
  });

  group('forTarget 桥接（原 defaultTargetPlatform 门禁）', () {
    test('五端映射与 forPlatform 等价', () {
      const pairs = <(TargetPlatform, PlatformId)>[
        (TargetPlatform.android, PlatformId.android),
        (TargetPlatform.iOS, PlatformId.ios),
        (TargetPlatform.windows, PlatformId.windows),
        (TargetPlatform.macOS, PlatformId.macos),
        (TargetPlatform.linux, PlatformId.linux),
      ];
      for (final (target, platformId) in pairs) {
        final viaTarget = PlatformCapabilities.forTarget(target);
        expect(viaTarget.platform, platformId, reason: '${target.name} 平台');
        expect(
          _snapshot(viaTarget),
          _snapshot(PlatformCapabilities.forPlatform(platformId)),
          reason: '${target.name} 快照',
        );
      }
    });

    test('默认形态随平台：移动 phone、桌面 desktop', () {
      expect(
        PlatformCapabilities.forTarget(TargetPlatform.android).formFactor,
        TargetFormFactor.phone,
      );
      expect(
        PlatformCapabilities.forTarget(TargetPlatform.iOS).formFactor,
        TargetFormFactor.phone,
      );
      expect(
        PlatformCapabilities.forTarget(TargetPlatform.windows).formFactor,
        TargetFormFactor.desktop,
      );
      expect(
        PlatformCapabilities.forTarget(TargetPlatform.macOS).formFactor,
        TargetFormFactor.desktop,
      );
      expect(
        PlatformCapabilities.forTarget(TargetPlatform.linux).formFactor,
        TargetFormFactor.desktop,
      );
    });

    test('现有 TargetPlatform 全部取值可构造且不抛异常', () {
      for (final target in TargetPlatform.values) {
        expect(() => PlatformCapabilities.forTarget(target), returnsNormally);
      }
    });

    test('六端之外的 TargetPlatform 取值整体 unavailable', () {
      final caps = PlatformCapabilities.forTarget(TargetPlatform.fuchsia);
      expect(caps.platform, PlatformId.unknown);
      expect(_snapshot(caps).values, everyElement('unavailable'));
    });

    test('显式 formFactor 覆盖默认形态且不改变能力位', () {
      final caps = PlatformCapabilities.forTarget(
        TargetPlatform.linux,
        formFactor: TargetFormFactor.tablet,
      );
      expect(caps.platform, PlatformId.linux);
      expect(caps.formFactor, TargetFormFactor.tablet);
      expect(
        _snapshot(caps),
        _snapshot(PlatformCapabilities.forPlatform(PlatformId.linux)),
      );
    });
  });

  group('CapabilityStatus.isAvailable 语义', () {
    test('仅 available 为真', () {
      expect(CapabilityStatus.available.isAvailable, isTrue);
      expect(CapabilityStatus.unavailable.isAvailable, isFalse);
      expect(CapabilityStatus.planned.isAvailable, isFalse);
    });

    test('planned 与 unavailable 都不可用但状态不同', () {
      final linux = PlatformCapabilities.forPlatform(PlatformId.linux);
      expect(linux.browserAwait, CapabilityStatus.planned);
      expect(linux.browserAwait.isAvailable, isFalse);
      expect(linux.sourceWebView, CapabilityStatus.unavailable);
      expect(linux.sourceWebView.isAvailable, isFalse);
      expect(
        linux.browserAwait,
        isNot(linux.sourceWebView),
        reason: 'planned 与 unavailable 必须是不同状态（诊断码不同）',
      );
    });

    test('三态枚举取值固定', () {
      expect(CapabilityStatus.values, <CapabilityStatus>[
        CapabilityStatus.available,
        CapabilityStatus.unavailable,
        CapabilityStatus.planned,
      ]);
    });
  });

  group('PlatformCapabilities.current', () {
    test('只经 forPlatform(platformIdForCurrent()) 构造', () {
      final current = PlatformCapabilities.current;
      final expected = PlatformCapabilities.forPlatform(platformIdForCurrent());
      expect(current.platform, platformIdForCurrent());
      expect(current.formFactor, defaultFormFactorFor(platformIdForCurrent()));
      expect(_snapshot(current), _snapshot(expected));
    });
  });

  test('可 const 构造（纯数据、无 I/O）', () {
    const caps = PlatformCapabilities(
      platform: PlatformId.linux,
      formFactor: TargetFormFactor.desktop,
      sourceWebView: CapabilityStatus.unavailable,
      browserAwait: CapabilityStatus.planned,
      aiAssistantWebView: CapabilityStatus.planned,
      browserTab: CapabilityStatus.planned,
      embeddedAgentRuntime: CapabilityStatus.unavailable,
      appUpdateInstall: CapabilityStatus.available,
      sourceLoginExternal: CapabilityStatus.planned,
      systemProxyRead: CapabilityStatus.available,
      diagnosticsSave: CapabilityStatus.available,
    );
    expect(caps.platform, PlatformId.linux);
    expect(caps.formFactor, TargetFormFactor.desktop);
    expect(
      _snapshot(caps),
      _snapshot(PlatformCapabilities.forPlatform(PlatformId.linux)),
    );
  });

  group('诊断码常量（contracts/platform_diagnostic.dart）', () {
    test('取值与设计一致', () {
      expect(
        PlatformDiagnosticCode.platformCapabilityUnavailable,
        'platform_capability_unavailable',
      );
      expect(
        PlatformDiagnosticCode.platformCapabilityPlanned,
        'platform_capability_planned',
      );
      expect(
        PlatformDiagnosticCode.platformCapabilityUnconfigured,
        'platform_capability_unconfigured',
      );
      expect(
        PlatformDiagnosticCode.proxyPacUnsupported,
        'proxy_pac_unsupported',
      );
    });

    test('四个诊断码互不相同', () {
      const codes = <String>{
        PlatformDiagnosticCode.platformCapabilityUnavailable,
        PlatformDiagnosticCode.platformCapabilityPlanned,
        PlatformDiagnosticCode.platformCapabilityUnconfigured,
        PlatformDiagnosticCode.proxyPacUnsupported,
      };
      expect(codes, hasLength(4));
    });
  });
}
