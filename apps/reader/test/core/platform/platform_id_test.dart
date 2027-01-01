/// 平台标识归一化单测（`PlatformId` / `TargetFormFactor`）。
///
/// 覆盖 `platformIdForTargetPlatform`（不含 `TargetPlatform.ohos`）、
/// `platformIdForOperatingSystem`、`platformIdForCurrent` 与宿主机一致、
/// `defaultFormFactorFor` 默认形态，以及两个枚举的取值清单。
library;

import 'dart:io' as io;

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/platform/platform_id.dart';

void main() {
  test('PlatformId 枚举取值固定（六端 + unknown）', () {
    expect(PlatformId.values, <PlatformId>[
      PlatformId.android,
      PlatformId.ios,
      PlatformId.windows,
      PlatformId.macos,
      PlatformId.linux,
      PlatformId.ohos,
      PlatformId.unknown,
    ]);
  });

  test('TargetFormFactor 枚举取值固定', () {
    expect(TargetFormFactor.values, <TargetFormFactor>[
      TargetFormFactor.phone,
      TargetFormFactor.tablet,
      TargetFormFactor.desktop,
      TargetFormFactor.twoInOne,
    ]);
  });

  group('platformIdForTargetPlatform', () {
    test('现有 TargetPlatform 值逐一映射', () {
      expect(
        platformIdForTargetPlatform(TargetPlatform.android),
        PlatformId.android,
      );
      expect(platformIdForTargetPlatform(TargetPlatform.iOS), PlatformId.ios);
      expect(
        platformIdForTargetPlatform(TargetPlatform.windows),
        PlatformId.windows,
      );
      expect(
        platformIdForTargetPlatform(TargetPlatform.macOS),
        PlatformId.macos,
      );
      expect(
        platformIdForTargetPlatform(TargetPlatform.linux),
        PlatformId.linux,
      );
    });

    test('六端之外的取值降级为 unknown', () {
      expect(
        platformIdForTargetPlatform(TargetPlatform.fuchsia),
        PlatformId.unknown,
      );
    });

    test('TargetPlatform 全部取值都可映射且不抛异常', () {
      for (final platform in TargetPlatform.values) {
        expect(
          () => platformIdForTargetPlatform(platform),
          returnsNormally,
          reason: '${platform.name} 应可映射',
        );
      }
    });
  });

  group('platformIdForOperatingSystem', () {
    test('六端取值归一化', () {
      expect(platformIdForOperatingSystem('android'), PlatformId.android);
      expect(platformIdForOperatingSystem('ios'), PlatformId.ios);
      expect(platformIdForOperatingSystem('windows'), PlatformId.windows);
      expect(platformIdForOperatingSystem('macos'), PlatformId.macos);
      expect(platformIdForOperatingSystem('linux'), PlatformId.linux);
      expect(platformIdForOperatingSystem('ohos'), PlatformId.ohos);
    });

    test('未识别取值降级为 unknown（保守降级）', () {
      expect(platformIdForOperatingSystem('fuchsia'), PlatformId.unknown);
      expect(platformIdForOperatingSystem(''), PlatformId.unknown);
      // dart:io 返回小写取值；且鸿蒙真实取值待验证（其它写法按 unknown 降级）。
      expect(platformIdForOperatingSystem('Windows'), PlatformId.unknown);
      expect(platformIdForOperatingSystem('harmonyos'), PlatformId.unknown);
    });
  });

  test('platformIdForCurrent 与宿主机 operatingSystem 一致（非 Web）', () {
    expect(
      platformIdForCurrent(),
      platformIdForOperatingSystem(io.Platform.operatingSystem),
    );
  });

  group('defaultFormFactorFor 默认形态', () {
    test('android / ios / ohos / unknown 默认 phone', () {
      expect(defaultFormFactorFor(PlatformId.android), TargetFormFactor.phone);
      expect(defaultFormFactorFor(PlatformId.ios), TargetFormFactor.phone);
      expect(defaultFormFactorFor(PlatformId.ohos), TargetFormFactor.phone);
      expect(defaultFormFactorFor(PlatformId.unknown), TargetFormFactor.phone);
    });

    test('windows / macos / linux 默认 desktop', () {
      expect(
        defaultFormFactorFor(PlatformId.windows),
        TargetFormFactor.desktop,
      );
      expect(defaultFormFactorFor(PlatformId.macos), TargetFormFactor.desktop);
      expect(defaultFormFactorFor(PlatformId.linux), TargetFormFactor.desktop);
    });

    test('全部 PlatformId 取值都有默认形态', () {
      for (final platform in PlatformId.values) {
        expect(() => defaultFormFactorFor(platform), returnsNormally);
      }
    });
  });
}
