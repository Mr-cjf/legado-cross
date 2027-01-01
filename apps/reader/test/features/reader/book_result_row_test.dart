import 'dart:async';

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/parser/parse_models.dart';
import 'package:legado_cross/features/reader/presentation/book_cover.dart';
import 'package:legado_cross/features/reader/presentation/book_result_row.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

const _book = SearchBook(
  name: '雾港来信',
  author: '林舟',
  bookUrl: 'https://books.example/book/letters',
  intro: '旧港口寄来一封迟到的信。',
  kind: '散文',
  origin: 'https://books.example',
  originName: '琅灯书房',
);

Future<void> _pumpHost(
  WidgetTester tester,
  Widget child, {
  double viewportWidth = 390,
}) async {
  tester.view.physicalSize = Size(viewportWidth, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

class _PendingCover extends ImageProvider<_PendingCover> {
  final result = Completer<ImageInfo>();

  @override
  Future<_PendingCover> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _PendingCover key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(key.result.future);
}

void _expectCover(double width, WidgetTester tester) {
  final cover = find.byType(BookCover);
  expect(cover, findsOneWidget);
  final size = tester.getSize(cover);
  expect(size.width, width);
  expect(size.height, closeTo(width * 430 / 300, 0.001));
}

void main() {
  testWidgets('发现书单显示来源、排名和书架状态，缺图复用 BookCover', (tester) async {
    await _pumpHost(
      tester,
      const BookResultRow(book: _book, rank: 2, inShelf: true),
    );

    _expectCover(61, tester);
    final cover = tester.widget<BookCover>(find.byType(BookCover));
    expect(cover.title, _book.name);
    expect(cover.subtitle, _book.author);
    expect(
      tester.widget<Text>(find.text('02')).style!.color,
      ModuPalette.light.muted,
    );
    expect(find.text('作者：林舟'), findsOneWidget);
    expect(find.text('琅灯书房'), findsOneWidget);
    expect(find.text('已在书架'), findsOneWidget);
  });

  for (final layout in [BookResultLayout.discovery, BookResultLayout.search]) {
    testWidgets('${layout.name} 显示去除首尾空白的字数，读屏包含字数并保留两行简介', (tester) async {
      final semantics = tester.ensureSemantics();
      const book = SearchBook(
        name: '雾港来信',
        author: '林舟',
        bookUrl: '',
        kind: '散文',
        intro: '旧港口寄来一封迟到的信。',
        wordCount: ' 548.8万字 ',
      );
      await _pumpHost(
        tester,
        BookResultRow(book: book, layout: layout, onOpen: () {}),
      );

      expect(find.text('548.8万字'), findsOneWidget);
      expect(find.semantics.byLabel(RegExp(r'字数，548\.8万字')), findsOne);
      final intro = tester.widget<Text>(find.textContaining(book.intro));
      expect(intro.maxLines, 2);
      expect(intro.overflow, TextOverflow.ellipsis);
      semantics.dispose();
    });

    testWidgets('${layout.name} 空字数和纯空白均不占用标签行', (tester) async {
      for (final value in ['', ' \t ']) {
        await _pumpHost(
          tester,
          BookResultRow(
            layout: layout,
            book: SearchBook(
              name: '雾港来信',
              author: '',
              bookUrl: '',
              wordCount: value,
            ),
          ),
        );
        expect(find.byType(Wrap), findsNothing);
        expect(find.textContaining('暂无简介'), findsOneWidget);
      }
    });
  }

  testWidgets('没有作者时字数可单独显示，窄屏大字号下长标签不溢出', (tester) async {
    const book = SearchBook(
      name: '雾港来信',
      author: '',
      bookUrl: '',
      wordCount: '总字数约为 5,488,000 字（含番外）',
    );
    await _pumpHost(
      tester,
      const MediaQuery(
        data: MediaQueryData(
          size: Size(280, 844),
          textScaler: TextScaler.linear(2),
        ),
        child: BookResultRow(book: book, rank: 1),
      ),
      viewportWidth: 280,
    );

    final label = tester.widget<Text>(find.text(book.wordCount));
    expect(label.maxLines, 1);
    expect(label.overflow, TextOverflow.ellipsis);
    expect(tester.takeException(), isNull);
  });

  testWidgets('发现和搜索结果按工作区宽度选择封面规格', (tester) async {
    await _pumpHost(
      tester,
      const Column(
        children: [
          SizedBox(
            width: 400,
            child: BookResultRow(book: _book, workspaceWidth: 760, rank: 4),
          ),
          SizedBox(
            width: 400,
            child: BookResultRow(book: _book, workspaceWidth: 990),
          ),
          SizedBox(
            width: 400,
            child: BookResultRow(book: _book, workspaceWidth: 991),
          ),
          SizedBox(
            width: 400,
            child: BookResultRow(
              book: _book,
              layout: BookResultLayout.search,
              workspaceWidth: 990,
            ),
          ),
          SizedBox(
            width: 400,
            child: BookResultRow(
              book: _book,
              layout: BookResultLayout.search,
              workspaceWidth: 991,
            ),
          ),
        ],
      ),
      viewportWidth: 1224,
    );

    final covers = tester.widgetList<BookCover>(find.byType(BookCover));
    expect(covers.map((cover) => cover.width), [84, 69, 84, 69, 84]);
    expect(
      tester.widget<Text>(find.text('04')).style!.color,
      ModuPalette.light.accent,
    );
  });

  testWidgets('搜索展示去重后的计数，主按钮和链接打开同一条结果', (tester) async {
    final semantics = tester.ensureSemantics();
    final rowFocus = FocusNode();
    final linkFocus = FocusNode();
    addTearDown(rowFocus.dispose);
    addTearDown(linkFocus.dispose);
    var opened = 0;
    await _pumpHost(
      tester,
      BookResultRow(
        book: _book,
        layout: BookResultLayout.search,
        sourceCount: 3,
        openFocusNode: rowFocus,
        linkFocusNode: linkFocus,
        onOpen: () => opened += 1,
      ),
    );

    expect(find.text('3 个来源'), findsOneWidget);
    expect(find.text('琅灯书房'), findsNothing);
    expect(find.semantics.byLabel(RegExp(_book.name)), findsOne);
    final linkLabel = '详情链接 · ${_book.bookUrl}';
    expect(find.semantics.byLabel(linkLabel), findsOne);
    expect(
      find.semantics.byPredicate((node) => node.flagsCollection.isLink),
      findsOne,
    );

    final row = find.byWidgetPredicate(
      (widget) => widget is ModuAction && widget.focusNode == rowFocus,
    );
    final link = find.byWidgetPredicate(
      (widget) => widget is ModuAction && widget.focusNode == linkFocus,
    );
    for (final action in [row, link]) {
      final target = tester.getSize(action);
      expect(target.width, greaterThanOrEqualTo(44));
      expect(target.height, greaterThanOrEqualTo(44));
    }

    rowFocus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(opened, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(linkFocus.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(opened, 2);

    final edge = tester.getRect(link).topLeft + const Offset(1, 1);
    expect(tester.getRect(find.text(linkLabel)).contains(edge), isFalse);
    await tester.tapAt(edge);
    expect(opened, 3);
    semantics.dispose();
  });

  testWidgets('已知单个搜索来源时显示单源计数', (tester) async {
    await _pumpHost(
      tester,
      const BookResultRow(book: _book, layout: BookResultLayout.search),
    );
    expect(find.text('1 个来源'), findsOneWidget);
  });

  testWidgets('详情使用静态书目头部，非法封面地址走本地回退', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pumpHost(
      tester,
      const BookResultRow(
        book: SearchBook(
          name: '花影小记',
          author: '林舟',
          bookUrl: 'https://books.example/book/garden',
          kind: '散文',
          coverUrl: 'invalid-cover',
          wordCount: '548.8万字',
        ),
        layout: BookResultLayout.detail,
        statusLabel: '连载中',
        inShelf: true,
      ),
    );

    _expectCover(96, tester);
    expect(find.text('散文'), findsOneWidget);
    expect(find.text('连载中'), findsOneWidget);
    expect(find.text('548.8万字'), findsNothing);
    expect(find.text('已在书架'), findsOneWidget);
    expect(find.byType(ModuAction), findsNothing);
    expect(find.byType(Image), findsNothing);
    expect(find.semantics.byLabel(RegExp('花影小记')), findsOne);
    semantics.dispose();
  });

  testWidgets('封面等待加载和加载失败均保留同尺寸 BookCover', (tester) async {
    final provider = _PendingCover();
    await _pumpHost(tester, BookResultRow(book: _book, coverImage: provider));

    expect(tester.widget<Image>(find.byType(Image)).image, same(provider));
    _expectCover(70, tester);

    provider.result.completeError(StateError('测试封面加载失败'));
    await tester.pumpAndSettle();
    _expectCover(70, tester);
    expect(tester.takeException(), isNull);
  });
}
