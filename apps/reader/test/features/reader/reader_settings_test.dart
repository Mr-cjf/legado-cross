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
      expect(settings.preloadImageCount, 2);
      expect(settings.downloadImageConcurrency, 4);
      expect(settings.downloadIncludeImages, isTrue);
      expect(settings.imagePinnedMaxBytes, 1073741824);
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
          'preloadImageCount',
          'preloadWifiOnly',
          'downloadImageConcurrency',
          'downloadIncludeImages',
          'imageCacheMaxBytes',
          'imagePinnedMaxBytes',
          'castTint',
          'speechRate',
          'speechAutoNextChapter',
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

  group('图文下载与预缓存字段', () {
    const defaults = ReaderSettings.defaults;

    test('默认值与常量：图片预取 2 章 / 并发 4 / 含图 / 1 GiB 配额', () {
      expect(defaults.preloadImageCount, 2);
      expect(defaults.downloadImageConcurrency, 4);
      expect(defaults.downloadIncludeImages, isTrue);
      expect(defaults.imagePinnedMaxBytes, 1073741824);
      expect(const ReaderSettings().preloadImageCount, 2);
      expect(const ReaderSettings().downloadImageConcurrency, 4);
      expect(const ReaderSettings().downloadIncludeImages, isTrue);
      expect(const ReaderSettings().imagePinnedMaxBytes, 1073741824);
      expect(ReaderSettings.defaultPreloadImageCount, 2);
      expect(ReaderSettings.minPreloadImageCount, 0);
      expect(ReaderSettings.maxPreloadImageCount, 24);
      expect(ReaderSettings.minPreloadImageCount, ReaderSettings.minPreloadChapterCount);
      expect(ReaderSettings.maxPreloadImageCount, ReaderSettings.maxPreloadChapterCount);
      expect(ReaderSettings.defaultDownloadImageConcurrency, 4);
      expect(ReaderSettings.minDownloadImageConcurrency, 1);
      expect(ReaderSettings.maxDownloadImageConcurrency, 8);
      expect(ReaderSettings.defaultDownloadIncludeImages, isTrue);
      expect(
        const ReaderSettings().downloadIncludeImages,
        ReaderSettings.defaultDownloadIncludeImages,
      );
      expect(ReaderSettings.defaultImagePinnedMaxBytes, 1073741824);
      expect(ReaderSettings.minImagePinnedMaxBytes, 0);
      expect(ReaderSettings.maxImagePinnedMaxBytes, 17179869184);
    });

    test('copyWith 可设置，未指定时保持原值', () {
      final custom = defaults.copyWith(
        preloadImageCount: 0,
        downloadImageConcurrency: 8,
        downloadIncludeImages: false,
        imagePinnedMaxBytes: 2147483648,
      );
      expect(custom.preloadImageCount, 0);
      expect(custom.downloadImageConcurrency, 8);
      expect(custom.downloadIncludeImages, isFalse);
      expect(custom.imagePinnedMaxBytes, 2147483648);

      final styled = custom.copyWith(fontSize: 24);
      expect(styled.preloadImageCount, 0);
      expect(styled.downloadImageConcurrency, 8);
      expect(styled.downloadIncludeImages, isFalse);
      expect(styled.imagePinnedMaxBytes, 2147483648);
      expect(styled.fontSize, 24);
    });

    test('copyWith 越界值收敛到各自区间', () {
      expect(defaults.copyWith(preloadImageCount: -1).preloadImageCount, 0);
      expect(
        defaults.copyWith(preloadImageCount: 25).preloadImageCount,
        ReaderSettings.maxPreloadImageCount,
      );
      expect(defaults.copyWith(preloadImageCount: 24).preloadImageCount, 24);
      expect(
        defaults.copyWith(downloadImageConcurrency: 0).downloadImageConcurrency,
        ReaderSettings.minDownloadImageConcurrency,
      );
      expect(
        defaults.copyWith(downloadImageConcurrency: -3).downloadImageConcurrency,
        ReaderSettings.minDownloadImageConcurrency,
      );
      expect(
        defaults.copyWith(downloadImageConcurrency: 9).downloadImageConcurrency,
        ReaderSettings.maxDownloadImageConcurrency,
      );
      expect(
        defaults.copyWith(imagePinnedMaxBytes: -1).imagePinnedMaxBytes,
        ReaderSettings.minImagePinnedMaxBytes,
      );
      expect(
        defaults.copyWith(imagePinnedMaxBytes: 1 << 40).imagePinnedMaxBytes,
        ReaderSettings.maxImagePinnedMaxBytes,
      );
    });

    test('JSON 往返保留四个字段且键名为 camelCase', () {
      final custom = defaults.copyWith(
        preloadImageCount: 6,
        downloadImageConcurrency: 3,
        downloadIncludeImages: false,
        imagePinnedMaxBytes: 536870912,
      );
      final encoded = custom.toJson();
      expect(encoded['preloadImageCount'], 6);
      expect(encoded['downloadImageConcurrency'], 3);
      expect(encoded['downloadIncludeImages'], isFalse);
      expect(encoded['imagePinnedMaxBytes'], 536870912);
      final restored = ReaderSettings.fromJson(jsonDecode(jsonEncode(encoded)));
      expect(restored.preloadImageCount, 6);
      expect(restored.downloadImageConcurrency, 3);
      expect(restored.downloadIncludeImages, isFalse);
      expect(restored.imagePinnedMaxBytes, 536870912);
      expect(restored, custom);
      expect(restored.hashCode, custom.hashCode);

      final defaultEncoded = defaults.toJson();
      expect(defaultEncoded['preloadImageCount'], 2);
      expect(defaultEncoded['downloadImageConcurrency'], 4);
      expect(defaultEncoded['downloadIncludeImages'], isTrue);
      expect(defaultEncoded['imagePinnedMaxBytes'], 1073741824);
    });

    test('旧 JSON 缺字段时回退默认值', () {
      final legacy = <String, dynamic>{'fontSize': 22, 'themeId': 'night'};
      for (final key in <String>[
        'preloadImageCount',
        'downloadImageConcurrency',
        'downloadIncludeImages',
        'imagePinnedMaxBytes',
      ]) {
        expect(legacy.containsKey(key), isFalse);
      }
      final parsed = ReaderSettings.fromJson(legacy);
      expect(parsed.preloadImageCount, 2);
      expect(parsed.downloadImageConcurrency, 4);
      expect(
        parsed.downloadIncludeImages,
        ReaderSettings.defaultDownloadIncludeImages,
      );
      expect(parsed.imagePinnedMaxBytes, 1073741824);
      expect(parsed.fontSize, 22);
      expect(parsed.themeId, ReaderThemeId.night);
    });

    test('非法值回退默认，不抛异常', () {
      for (final invalid in <Object?>['不是数字', '', true, null, <int>[]]) {
        final parsed = ReaderSettings.fromJson(<String, dynamic>{
          'preloadImageCount': invalid,
          'downloadImageConcurrency': invalid,
          'imagePinnedMaxBytes': invalid,
        });
        expect(
          parsed.preloadImageCount,
          ReaderSettings.defaultPreloadImageCount,
          reason: 'preloadImageCount 非法值 $invalid 应回退默认',
        );
        expect(
          parsed.downloadImageConcurrency,
          ReaderSettings.defaultDownloadImageConcurrency,
          reason: 'downloadImageConcurrency 非法值 $invalid 应回退默认',
        );
        expect(
          parsed.imagePinnedMaxBytes,
          ReaderSettings.defaultImagePinnedMaxBytes,
          reason: 'imagePinnedMaxBytes 非法值 $invalid 应回退默认',
        );
      }
      for (final invalid in <Object?>['yes', '', 0, 1, null, <String, dynamic>{}]) {
        expect(
          ReaderSettings.fromJson(<String, dynamic>{
            'downloadIncludeImages': invalid,
          }).downloadIncludeImages,
          ReaderSettings.defaultDownloadIncludeImages,
          reason: 'downloadIncludeImages 非法值 $invalid 应回退默认',
        );
      }
      expect(
        ReaderSettings.fromJson(<String, dynamic>{
          'preloadImageCount': double.nan,
          'downloadImageConcurrency': double.infinity,
          'imagePinnedMaxBytes': double.negativeInfinity,
        }),
        ReaderSettings.defaults,
      );
      final huge = ReaderSettings.fromJson(<String, dynamic>{
        'preloadImageCount': 1.5e300,
        'downloadImageConcurrency': 1.5e300,
        'imagePinnedMaxBytes': 1.5e300,
      });
      expect(huge.preloadImageCount, ReaderSettings.maxPreloadImageCount);
      expect(
        huge.downloadImageConcurrency,
        ReaderSettings.maxDownloadImageConcurrency,
      );
      expect(huge.imagePinnedMaxBytes, ReaderSettings.maxImagePinnedMaxBytes);
    });

    test('越界值与数字字符串被解析并收敛', () {
      final parsed = ReaderSettings.fromJson(<String, dynamic>{
        'preloadImageCount': 99,
        'downloadImageConcurrency': 0,
        'downloadIncludeImages': false,
        'imagePinnedMaxBytes': -5,
      });
      expect(parsed.preloadImageCount, ReaderSettings.maxPreloadImageCount);
      expect(
        parsed.downloadImageConcurrency,
        ReaderSettings.minDownloadImageConcurrency,
      );
      expect(parsed.downloadIncludeImages, isFalse);
      expect(parsed.imagePinnedMaxBytes, ReaderSettings.minImagePinnedMaxBytes);

      final lower = ReaderSettings.fromJson(<String, dynamic>{
        'preloadImageCount': -3,
        'downloadImageConcurrency': 99,
        'imagePinnedMaxBytes': 1 << 40,
      });
      expect(lower.preloadImageCount, ReaderSettings.minPreloadImageCount);
      expect(
        lower.downloadImageConcurrency,
        ReaderSettings.maxDownloadImageConcurrency,
      );
      expect(lower.imagePinnedMaxBytes, ReaderSettings.maxImagePinnedMaxBytes);

      final fromStrings = ReaderSettings.fromJson(<String, dynamic>{
        'preloadImageCount': '6',
        'downloadImageConcurrency': '3',
        'imagePinnedMaxBytes': '2147483648',
      });
      expect(fromStrings.preloadImageCount, 6);
      expect(fromStrings.downloadImageConcurrency, 3);
      expect(fromStrings.imagePinnedMaxBytes, 2147483648);

      final rounded = ReaderSettings.fromJson(<String, dynamic>{
        'preloadImageCount': 4.6,
        'downloadImageConcurrency': 5.4,
        'imagePinnedMaxBytes': 1073741824.0,
      });
      expect(rounded.preloadImageCount, 5);
      expect(rounded.downloadImageConcurrency, 5);
      expect(rounded.imagePinnedMaxBytes, 1073741824);
    });

    test('相等性与哈希包含四个新字段', () {
      final base = defaults.copyWith(
        preloadImageCount: 6,
        downloadImageConcurrency: 3,
        downloadIncludeImages: false,
        imagePinnedMaxBytes: 536870912,
      );
      final same = defaults.copyWith(
        preloadImageCount: 6,
        downloadImageConcurrency: 3,
        downloadIncludeImages: false,
        imagePinnedMaxBytes: 536870912,
      );
      expect(base, same);
      expect(base.hashCode, same.hashCode);
      expect(base == defaults, isFalse);
      expect(defaults.copyWith(preloadImageCount: 3) == defaults, isFalse);
      expect(
        defaults.copyWith(downloadImageConcurrency: 5) == defaults,
        isFalse,
      );
      expect(
        defaults.copyWith(downloadIncludeImages: false) == defaults,
        isFalse,
      );
      expect(
        defaults.copyWith(imagePinnedMaxBytes: 2147483648) == defaults,
        isFalse,
      );
    });
  });

  group('多角色朗读设置 castTint / speechRate / speechAutoNextChapter', () {
    const defaults = ReaderSettings.defaults;

    test('默认值：不着色 / 语速 1.0 / 自动下一章开启', () {
      expect(defaults.castTint, isFalse);
      expect(defaults.speechRate, 1.0);
      expect(defaults.speechAutoNextChapter, isTrue);
      expect(const ReaderSettings().castTint, isFalse);
      expect(const ReaderSettings().speechRate, 1.0);
      expect(const ReaderSettings().speechAutoNextChapter, isTrue);
      expect(ReaderSettings.defaultSpeechRate, 1.0);
      expect(ReaderSettings.minSpeechRate, 0.5);
      expect(ReaderSettings.maxSpeechRate, 2.0);
    });

    test('copyWith 可设置，未指定时保持原值', () {
      final custom = defaults.copyWith(
        castTint: true,
        speechRate: 1.5,
        speechAutoNextChapter: false,
      );
      expect(custom.castTint, isTrue);
      expect(custom.speechRate, 1.5);
      expect(custom.speechAutoNextChapter, isFalse);

      final styled = custom.copyWith(fontSize: 24);
      expect(styled.castTint, isTrue);
      expect(styled.speechRate, 1.5);
      expect(styled.speechAutoNextChapter, isFalse);
      expect(styled.fontSize, 24);
    });

    test('copyWith 语速越界收敛到 0.5–2.0', () {
      expect(defaults.copyWith(speechRate: 0.1).speechRate, 0.5);
      expect(defaults.copyWith(speechRate: -3).speechRate, 0.5);
      expect(defaults.copyWith(speechRate: 9).speechRate, 2.0);
      expect(defaults.copyWith(speechRate: 0.5).speechRate, 0.5);
      expect(defaults.copyWith(speechRate: 2.0).speechRate, 2.0);
      expect(defaults.copyWith(speechRate: 1.25).speechRate, 1.25);
    });

    test('JSON 往返保留三字段且键名为 camelCase', () {
      final custom = defaults.copyWith(
        castTint: true,
        speechRate: 1.25,
        speechAutoNextChapter: false,
      );
      final encoded = custom.toJson();
      expect(encoded['castTint'], isTrue);
      expect(encoded['speechRate'], 1.25);
      expect(encoded['speechAutoNextChapter'], isFalse);
      final restored = ReaderSettings.fromJson(jsonDecode(jsonEncode(encoded)));
      expect(restored.castTint, isTrue);
      expect(restored.speechRate, 1.25);
      expect(restored.speechAutoNextChapter, isFalse);
      expect(restored, custom);
      expect(restored.hashCode, custom.hashCode);

      final defaultEncoded = defaults.toJson();
      expect(defaultEncoded['castTint'], isFalse);
      expect(defaultEncoded['speechRate'], 1.0);
      expect(defaultEncoded['speechAutoNextChapter'], isTrue);
    });

    test('旧数据缺字段回退默认值', () {
      final legacy = <String, dynamic>{'fontSize': 22, 'themeId': 'night'};
      expect(legacy.containsKey('castTint'), isFalse);
      expect(legacy.containsKey('speechRate'), isFalse);
      expect(legacy.containsKey('speechAutoNextChapter'), isFalse);
      final parsed = ReaderSettings.fromJson(legacy);
      expect(parsed.castTint, isFalse);
      expect(parsed.speechRate, ReaderSettings.defaultSpeechRate);
      expect(parsed.speechAutoNextChapter, isTrue);
      expect(parsed.fontSize, 22);
      expect(parsed.themeId, ReaderThemeId.night);
    });

    test('fromJson 越界语速 clamp，非法类型回退默认', () {
      expect(
        ReaderSettings.fromJson(<String, dynamic>{
          'speechRate': 0.1,
        }).speechRate,
        ReaderSettings.minSpeechRate,
      );
      expect(
        ReaderSettings.fromJson(<String, dynamic>{
          'speechRate': 5,
        }).speechRate,
        ReaderSettings.maxSpeechRate,
      );
      expect(
        ReaderSettings.fromJson(<String, dynamic>{
          'speechRate': '1.5',
        }).speechRate,
        1.5,
      );
      for (final invalid in <Object?>['不是数字', '', true, null, <int>[]]) {
        expect(
          ReaderSettings.fromJson(<String, dynamic>{
            'speechRate': invalid,
          }).speechRate,
          ReaderSettings.defaultSpeechRate,
          reason: '非法语速 $invalid 应回退默认',
        );
      }
      expect(
        ReaderSettings.fromJson(<String, dynamic>{
          'speechRate': double.nan,
        }).speechRate,
        ReaderSettings.defaultSpeechRate,
      );
      expect(
        ReaderSettings.fromJson(<String, dynamic>{
          'speechRate': double.infinity,
        }).speechRate,
        ReaderSettings.defaultSpeechRate,
      );
      for (final invalid in <Object?>[
        'yes',
        '',
        0,
        1,
        null,
        <String, dynamic>{},
      ]) {
        final parsed = ReaderSettings.fromJson(<String, dynamic>{
          'castTint': invalid,
          'speechAutoNextChapter': invalid,
        });
        expect(
          parsed.castTint,
          isFalse,
          reason: '非法 castTint $invalid 应回退 false',
        );
        expect(
          parsed.speechAutoNextChapter,
          isTrue,
          reason: '非法 speechAutoNextChapter $invalid 应回退 true',
        );
      }
      final customFlags = ReaderSettings.fromJson(<String, dynamic>{
        'castTint': true,
        'speechAutoNextChapter': false,
      });
      expect(customFlags.castTint, isTrue);
      expect(customFlags.speechAutoNextChapter, isFalse);
      expect(
        ReaderSettings.fromJson(<String, dynamic>{
          'castTint': 'yes',
          'speechAutoNextChapter': 'no',
        }),
        ReaderSettings.defaults,
      );
    });

    test('相等性与哈希包含三个新字段', () {
      final base = defaults.copyWith(
        castTint: true,
        speechRate: 1.25,
        speechAutoNextChapter: false,
      );
      final same = defaults.copyWith(
        castTint: true,
        speechRate: 1.25,
        speechAutoNextChapter: false,
      );
      expect(base, same);
      expect(base.hashCode, same.hashCode);
      expect(base == defaults, isFalse);
      expect(defaults.copyWith(castTint: true) == defaults, isFalse);
      expect(defaults.copyWith(speechRate: 1.5) == defaults, isFalse);
      expect(
        defaults.copyWith(speechAutoNextChapter: false) == defaults,
        isFalse,
      );
    });
  });

  group('仅 WiFi 预加载 preloadWifiOnly 与可淘汰图片缓存上限 imageCacheMaxBytes', () {
    const defaults = ReaderSettings.defaults;

    test('默认值：仅 WiFi 预加载默认开启，图片缓存上限 512 MiB', () {
      expect(defaults.preloadWifiOnly, isTrue);
      expect(defaults.imageCacheMaxBytes, 536870912);
      expect(const ReaderSettings().preloadWifiOnly, isTrue);
      expect(const ReaderSettings().imageCacheMaxBytes, 536870912);
      expect(ReaderSettings.defaultPreloadWifiOnly, isTrue);
      expect(ReaderSettings.defaultImageCacheMaxBytes, 536870912);
      expect(ReaderSettings.minImageCacheMaxBytes, 64 * 1024 * 1024);
      expect(ReaderSettings.maxImageCacheMaxBytes, 4 * 1024 * 1024 * 1024);
    });

    test('copyWith 可设置且未指定时保持原值', () {
      final custom = defaults.copyWith(
        preloadWifiOnly: false,
        imageCacheMaxBytes: 2147483648,
      );
      expect(custom.preloadWifiOnly, isFalse);
      expect(custom.imageCacheMaxBytes, 2147483648);

      final styled = custom.copyWith(fontSize: 24);
      expect(styled.preloadWifiOnly, isFalse);
      expect(styled.imageCacheMaxBytes, 2147483648);
      expect(styled.fontSize, 24);
    });

    test('copyWith 越界值收敛到 64 MiB..4 GiB，档位值原样保留', () {
      expect(
        defaults.copyWith(imageCacheMaxBytes: 1).imageCacheMaxBytes,
        ReaderSettings.minImageCacheMaxBytes,
      );
      expect(
        defaults.copyWith(imageCacheMaxBytes: -1).imageCacheMaxBytes,
        ReaderSettings.minImageCacheMaxBytes,
      );
      expect(
        defaults.copyWith(imageCacheMaxBytes: 1 << 40).imageCacheMaxBytes,
        ReaderSettings.maxImageCacheMaxBytes,
      );
      // 设置页档位：128 MiB / 256 MiB / 512 MiB / 1 GiB / 2 GiB。
      for (final level in <int>[128, 256, 512, 1024, 2048]) {
        final bytes = level * 1024 * 1024;
        expect(
          defaults.copyWith(imageCacheMaxBytes: bytes).imageCacheMaxBytes,
          bytes,
          reason: '档位 $level MiB 应原样保留',
        );
      }
    });

    test('JSON 往返保留两个字段且键名为 camelCase', () {
      final custom = defaults.copyWith(
        preloadWifiOnly: false,
        imageCacheMaxBytes: 268435456,
      );
      final encoded = custom.toJson();
      expect(encoded['preloadWifiOnly'], isFalse);
      expect(encoded['imageCacheMaxBytes'], 268435456);
      final restored = ReaderSettings.fromJson(jsonDecode(jsonEncode(encoded)));
      expect(restored.preloadWifiOnly, isFalse);
      expect(restored.imageCacheMaxBytes, 268435456);
      expect(restored, custom);
      expect(restored.hashCode, custom.hashCode);
    });

    test('缺省与非法值回退默认', () {
      final empty = ReaderSettings.fromJson(<String, dynamic>{});
      expect(empty.preloadWifiOnly, ReaderSettings.defaultPreloadWifiOnly);
      expect(empty.imageCacheMaxBytes, ReaderSettings.defaultImageCacheMaxBytes);

      for (final invalid in <Object?>[
        null,
        '不是数字',
        double.nan,
        double.infinity,
        <String, dynamic>{},
      ]) {
        final parsed = ReaderSettings.fromJson(<String, dynamic>{
          'preloadWifiOnly': invalid,
          'imageCacheMaxBytes': invalid,
        });
        expect(
          parsed.preloadWifiOnly,
          ReaderSettings.defaultPreloadWifiOnly,
          reason: 'preloadWifiOnly 非法值 $invalid 应回退默认',
        );
        expect(
          parsed.imageCacheMaxBytes,
          ReaderSettings.defaultImageCacheMaxBytes,
          reason: 'imageCacheMaxBytes 非法值 $invalid 应回退默认',
        );
      }
      // 数值等非布尔类型同样回退默认（开关只接受 bool）。
      expect(
        ReaderSettings.fromJson(<String, dynamic>{
          'preloadWifiOnly': 1.5e300,
        }).preloadWifiOnly,
        ReaderSettings.defaultPreloadWifiOnly,
      );
    });

    test('越界值收敛到边界，数字字符串与小数按既有规则解析', () {
      expect(
        ReaderSettings.fromJson(<String, dynamic>{
          'imageCacheMaxBytes': -5,
        }).imageCacheMaxBytes,
        ReaderSettings.minImageCacheMaxBytes,
      );
      expect(
        ReaderSettings.fromJson(<String, dynamic>{
          'imageCacheMaxBytes': 1 << 40,
        }).imageCacheMaxBytes,
        ReaderSettings.maxImageCacheMaxBytes,
      );
      // 超大浮点数按既有 _jsonInt 规则取整后收敛到上限。
      expect(
        ReaderSettings.fromJson(<String, dynamic>{
          'imageCacheMaxBytes': 1.5e300,
        }).imageCacheMaxBytes,
        ReaderSettings.maxImageCacheMaxBytes,
      );
      expect(
        ReaderSettings.fromJson(<String, dynamic>{
          'imageCacheMaxBytes': '268435456',
          'preloadWifiOnly': false,
        }).imageCacheMaxBytes,
        268435456,
      );
      expect(
        ReaderSettings.fromJson(<String, dynamic>{
          'imageCacheMaxBytes': 536870912.0,
        }).imageCacheMaxBytes,
        536870912,
      );
    });

    test('相等性与哈希包含两个新字段', () {
      expect(defaults.copyWith(preloadWifiOnly: false) == defaults, isFalse);
      expect(
        defaults.copyWith(imageCacheMaxBytes: 268435456) == defaults,
        isFalse,
      );
      final sameA = defaults.copyWith(
        preloadWifiOnly: false,
        imageCacheMaxBytes: 1073741824,
      );
      final sameB = defaults.copyWith(
        preloadWifiOnly: false,
        imageCacheMaxBytes: 1073741824,
      );
      expect(sameA, sameB);
      expect(sameA.hashCode, sameB.hashCode);
    });
  });
}
