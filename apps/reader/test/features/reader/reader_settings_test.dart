import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';

void main() {
  group('默认值', () {
    test('与设计约定一致', () {
      const settings = ReaderSettings.defaults;
      expect(settings, const ReaderSettings());
      expect(settings.fontSize, 18);
      expect(settings.lineHeight, 1.6);
      expect(settings.paragraphSpacing, 0.5);
      expect(settings.firstLineIndent, isTrue);
      expect(settings.align, ReaderAlign.justify);
      expect(settings.themeId, ReaderThemeId.paper);
      expect(settings.pageMode, ReaderPageMode.auto);
      expect(settings.marginLevel, 1);
      expect(settings.palette.id, ReaderThemeId.paper);
      expect(settings.pageTurnAnimation, ReaderPageTurnAnimation.cover);
    });
  });

  group('copyWith 收敛边界', () {
    const defaults = ReaderSettings.defaults;

    test('字号、行距、段距、边距超界会被收敛', () {
      expect(
        defaults.copyWith(fontSize: 200).fontSize,
        ReaderSettings.maxFontSize,
      );
      expect(
        defaults.copyWith(fontSize: 1).fontSize,
        ReaderSettings.minFontSize,
      );
      expect(
        defaults.copyWith(lineHeight: 9).lineHeight,
        ReaderSettings.maxLineHeight,
      );
      expect(
        defaults.copyWith(lineHeight: 0.2).lineHeight,
        ReaderSettings.minLineHeight,
      );
      expect(
        defaults.copyWith(paragraphSpacing: 8).paragraphSpacing,
        ReaderSettings.maxParagraphSpacing,
      );
      expect(
        defaults.copyWith(paragraphSpacing: -3).paragraphSpacing,
        ReaderSettings.minParagraphSpacing,
      );
      expect(
        defaults.copyWith(marginLevel: 12).marginLevel,
        ReaderSettings.maxMarginLevel,
      );
      expect(
        defaults.copyWith(marginLevel: -2).marginLevel,
        ReaderSettings.minMarginLevel,
      );
    });

    test('未指定的字段保持不变', () {
      final next = defaults.copyWith(fontSize: 22, themeId: ReaderThemeId.night);
      expect(next.fontSize, 22);
      expect(next.themeId, ReaderThemeId.night);
      expect(next.lineHeight, defaults.lineHeight);
      expect(next.align, defaults.align);
      expect(next.pageMode, defaults.pageMode);
    });
  });

  group('JSON 往返与容错', () {
    const custom = ReaderSettings(
      fontSize: 24,
      lineHeight: 1.8,
      paragraphSpacing: 0.8,
      firstLineIndent: false,
      align: ReaderAlign.center,
      themeId: ReaderThemeId.green,
      pageMode: ReaderPageMode.scroll,
      marginLevel: 2,
      pageTurnAnimation: ReaderPageTurnAnimation.slideFade,
    );

    test('往返后完全相等', () {
      final restored = ReaderSettings.fromJson(
        jsonDecode(jsonEncode(custom.toJson())),
      );
      expect(restored, custom);
      expect(restored.hashCode, custom.hashCode);
      expect(restored.pageTurnAnimation, ReaderPageTurnAnimation.slideFade);
    });

    test('缺失或非法数据回退默认值', () {
      expect(ReaderSettings.fromJson(null), ReaderSettings.defaults);
      expect(ReaderSettings.fromJson('坏数据'), ReaderSettings.defaults);
      expect(ReaderSettings.fromJson(<String, dynamic>{}), ReaderSettings.defaults);
      expect(
        ReaderSettings.fromJson(<String, dynamic>{
          'fontSize': '不是数字',
          'themeId': 'neon',
          'align': 'diagonal',
          'pageMode': 'flip',
        }),
        ReaderSettings.defaults,
      );
    });

    test('数字字符串与越界值会被正确解析并收敛', () {
      final parsed = ReaderSettings.fromJson(<String, dynamic>{
        'fontSize': '22',
        'lineHeight': 99,
        'paragraphSpacing': '1.25',
        'firstLineIndent': false,
        'align': 'start',
        'themeId': 'night',
        'pageMode': 'paged',
        'marginLevel': 99,
        'pageTurnAnimation': 'none',
      });
      expect(parsed.fontSize, 22);
      expect(parsed.lineHeight, ReaderSettings.maxLineHeight);
      expect(parsed.paragraphSpacing, 1.25);
      expect(parsed.firstLineIndent, isFalse);
      expect(parsed.align, ReaderAlign.start);
      expect(parsed.themeId, ReaderThemeId.night);
      expect(parsed.pageMode, ReaderPageMode.paged);
      expect(parsed.marginLevel, ReaderSettings.maxMarginLevel);
      expect(parsed.pageTurnAnimation, ReaderPageTurnAnimation.none);
    });
  });

  group('horizontalPadding 三档响应式', () {
    const defaults = ReaderSettings.defaults;

    test('手机 (<600) 取紧凑边距', () {
      expect(defaults.horizontalPadding(400), 18);
      expect(defaults.copyWith(marginLevel: 0).horizontalPadding(400), 12);
      expect(defaults.copyWith(marginLevel: 2).horizontalPadding(400), 26);
      expect(defaults.copyWith(marginLevel: 3).horizontalPadding(400), 36);
      expect(defaults.horizontalPadding(599), 18);
    });

    test('平板 (600–1023) 取中等边距', () {
      expect(defaults.horizontalPadding(600), 44);
      expect(defaults.copyWith(marginLevel: 0).horizontalPadding(800), 28);
      expect(defaults.copyWith(marginLevel: 3).horizontalPadding(1023), 88);
    });

    test('桌面 (≥1024) 取宽松边距', () {
      expect(defaults.horizontalPadding(1024), 64);
      expect(defaults.copyWith(marginLevel: 0).horizontalPadding(1440), 40);
      expect(defaults.copyWith(marginLevel: 3).horizontalPadding(1440), 128);
    });
  });

  group('段落间距与主题', () {
    test('paragraphGapPixels 随字号、行距、段距变化', () {
      expect(ReaderSettings.defaults.paragraphGapPixels(), closeTo(14.4, 1e-9));
      expect(
        ReaderSettings.defaults
            .copyWith(fontSize: 20, lineHeight: 2, paragraphSpacing: 1)
            .paragraphGapPixels(),
        closeTo(40, 1e-9),
      );
    });

    test('四套阅读主题齐全且可切换', () {
      expect(ReaderThemeId.values.length, 4);
      expect(ReaderThemes.all.length, 4);
      for (final id in ReaderThemeId.values) {
        expect(ReaderThemes.byId(id).id, id);
      }
      expect(ReaderThemes.byId(ReaderThemeId.night).isDark, isTrue);
      expect(ReaderThemes.byId(ReaderThemeId.paper).isDark, isFalse);
      expect(
        const ReaderSettings().copyWith(themeId: ReaderThemeId.green).palette.id,
        ReaderThemeId.green,
      );
    });
  });

  group('枚举与常量文案', () {
    test('中文文案', () {
      expect(ReaderThemeId.paper.label, '纸白');
      expect(ReaderThemeId.sepia.label, '羊皮纸');
      expect(ReaderThemeId.green.label, '护眼');
      expect(ReaderThemeId.night.label, '夜间');
      expect(ReaderPageMode.auto.label, '自动');
      expect(ReaderPageMode.paged.label, '翻页');
      expect(ReaderPageMode.scroll.label, '滚动');
      expect(ReaderPageTurnAnimation.slideFade.label, '滑淡');
      expect(ReaderPageTurnAnimation.cover.label, '覆盖');
      expect(ReaderPageTurnAnimation.none.label, '无动画');
      expect(ReaderAlign.justify.label, '两端');
      expect(ReaderAlign.start.label, '左对齐');
      expect(ReaderAlign.center.label, '居中');
    });

    test('版式常量', () {
      expect(ReaderSettings.marginLabels, ['窄', '适中', '宽', '宽裕']);
      expect(ReaderSettings.indentPrefix, '\u3000\u3000');
      expect(ReaderSettings.contentMaxWidth, 720);
    });
  });

  group('图片旋转角度 imageQuarterTurns', () {
    const defaults = ReaderSettings.defaults;

    test('默认值为 0，四档（0/90/180/270）均可设置', () {
      expect(defaults.imageQuarterTurns, 0);
      expect(const ReaderSettings().imageQuarterTurns, 0);
      expect(ReaderSettings.defaultImageQuarterTurns, 0);
      expect(ReaderSettings.minImageQuarterTurns, 0);
      expect(ReaderSettings.maxImageQuarterTurns, 3);
      for (var turns = 0; turns <= 3; turns++) {
        final next = defaults.copyWith(imageQuarterTurns: turns);
        expect(next.imageQuarterTurns, turns);
      }
    });

    test('copyWith 越界值收敛到 0..3', () {
      expect(defaults.copyWith(imageQuarterTurns: 4).imageQuarterTurns, 3);
      expect(defaults.copyWith(imageQuarterTurns: 999).imageQuarterTurns, 3);
      expect(defaults.copyWith(imageQuarterTurns: -1).imageQuarterTurns, 0);
      expect(defaults.copyWith(imageQuarterTurns: -7).imageQuarterTurns, 0);
    });

    test('copyWith 未指定时保持原角度', () {
      final rotated = defaults.copyWith(imageQuarterTurns: 2);
      final styled = rotated.copyWith(fontSize: 24);
      expect(styled.imageQuarterTurns, 2);
      expect(styled.fontSize, 24);
    });

    test('JSON 往返保留角度且完全相等', () {
      final custom = defaults.copyWith(imageQuarterTurns: 2);
      final encoded = custom.toJson();
      expect(encoded['imageQuarterTurns'], 2);
      final restored = ReaderSettings.fromJson(jsonDecode(jsonEncode(encoded)));
      expect(restored.imageQuarterTurns, 2);
      expect(restored, custom);
      expect(restored.hashCode, custom.hashCode);
    });

    test('旧数据缺字段时默认 0', () {
      final legacy = <String, dynamic>{'fontSize': 22, 'themeId': 'night'};
      expect(legacy.containsKey('imageQuarterTurns'), isFalse);
      final parsed = ReaderSettings.fromJson(legacy);
      expect(parsed.imageQuarterTurns, 0);
      expect(parsed.fontSize, 22);
      expect(parsed.themeId, ReaderThemeId.night);
    });

    test('非法与越界值归一化到 0..3', () {
      expect(
        ReaderSettings.fromJson(<String, dynamic>{
          'imageQuarterTurns': '不是数字',
        }).imageQuarterTurns,
        0,
      );
      expect(
        ReaderSettings.fromJson(<String, dynamic>{'imageQuarterTurns': true})
            .imageQuarterTurns,
        0,
      );
      expect(
        ReaderSettings.fromJson(<String, dynamic>{'imageQuarterTurns': null})
            .imageQuarterTurns,
        0,
      );
      expect(
        ReaderSettings.fromJson(<String, dynamic>{'imageQuarterTurns': 9})
            .imageQuarterTurns,
        ReaderSettings.maxImageQuarterTurns,
      );
      expect(
        ReaderSettings.fromJson(<String, dynamic>{'imageQuarterTurns': -4})
            .imageQuarterTurns,
        ReaderSettings.minImageQuarterTurns,
      );
      expect(
        ReaderSettings.fromJson(<String, dynamic>{'imageQuarterTurns': '3'})
            .imageQuarterTurns,
        3,
      );
      expect(
        ReaderSettings.fromJson(<String, dynamic>{'imageQuarterTurns': 1.6})
            .imageQuarterTurns,
        2,
      );
    });

    test('相等性与哈希包含角度', () {
      final base = defaults.copyWith(imageQuarterTurns: 2);
      final same = defaults.copyWith(imageQuarterTurns: 2);
      final other = defaults.copyWith(imageQuarterTurns: 3);
      expect(base, same);
      expect(base.hashCode, same.hashCode);
      expect(base == other, isFalse);
      expect(base == defaults, isFalse);
    });
  });

  group('隐藏状态栏 hideStatusBar', () {
    const defaults = ReaderSettings.defaults;

    test('默认关闭，可开启且未指定时保持原值', () {
      expect(defaults.hideStatusBar, isFalse);
      expect(const ReaderSettings().hideStatusBar, isFalse);
      final hidden = defaults.copyWith(hideStatusBar: true);
      expect(hidden.hideStatusBar, isTrue);
      expect(hidden.copyWith(fontSize: 24).hideStatusBar, isTrue);
      expect(hidden.copyWith(hideStatusBar: false).hideStatusBar, isFalse);
    });

    test('JSON 往返保留开关且完全相等', () {
      final hidden = defaults.copyWith(hideStatusBar: true);
      final encoded = hidden.toJson();
      expect(encoded['hideStatusBar'], isTrue);
      final restored = ReaderSettings.fromJson(jsonDecode(jsonEncode(encoded)));
      expect(restored.hideStatusBar, isTrue);
      expect(restored, hidden);
      expect(restored.hashCode, hidden.hashCode);
    });

    test('旧配置缺字段或非法值回退 false', () {
      final legacy = <String, dynamic>{'fontSize': 22, 'themeId': 'night'};
      expect(legacy.containsKey('hideStatusBar'), isFalse);
      final parsed = ReaderSettings.fromJson(legacy);
      expect(parsed.hideStatusBar, isFalse);
      expect(parsed.fontSize, 22);
      expect(
        ReaderSettings.fromJson(<String, dynamic>{
          'hideStatusBar': 'yes',
        }).hideStatusBar,
        isFalse,
      );
      expect(
        ReaderSettings.fromJson(<String, dynamic>{
          'hideStatusBar': null,
        }).hideStatusBar,
        isFalse,
      );
    });

    test('相等性与哈希包含开关', () {
      final hidden = defaults.copyWith(hideStatusBar: true);
      final same = defaults.copyWith(hideStatusBar: true);
      expect(hidden, same);
      expect(hidden.hashCode, same.hashCode);
      expect(hidden == defaults, isFalse);
    });
  });

  group('翻页动画 pageTurnAnimation', () {
    const defaults = ReaderSettings.defaults;

    test('默认覆盖且枚举序列化名为 slideFade / cover / none', () {
      expect(defaults.pageTurnAnimation, ReaderPageTurnAnimation.cover);
      expect(
        const ReaderSettings().pageTurnAnimation,
        ReaderPageTurnAnimation.cover,
      );
      expect(ReaderPageTurnAnimation.values.map((v) => v.name), [
        'slideFade',
        'cover',
        'none',
      ]);
      expect(ReaderPageTurnAnimation.values.map((v) => v.label), [
        '滑淡',
        '覆盖',
        '无动画',
      ]);
    });

    test('copyWith 可设置三档，未指定时保持原值', () {
      for (final animation in ReaderPageTurnAnimation.values) {
        final next = defaults.copyWith(pageTurnAnimation: animation);
        expect(next.pageTurnAnimation, animation);
        expect(next.copyWith(fontSize: 24).pageTurnAnimation, animation);
      }
      expect(
        defaults
            .copyWith(pageTurnAnimation: ReaderPageTurnAnimation.slideFade)
            .copyWith(pageTurnAnimation: ReaderPageTurnAnimation.cover)
            .pageTurnAnimation,
        ReaderPageTurnAnimation.cover,
      );
    });

    test('JSON 写入并往返保留动画且完全相等', () {
      for (final animation in ReaderPageTurnAnimation.values) {
        final custom = defaults.copyWith(pageTurnAnimation: animation);
        final encoded = custom.toJson();
        expect(encoded['pageTurnAnimation'], animation.name);
        final restored = ReaderSettings.fromJson(
          jsonDecode(jsonEncode(encoded)),
        );
        expect(restored.pageTurnAnimation, animation);
        expect(restored, custom);
        expect(restored.hashCode, custom.hashCode);
      }
      expect(
        defaults.toJson().keys.toSet(),
        <String>{
          'fontSize',
          'lineHeight',
          'paragraphSpacing',
          'firstLineIndent',
          'align',
          'themeId',
          'pageMode',
          'marginLevel',
          'fontFamily',
          'sidebarHand',
          'imageQuarterTurns',
          'hideStatusBar',
          'pageTurnAnimation',
          'preloadChapterCount',
        },
      );
    });

    test('缺字段或非法值回退 cover', () {
      final legacy = <String, dynamic>{'fontSize': 22, 'themeId': 'night'};
      expect(legacy.containsKey('pageTurnAnimation'), isFalse);
      final parsed = ReaderSettings.fromJson(legacy);
      expect(parsed.pageTurnAnimation, ReaderPageTurnAnimation.cover);
      expect(parsed.fontSize, 22);
      expect(parsed.themeId, ReaderThemeId.night);

      for (final invalid in <Object?>[
        'flip',
        'Cover',
        '',
        null,
        1,
        true,
      ]) {
        expect(
          ReaderSettings.fromJson(<String, dynamic>{
            'pageTurnAnimation': invalid,
          }).pageTurnAnimation,
          ReaderPageTurnAnimation.cover,
          reason: '非法值 $invalid 应回退 cover',
        );
      }
    });

    test('相等性与哈希包含动画', () {
      final slideFade = defaults.copyWith(
        pageTurnAnimation: ReaderPageTurnAnimation.slideFade,
      );
      final same = defaults.copyWith(
        pageTurnAnimation: ReaderPageTurnAnimation.slideFade,
      );
      final none = defaults.copyWith(
        pageTurnAnimation: ReaderPageTurnAnimation.none,
      );
      expect(slideFade, same);
      expect(slideFade.hashCode, same.hashCode);
      expect(slideFade == none, isFalse);
      expect(slideFade == defaults, isFalse);
      expect(defaults == none, isFalse);
    });
  });

  group('预加载章数 preloadChapterCount', () {
    const defaults = ReaderSettings.defaults;

    test('默认 1 章，区间 0..24，0 表示关闭', () {
      expect(defaults.preloadChapterCount, 1);
      expect(const ReaderSettings().preloadChapterCount, 1);
      expect(ReaderSettings.defaultPreloadChapterCount, 1);
      expect(ReaderSettings.minPreloadChapterCount, 0);
      expect(ReaderSettings.maxPreloadChapterCount, 24);
      expect(
        const ReaderSettings(preloadChapterCount: 0).preloadChapterCount,
        0,
      );
      expect(
        const ReaderSettings(preloadChapterCount: 24).preloadChapterCount,
        24,
      );
    });

    test('copyWith 越界值收敛到 0..24', () {
      expect(defaults.copyWith(preloadChapterCount: -1).preloadChapterCount, 0);
      expect(defaults.copyWith(preloadChapterCount: -99).preloadChapterCount, 0);
      expect(
        defaults.copyWith(preloadChapterCount: 25).preloadChapterCount,
        ReaderSettings.maxPreloadChapterCount,
      );
      expect(
        defaults.copyWith(preloadChapterCount: 999).preloadChapterCount,
        ReaderSettings.maxPreloadChapterCount,
      );
      expect(defaults.copyWith(preloadChapterCount: 0).preloadChapterCount, 0);
      expect(defaults.copyWith(preloadChapterCount: 8).preloadChapterCount, 8);
    });

    test('copyWith 未指定时保持原值', () {
      final eight = defaults.copyWith(preloadChapterCount: 8);
      final styled = eight.copyWith(fontSize: 24);
      expect(styled.preloadChapterCount, 8);
      expect(styled.fontSize, 24);
    });

    test('JSON 往返保留预加载章数且完全相等', () {
      final custom = defaults.copyWith(preloadChapterCount: 6);
      final encoded = custom.toJson();
      expect(encoded['preloadChapterCount'], 6);
      final restored = ReaderSettings.fromJson(jsonDecode(jsonEncode(encoded)));
      expect(restored.preloadChapterCount, 6);
      expect(restored, custom);
      expect(restored.hashCode, custom.hashCode);
    });

    test('旧数据缺字段时默认 1 章', () {
      final legacy = <String, dynamic>{'fontSize': 22, 'themeId': 'night'};
      expect(legacy.containsKey('preloadChapterCount'), isFalse);
      final parsed = ReaderSettings.fromJson(legacy);
      expect(parsed.preloadChapterCount, ReaderSettings.defaultPreloadChapterCount);
      expect(parsed.fontSize, 22);
      expect(parsed.themeId, ReaderThemeId.night);
    });

    test('非法与越界值归一化到 0..24', () {
      expect(
        ReaderSettings.fromJson(<String, dynamic>{
          'preloadChapterCount': '不是数字',
        }).preloadChapterCount,
        ReaderSettings.defaultPreloadChapterCount,
      );
      expect(
        ReaderSettings.fromJson(<String, dynamic>{'preloadChapterCount': true})
            .preloadChapterCount,
        ReaderSettings.defaultPreloadChapterCount,
      );
      expect(
        ReaderSettings.fromJson(<String, dynamic>{'preloadChapterCount': null})
            .preloadChapterCount,
        ReaderSettings.defaultPreloadChapterCount,
      );
      expect(
        ReaderSettings.fromJson(<String, dynamic>{'preloadChapterCount': 99})
            .preloadChapterCount,
        ReaderSettings.maxPreloadChapterCount,
      );
      expect(
        ReaderSettings.fromJson(<String, dynamic>{'preloadChapterCount': -5})
            .preloadChapterCount,
        ReaderSettings.minPreloadChapterCount,
      );
      expect(
        ReaderSettings.fromJson(<String, dynamic>{'preloadChapterCount': '3'})
            .preloadChapterCount,
        3,
      );
      expect(
        ReaderSettings.fromJson(<String, dynamic>{'preloadChapterCount': 0})
            .preloadChapterCount,
        0,
      );
    });

    test('相等性与哈希包含预加载章数', () {
      final base = defaults.copyWith(preloadChapterCount: 4);
      final same = defaults.copyWith(preloadChapterCount: 4);
      final other = defaults.copyWith(preloadChapterCount: 5);
      expect(base, same);
      expect(base.hashCode, same.hashCode);
      expect(base == other, isFalse);
      expect(base == defaults, isFalse);
    });
  });
}
