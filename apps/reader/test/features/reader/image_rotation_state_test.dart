import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/presentation/image_rotation_state.dart';

void main() {
  group('角度换算', () {
    test('整数归一化到 0…3 档', () {
      expect(normalizeImageQuarterTurns(0), 0);
      expect(normalizeImageQuarterTurns(3), 3);
      expect(normalizeImageQuarterTurns(4), 0);
      expect(normalizeImageQuarterTurns(5), 1);
      expect(normalizeImageQuarterTurns(-1), 3);
      expect(normalizeImageQuarterTurns(-4), 0);
    });

    test('显示角度为 0/90/180/270', () {
      expect(imageRotationDegrees(0), 0);
      expect(imageRotationDegrees(1), 90);
      expect(imageRotationDegrees(2), 180);
      expect(imageRotationDegrees(3), 270);
      expect(imageRotationDegrees(4), 0);
      expect(imageRotationDegrees(-1), 270);
    });

    test('顺时针与逆时针各循环四档', () {
      expect(rotateImageQuarterTurnsClockwise(0), 1);
      expect(rotateImageQuarterTurnsClockwise(1), 2);
      expect(rotateImageQuarterTurnsClockwise(2), 3);
      expect(rotateImageQuarterTurnsClockwise(3), 0);
      expect(rotateImageQuarterTurnsCounterClockwise(0), 3);
      expect(rotateImageQuarterTurnsCounterClockwise(1), 0);
      expect(rotateImageQuarterTurnsCounterClockwise(2), 1);
      expect(rotateImageQuarterTurnsCounterClockwise(3), 2);
    });
  });

  group('默认值与全局默认回退', () {
    test('未设置时全部按 0° 打开', () {
      final state = ImageRotationState();

      expect(state.quarterTurnsFor(1), 0);
      expect(state.hasImageOverride(1), isFalse);
      expect(state.imageOverrideQuarterTurns(1), isNull);
      expect(state.chapterQuarterTurns, isNull);
      expect(state.chapterFallbackQuarterTurns, 0);
      expect(state.globalDefaultQuarterTurns, 0);
    });

    test('全局默认 90° 让本章所有位置（含待加载图片）以 90° 打开', () {
      final state = ImageRotationState(globalDefaultQuarterTurns: 1);

      expect(state.globalDefaultQuarterTurns, 1);
      expect(state.quarterTurnsFor(1), 1);
      expect(state.quarterTurnsFor(3), 1);
      expect(state.quarterTurnsFor(9), 1);
      expect(state.hasImageOverride(1), isFalse);
      expect(state.hasImageOverride(9), isFalse);
    });

    test('越界的全局默认按四档归一化', () {
      expect(
        ImageRotationState(globalDefaultQuarterTurns: 7).quarterTurnsFor(1),
        3,
      );
      expect(
        ImageRotationState(globalDefaultQuarterTurns: -1).quarterTurnsFor(1),
        3,
      );
    });
  });

  group('单图覆盖', () {
    test('只改当前图，其他位置保持原样', () {
      final state = ImageRotationState();

      state.setImageQuarterTurns(1, 1);

      expect(state.quarterTurnsFor(1), 1);
      expect(state.hasImageOverride(1), isTrue);
      expect(state.quarterTurnsFor(2), 0);
      expect(state.hasImageOverride(2), isFalse);
      expect(state.chapterQuarterTurns, isNull);
      expect(state.globalDefaultQuarterTurns, 0);
    });

    test('同一张图在位置 1 与位置 3 的调整互不影响（按位置而非 URL 存储）', () {
      final state = ImageRotationState();

      state.setImageQuarterTurns(1, 1);
      state.setImageQuarterTurns(3, 3);

      expect(state.quarterTurnsFor(1), 1);
      expect(state.quarterTurnsFor(3), 3);
      expect(state.quarterTurnsFor(2), 0);
      expect(state.quarterTurnsFor(4), 0);
      expect(state.imageOverrideQuarterTurns(1), 1);
      expect(state.imageOverrideQuarterTurns(3), 3);
      expect(state.imageOverrideQuarterTurns(2), isNull);
    });

    test('主键单击循环 0°→90°→180°→270°→0°', () {
      final state = ImageRotationState();

      state.rotateImageClockwise(1);
      expect(state.quarterTurnsFor(1), 1);
      state.rotateImageClockwise(1);
      expect(state.quarterTurnsFor(1), 2);
      state.rotateImageClockwise(1);
      expect(state.quarterTurnsFor(1), 3);
      state.rotateImageClockwise(1);

      expect(state.quarterTurnsFor(1), 0);
      // 转过一圈仍是显式值，不会回退到本章值或全局默认。
      expect(state.hasImageOverride(1), isTrue);
      expect(state.imageOverrideQuarterTurns(1), 0);
    });

    test('「向左 90°」取上一档，0° 向左为 270°', () {
      final state = ImageRotationState();

      state.rotateImageCounterClockwise(1);
      expect(state.quarterTurnsFor(1), 3);
      state.rotateImageCounterClockwise(1);
      expect(state.quarterTurnsFor(1), 2);
    });

    test('连点基于生效角度累计，从本章值或全局默认起算', () {
      final state = ImageRotationState(globalDefaultQuarterTurns: 3);

      state.rotateImageClockwise(1);
      expect(state.quarterTurnsFor(1), 0);
      expect(state.imageOverrideQuarterTurns(1), 0);

      state.applyToChapter(1);
      expect(state.hasImageOverride(1), isFalse);
      state.rotateImageClockwise(1);
      expect(state.quarterTurnsFor(1), 2);
    });

    test('设置越界档位自动归一化', () {
      final state = ImageRotationState();

      state.setImageQuarterTurns(1, 5);
      expect(state.quarterTurnsFor(1), 1);
      state.setImageQuarterTurns(1, -1);
      expect(state.quarterTurnsFor(1), 3);
    });
  });

  group('显式 0° 与未设置', () {
    test('未设置时读取为 null，显式 0° 保留为 0', () {
      final state = ImageRotationState();

      expect(state.hasImageOverride(1), isFalse);
      expect(state.imageOverrideQuarterTurns(1), isNull);

      state.resetImage(1);

      expect(state.hasImageOverride(1), isTrue);
      expect(state.imageOverrideQuarterTurns(1), 0);
      expect(state.quarterTurnsFor(1), 0);
    });

    test('本章 90° 时重置当前图为显式 0°，不回落本章值', () {
      final state = ImageRotationState();
      state.applyToChapter(1);

      state.resetImage(2);

      expect(state.quarterTurnsFor(2), 0);
      expect(state.imageOverrideQuarterTurns(2), 0);
      expect(state.quarterTurnsFor(1), 1);
      expect(state.quarterTurnsFor(3), 1);
      expect(state.hasImageOverride(1), isFalse);
    });

    test('全局默认 90° 时重置当前图只影响该位置', () {
      final state = ImageRotationState(globalDefaultQuarterTurns: 1);

      state.resetImage(1);

      expect(state.quarterTurnsFor(1), 0);
      expect(state.hasImageOverride(1), isTrue);
      expect(state.quarterTurnsFor(2), 1);
      expect(state.hasImageOverride(2), isFalse);
      expect(state.chapterFallbackQuarterTurns, 1);
    });
  });

  group('应用到本章', () {
    test('把绝对角度赋给本章所有图，含尚未加载的图片', () {
      final state = ImageRotationState();

      state.applyToChapter(2);

      expect(state.chapterQuarterTurns, 2);
      for (final position in <int>[1, 2, 3, 99]) {
        expect(state.quarterTurnsFor(position), 2);
        expect(state.hasImageOverride(position), isFalse);
      }
    });

    test('整章应用覆盖此前的单图调整（含显式 0°）', () {
      final state = ImageRotationState();
      state.setImageQuarterTurns(1, 3);
      state.setImageQuarterTurns(2, 0);

      state.applyToChapter(1);

      expect(state.quarterTurnsFor(1), 1);
      expect(state.quarterTurnsFor(2), 1);
      expect(state.hasImageOverride(1), isFalse);
      expect(state.hasImageOverride(2), isFalse);
      expect(state.imageOverrideQuarterTurns(1), isNull);
    });

    test('整章应用后仍可单调某一张', () {
      final state = ImageRotationState();
      state.applyToChapter(1);

      state.setImageQuarterTurns(2, 2);

      expect(state.chapterQuarterTurns, 1);
      expect(state.quarterTurnsFor(1), 1);
      expect(state.quarterTurnsFor(2), 2);
      expect(state.quarterTurnsFor(3), 1);
    });

    test('一张图重置后再应用 0° 可整章恢复', () {
      final state = ImageRotationState(globalDefaultQuarterTurns: 1);
      state.applyToChapter(3);
      state.resetImage(1);

      state.applyToChapter(0);

      expect(state.quarterTurnsFor(1), 0);
      expect(state.quarterTurnsFor(2), 0);
      expect(state.hasImageOverride(1), isFalse);
      expect(state.chapterQuarterTurns, 0);
      expect(state.globalDefaultQuarterTurns, 1);
    });

    test('整章应用不改全局默认', () {
      final state = ImageRotationState();

      state.applyToChapter(2);

      expect(state.globalDefaultQuarterTurns, 0);
      expect(state.chapterFallbackQuarterTurns, 0);
    });

    test('越界档位归一化后存储', () {
      final state = ImageRotationState();

      state.applyToChapter(5);

      expect(state.chapterQuarterTurns, 1);
      expect(state.quarterTurnsFor(1), 1);
    });

    test('优先级：单图显式值（含 0°）> 本章值 > 全局默认', () {
      final state = ImageRotationState(globalDefaultQuarterTurns: 1);
      expect(state.quarterTurnsFor(1), 1, reason: '只有全局默认');

      state.applyToChapter(2);
      expect(state.quarterTurnsFor(1), 2, reason: '本章值盖过全局默认');

      state.setImageQuarterTurns(1, 0);
      expect(state.quarterTurnsFor(1), 0, reason: '单图显式 0° 盖过本章值');
      expect(state.quarterTurnsFor(2), 2, reason: '其他位置仍是本章值');

      state.setImageQuarterTurns(2, 3);
      expect(state.quarterTurnsFor(2), 3, reason: '单图显式值盖过本章值');
      expect(state.quarterTurnsFor(3), 2, reason: '未设置位置仍是本章值');

      state.applyToChapter(0);
      expect(state.quarterTurnsFor(1), 0);
      expect(state.quarterTurnsFor(2), 0);
      expect(state.quarterTurnsFor(3), 0);
      expect(state.hasImageOverride(1), isFalse);
      expect(state.globalDefaultQuarterTurns, 1);
    });
  });

  group('会话全局默认', () {
    test('「设为全局默认」不改当前其他图片的角度', () {
      final state = ImageRotationState();
      state.setImageQuarterTurns(2, 2);

      state.setGlobalDefault(1);

      expect(state.globalDefaultQuarterTurns, 1);
      expect(state.chapterFallbackQuarterTurns, 0, reason: '本章快照保持不变');
      expect(state.quarterTurnsFor(1), 0);
      expect(state.quarterTurnsFor(2), 2);
      expect(state.quarterTurnsFor(3), 0);
    });

    test('新保存的全局默认在切章后的新章节生效', () {
      final state = ImageRotationState();

      state.setGlobalDefault(1);
      state.clearForChapterChange();

      expect(state.chapterFallbackQuarterTurns, 1);
      expect(state.quarterTurnsFor(1), 1);
      expect(state.quarterTurnsFor(4), 1);
      expect(state.hasImageOverride(1), isFalse);
    });

    test('普通旋转不改写全局默认', () {
      final state = ImageRotationState(globalDefaultQuarterTurns: 1);

      state.setImageQuarterTurns(1, 3);
      state.rotateImageClockwise(1);

      expect(state.globalDefaultQuarterTurns, 1);
      expect(state.quarterTurnsFor(1), 0);
    });

    test('全局默认越界档位归一化后保存', () {
      final state = ImageRotationState();

      state.setGlobalDefault(6);

      expect(state.globalDefaultQuarterTurns, 2);
    });
  });

  group('临时值清理', () {
    test('切章清除单图覆盖与本章值，回到全局默认', () {
      final state = ImageRotationState();
      state.applyToChapter(1);
      state.setImageQuarterTurns(2, 3);

      state.clearForChapterChange();

      expect(state.chapterQuarterTurns, isNull);
      expect(state.hasImageOverride(2), isFalse);
      expect(state.imageOverrideQuarterTurns(2), isNull);
      expect(state.quarterTurnsFor(1), 0);
      expect(state.quarterTurnsFor(2), 0);
    });

    test('换源清除单图覆盖与本章值', () {
      final state = ImageRotationState(globalDefaultQuarterTurns: 1);
      state.applyToChapter(2);
      state.setImageQuarterTurns(1, 0);

      state.clearForSourceChange();

      expect(state.chapterQuarterTurns, isNull);
      expect(state.hasImageOverride(1), isFalse);
      expect(state.quarterTurnsFor(1), 1);
      expect(state.quarterTurnsFor(5), 1);
    });

    test('退出清理临时值但保留全局默认', () {
      final state = ImageRotationState(globalDefaultQuarterTurns: 2);
      state.applyToChapter(3);
      state.setImageQuarterTurns(1, 0);
      state.setGlobalDefault(2);

      state.clearOnExit();

      expect(state.chapterQuarterTurns, isNull);
      expect(state.hasImageOverride(1), isFalse);
      expect(state.globalDefaultQuarterTurns, 2);
      expect(state.chapterFallbackQuarterTurns, 2);
      expect(state.quarterTurnsFor(1), 2);
    });

    test('切章后新章的同一位置不再沿用旧章的显式 0°', () {
      final state = ImageRotationState(globalDefaultQuarterTurns: 1);
      state.resetImage(1);

      state.clearForChapterChange();

      expect(state.quarterTurnsFor(1), 1);
      expect(state.hasImageOverride(1), isFalse);
    });
  });

  group('图位置参数', () {
    test('位置从 1 起，越界参数被拒绝', () {
      final state = ImageRotationState();

      expect(() => state.quarterTurnsFor(0), throwsRangeError);
      expect(() => state.setImageQuarterTurns(0, 1), throwsRangeError);
      expect(() => state.resetImage(0), throwsRangeError);
      expect(() => state.hasImageOverride(-1), throwsRangeError);
      expect(() => state.imageOverrideQuarterTurns(-1), throwsRangeError);
    });
  });
}
