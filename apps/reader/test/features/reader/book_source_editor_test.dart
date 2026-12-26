import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/presentation/book_source_editor.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

class _ReadFailingRepository extends InMemoryBookSourceRepository {
  bool failReads = false;

  @override
  Future<List<BookSource>> getAll() async {
    if (failReads) throw StateError('fixture read failure');
    return super.getAll();
  }
}

Finder _field(String key) => find.byKey(ValueKey(key));

Future<void> _pumpEditor(
  WidgetTester tester,
  BookSourceRepository repository, {
  BookSource? source,
  Size size = const Size(1080, 800),
  ValueChanged<BookSource?>? onResult,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () async {
                final result = await BookSourceEditor.show(
                  context,
                  repository: repository,
                  source: source,
                );
                onResult?.call(result);
              },
              child: const Text('打开编辑器'),
            ),
          ),
        ),
      ),
    ),
  );
  await _tap(tester, '打开编辑器');
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _enter(WidgetTester tester, String key, String value) async {
  final field = _field(key);
  await tester.ensureVisible(field);
  await tester.enterText(field, value);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('新建先校验必填，六个 Tab 共用草稿，检查不写入', (tester) async {
    final repository = InMemoryBookSourceRepository();
    BookSource? result;
    await _pumpEditor(
      tester,
      repository,
      onResult: (source) => result = source,
    );
    expect(tester.widgetList<Tab>(find.byType(Tab)).map((tab) => tab.text), [
      '基本',
      '搜索',
      '发现',
      '详情',
      '目录',
      '正文',
    ]);
    expect(find.text('无法在离线预览中校验执行结果，规则将按文本保存'), findsOneWidget);

    await _tap(tester, '保存书源');
    expect(find.text('请检查标记的字段。'), findsOneWidget);
    expect(
      tester.widget<TextField>(_field('bookSourceUrl')).focusNode!.hasFocus,
      isTrue,
    );
    expect(await repository.getAll(), isEmpty);

    await _enter(tester, 'bookSourceUrl', 'HTTPS://EXAMPLE.TEST#fragment');
    await _enter(tester, 'bookSourceName', ' 测试书局 ');
    await _tap(tester, '搜索');
    await _enter(tester, 'searchUrl', '/search?q={{key}}');
    await _enter(tester, 'ruleSearch', '{"bookList":"class.book"}');
    await _tap(tester, '目录');
    await _enter(tester, 'ruleToc', '{"chapterList":"class.chapter"}');
    await _tap(tester, '基本');
    expect(
      tester.widget<TextField>(_field('bookSourceName')).controller!.text,
      ' 测试书局 ',
    );

    await _tap(tester, '检查规则');
    expect(find.text('格式与结构已检查'), findsOneWidget);
    expect(await repository.getAll(), isEmpty);
    await _tap(tester, '保存书源');
    expect(find.byType(BookSourceEditor), findsNothing);
    final saved = (await repository.getAll()).single;
    expect(result?.bookSourceUrl, 'https://example.test/');
    expect(saved.bookSourceName, '测试书局');
    expect(saved.ruleSearch.bookList, 'class.book');
    expect(saved.ruleToc.chapterList, 'class.chapter');
  });

  testWidgets('检查定位其他 Tab 的无效规则并保留草稿和焦点', (tester) async {
    final repository = InMemoryBookSourceRepository();
    await _pumpEditor(tester, repository);
    await _enter(tester, 'bookSourceUrl', 'https://example.test/source');
    await _enter(tester, 'bookSourceName', '测试书局');
    await _tap(tester, '正文');
    await _enter(tester, 'ruleContent', '[1]');
    await _tap(tester, '基本');

    await _tap(tester, '检查规则');
    expect(find.text('请输入有效的 JSON 对象。'), findsOneWidget);
    final field = tester.widget<TextField>(_field('ruleContent'));
    expect(field.focusNode!.hasFocus, isTrue);
    expect(field.controller!.text, '[1]');

    await _enter(tester, 'ruleContent', '{"content":123}');
    await _tap(tester, '检查规则');
    expect(find.textContaining('字段类型错误'), findsOneWidget);
    expect(await repository.getAll(), isEmpty);
  });

  testWidgets('检查提示当前不支持动态模板，保存后保留原配置与发现开关', (tester) async {
    const source = BookSource(
      bookSourceUrl: 'https://example.test/dynamic',
      bookSourceName: '动态书源',
      searchUrl: '/search?q={{java.privateSearch()}}',
      ruleSearch: BookListRule(bookList: 'rows'),
      exploreUrl: '推荐::/browse',
      enabledExplore: true,
    );
    final repository = InMemoryBookSourceRepository(initialSources: [source]);
    await _pumpEditor(tester, repository, source: source);
    await _tap(tester, '检查规则');
    expect(find.text('格式与结构已检查'), findsOneWidget);
    expect(find.textContaining('不支持'), findsOneWidget);
    expect(find.textContaining('privateSearch'), findsNothing);
    await _tap(tester, '保存书源');
    final saved = (await repository.getAll()).single;
    expect(saved.searchUrl, source.searchUrl);
    expect(saved.enabled, isTrue);
    expect(saved.enabledExplore, isTrue);
  });

  testWidgets('非字段校验错误写入提示，避免无标记可查', (tester) async {
    final source = BookSource.fromJson({
      'bookSourceUrl': 'https://example.test/source',
      'bookSourceName': '测试书局',
      'respondTime': -1,
    });
    final repository = InMemoryBookSourceRepository(initialSources: [source]);
    await _pumpEditor(tester, repository, source: source);
    await _tap(tester, '保存书源');
    expect(find.text('请检查标记的字段。'), findsNothing);
    expect(find.textContaining('不能为负数'), findsOneWidget);
    expect(find.byType(BookSourceEditor), findsOneWidget);
  });

  testWidgets('保存时读取书源列表失败提示读取失败，不误报保存失败', (tester) async {
    final repository = _ReadFailingRepository()..failReads = true;
    await _pumpEditor(tester, repository);
    await _enter(tester, 'bookSourceUrl', 'https://example.test/source');
    await _enter(tester, 'bookSourceName', '测试书局');
    await _tap(tester, '保存书源');
    expect(find.text('无法读取书源列表，请重试。'), findsOneWidget);
    expect(find.text('保存书源失败，请重试。'), findsNothing);
    expect(find.byType(BookSourceEditor), findsOneWidget);
  });

  testWidgets('同名同址新建提示从列表编辑，同址异名独立新建，修改保留旧键及未知规则字段', (tester) async {
    final original = BookSource.fromJson({
      'bookSourceUrl': 'https://example.test',
      'bookSourceName': '旧书局',
      'bookSourceType': 2,
      'enabled': false,
      'enabledExplore': true,
      'customOrder': -3,
      'ruleContent': {
        'content': '@js: result',
        'custom': [1, 2],
      },
      'board': '榜单',
      'futureSetting': {'keep': true},
    });
    final repository = InMemoryBookSourceRepository(initialSources: [original]);
    await _pumpEditor(tester, repository);
    await _enter(tester, 'bookSourceUrl', 'https://example.test/#new');
    await _enter(tester, 'bookSourceName', '旧书局');
    await _tap(tester, '保存书源');
    expect(find.text('已有同名同地址的书源，请从列表编辑。'), findsOneWidget);
    expect((await repository.getAll()).single.bookSourceName, '旧书局');

    await _enter(tester, 'bookSourceName', '同址新书局');
    await _tap(tester, '保存书源');
    expect(find.byType(BookSourceEditor), findsNothing);
    final two = await repository.getAll();
    expect(two, hasLength(2));
    final created = two.firstWhere((item) => item.bookSourceName == '同址新书局');
    expect(created.bookSourceUrl, 'https://example.test/');
    expect(created.sourceKey, isNot(original.sourceKey));
    expect(
      two.firstWhere((item) => item.bookSourceName == '旧书局').sourceKey,
      original.sourceKey,
    );

    await _pumpEditor(tester, repository, source: original);
    expect(tester.widget<TextField>(_field('bookSourceUrl')).readOnly, isTrue);
    await _enter(tester, 'bookSourceName', '新版书局');
    await _tap(tester, '保存书源');
    final saved = await repository.getByUrl(original.sourceKey);
    expect(saved, isNotNull);
    expect(saved!.sourceKey, original.sourceKey);
    expect(saved.bookSourceUrl, original.bookSourceUrl);
    expect(saved.bookSourceName, '新版书局');
    expect(saved.bookSourceType, 2);
    expect(saved.enabled, isFalse);
    expect(saved.enabledExplore, isTrue);
    expect(saved.customOrder, -3);
    expect(saved.ruleContent.content, '@js: result');
    expect(saved.ruleContent.extra['custom'], [1, 2]);
    expect(saved.extra['board'], '榜单');
    expect(saved.extra['futureSetting'], {'keep': true});
    expect(await repository.getByUrl(created.sourceKey), isNotNull);
  });

  testWidgets('编辑改名撞另一同址书源时提示且不写入', (tester) async {
    final original = BookSource.fromJson({
      'bookSourceUrl': 'https://example.test/source',
      'bookSourceName': '旧书局',
    });
    final variant = original.copyWith(
      bookSourceName: '同址新书局',
      sourceKey: BookSource.allocateSourceKey(original.bookSourceUrl, '同址新书局', {
        original.sourceKey,
      }),
    );
    final repository = InMemoryBookSourceRepository(
      initialSources: [original, variant],
    );
    await _pumpEditor(tester, repository, source: original);
    await _enter(tester, 'bookSourceName', '同址新书局');
    await _tap(tester, '保存书源');
    expect(find.text('已有同名同地址的书源，请从列表编辑。'), findsOneWidget);
    expect((await repository.getAll()), hasLength(2));
    expect(
      (await repository.getByUrl(original.sourceKey))!.bookSourceName,
      '旧书局',
    );
  });

  testWidgets('手机底部抽屉在键盘遮挡时可滚动，跨断点保留当前草稿', (tester) async {
    final repository = InMemoryBookSourceRepository();
    await _pumpEditor(tester, repository, size: const Size(320, 640));
    final dialog = find.byType(Dialog);
    expect(tester.widget<Dialog>(dialog).alignment, Alignment.bottomCenter);
    final save = find.widgetWithText(FilledButton, '保存书源');
    final size = tester.getSize(save);
    expect(size.width, greaterThanOrEqualTo(44));
    expect(size.height, greaterThanOrEqualTo(44));
    await _tap(tester, '搜索');
    await _enter(tester, 'searchUrl', '/pending');

    tester.view.viewInsets = const FakeViewPadding(bottom: 455);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(_field('searchUrl')).focusNode!.hasFocus,
      isTrue,
    );
    await tester.ensureVisible(save);
    await tester.pump();
    expect(tester.getBottomRight(save).dy, lessThanOrEqualTo(185));
    expect(tester.takeException(), isNull);

    tester.view.viewInsets = const FakeViewPadding();
    tester.view.physicalSize = const Size(600, 550);
    await tester.pumpAndSettle();
    expect(tester.widget<Dialog>(dialog).alignment, Alignment.center);
    tester.view.physicalSize = const Size(1280, 840);
    await tester.pumpAndSettle();
    expect(tester.widget<Dialog>(dialog).alignment, Alignment.center);
    expect(
      tester.widget<TextField>(_field('searchUrl')).controller!.text,
      '/pending',
    );
    expect(tester.takeException(), isNull);
  });
}
