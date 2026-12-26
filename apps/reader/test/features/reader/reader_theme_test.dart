import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_settings.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

Future<void> _pumpHost(WidgetTester tester, Widget child) => tester.pumpWidget(
  MaterialApp(
    theme: buildModuTheme(),
    darkTheme: buildModuTheme(brightness: Brightness.dark),
    home: Scaffold(body: child),
  ),
);

void main() {
  testWidgets('应用随系统亮暗切换使用对应的语义色', (tester) async {
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await _pumpHost(tester, const Text('主题取样'));

    for (final brightness in [Brightness.light, Brightness.dark]) {
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      await tester.pumpAndSettle();
      final context = tester.element(find.text('主题取样'));
      final theme = Theme.of(context);
      final palette = ModuPalette.of(context);

      expect(theme.brightness, brightness);
      expect(
        [
          palette.paper,
          palette.surface,
          palette.sidebar,
          palette.soft,
          palette.ink,
          palette.text,
          palette.muted,
          palette.line,
          palette.accent,
          palette.accentSoft,
          palette.greenSoft,
          palette.green,
          palette.onGreen,
          palette.hero,
          palette.errorInk,
        ],
        brightness == Brightness.light
            ? const [
                Color(0xFFF8F7F3),
                Color(0xFFFFFEFA),
                Color(0xFFEFEEE8),
                Color(0xFFEEEEE7),
                Color(0xFF263E35),
                Color(0xFF29382F),
                Color(0xFF7A8279),
                Color(0xFFE4E5DC),
                Color(0xFFB47D4F),
                Color(0xFFF0E5D6),
                Color(0xFFE4ECE4),
                Color(0xFF2A5142),
                Color(0xFFFBFAF2),
                Color(0xFFE4EEE9),
                Color(0xFF963F31),
              ]
            : const [
                Color(0xFF13201B),
                Color(0xFF1B2B23),
                Color(0xFF101B16),
                Color(0xFF22342A),
                Color(0xFFE0E8DA),
                Color(0xFFD6DFD1),
                Color(0xFF96A492),
                Color(0xFF304034),
                Color(0xFFD6A475),
                Color(0xFF3D3425),
                Color(0xFF2C4335),
                Color(0xFFABC7AB),
                Color(0xFF14281B),
                Color(0xFF233D34),
                Color(0xFFF0A395),
              ],
      );
      expect(theme.scaffoldBackgroundColor, palette.paper);
      expect(theme.colorScheme.surface, palette.surface);
      expect(theme.colorScheme.primary, palette.green);
      expect(theme.colorScheme.onPrimary, palette.onGreen);
      expect(theme.colorScheme.error, palette.errorInk);
      expect(theme.dividerTheme.color, palette.line);
      expect(theme.focusColor, palette.accent);
      expect(
        theme.outlinedButtonTheme.style?.minimumSize?.resolve({}),
        const Size(44, 44),
      );
    }
  });

  testWidgets('界面、标题和数字使用交接稿的系统字体回退顺序', (tester) async {
    await _pumpHost(tester, const Text('字体取样'));
    final theme = Theme.of(tester.element(find.text('字体取样')));
    final sans = theme.textTheme.bodyMedium!;
    final serif = theme.textTheme.titleMedium!;

    expect(sans.fontFamily, 'PingFang SC');
    expect(sans.fontFamilyFallback, const [
      'PingFang SC',
      'Microsoft YaHei UI',
      'Microsoft YaHei',
      'Noto Sans SC',
      'sans-serif',
    ]);
    expect(sans.fontSize, 14);
    expect(sans.height, 1.6);
    expect(serif.fontFamily, 'Noto Serif SC');
    expect(serif.fontFamilyFallback, const [
      'Noto Serif SC',
      'Source Han Serif SC',
      'Songti SC',
      'STSong',
      'SimSun',
      'Serif',
    ]);
    expect(kModuNumberFallback, const ['Georgia', 'Serif']);
    expect(
      theme.filledButtonTheme.style?.textStyle?.resolve({})?.fontFamilyFallback,
      serif.fontFamilyFallback,
    );
  });

  test('四种纸色及旧阅读主题标识的对应', () {
    expect(
      ReaderPaper.values.map(
        (paper) => (paper.label, paper.background, paper.ink, paper.muted),
      ),
      const [
        ('纸白', Color(0xFFF8F5EC), Color(0xFF394238), Color(0xFF8B8C7E)),
        ('柔沙', Color(0xFFEFE5CF), Color(0xFF514A39), Color(0xFF94866D)),
        ('青瓷', Color(0xFFE8EEE5), Color(0xFF374E3D), Color(0xFF81917B)),
        ('夜读', Color(0xFF16251F), Color(0xFFC5D2C0), Color(0xFF7F927D)),
      ],
    );
    expect(ReaderPaper.night.brightness, Brightness.dark);
    expect(
      ReaderThemeId.values.map(ReaderPaper.fromThemeId),
      ReaderPaper.values,
    );
    const settings = ReaderSettings(themeId: ReaderThemeId.green);
    expect(readerBodyTextStyle(settings).color, settings.palette.text);
  });

  testWidgets('应用亮暗主题各可选择任意纸色并保留各自选择', (tester) async {
    final preferences = ValueNotifier(const ReaderPaperPreferences());
    addTearDown(preferences.dispose);
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    const paperKey = Key('reader-paper');
    const settings = kModuReaderDefaults;
    await _pumpHost(
      tester,
      ValueListenableBuilder<ReaderPaperPreferences>(
        valueListenable: preferences,
        builder: (context, choices, _) {
          final paper = choices.forBrightness(Theme.of(context).brightness);
          return ColoredBox(
            key: paperKey,
            color: paper.background,
            child: Text(
              '阅读正文',
              style: readerBodyTextStyle(settings, paper: paper),
            ),
          );
        },
      ),
    );

    Color paperColor() => tester.widget<ColoredBox>(find.byKey(paperKey)).color;
    expect(paperColor(), ReaderPaper.white.background);
    expect(preferences.value.dark, ReaderPaper.night);

    for (final brightness in [Brightness.light, Brightness.dark]) {
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      await tester.pumpAndSettle();
      final other = brightness == Brightness.light
          ? Brightness.dark
          : Brightness.light;
      final saved = preferences.value.forBrightness(other);
      final papers = brightness == Brightness.light
          ? ReaderPaper.values
          : ReaderPaper.values.reversed;

      for (final paper in papers) {
        preferences.value = preferences.value.withPaper(brightness, paper);
        await tester.pump();
        final body = tester.widget<Text>(find.text('阅读正文')).style!;
        expect(body.fontSize, 20);
        expect(body.height, 1.95);
        expect(body.color, paper.ink);
        expect(body.fontFamily, kReaderSerifFallback.first);
        expect(body.fontFamilyFallback, kReaderSerifFallback);
        expect(readerPageTitleStyle(settings, paper: paper).color, paper.ink);
        expect(paperColor(), paper.background);
        expect(preferences.value.forBrightness(other), saved);
      }
    }

    expect(paperColor(), ReaderPaper.white.background);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(paperColor(), ReaderPaper.night.background);
  });
}
