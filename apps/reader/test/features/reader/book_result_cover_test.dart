import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/parser/parse_models.dart';
import 'package:legado_cross/features/reader/presentation/book_cover.dart';
import 'package:legado_cross/features/reader/presentation/book_result_row.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/modu_fixtures.dart';

/// 测试期间所有 NetworkImage 尝试发出的请求地址。
///
/// NetworkImage 首次加载时会缓存一个 HttpClient 实例，后续测试沿用该实例，
/// 因此各测试的 [HttpOverrides] 都写入这同一个列表。列表为空即 0 次加载。
final List<Uri> _requestedUrls = <Uri>[];

class _RecordingHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _RecordingHttpClient();
}

class _RecordingHttpClient implements HttpClient {
  @override
  bool autoUncompress = true;

  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    _requestedUrls.add(url);
    return Future<HttpClientRequest>.error(HttpException('离线测试禁止真实网络请求：$url'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('离线测试 HttpClient 不支持 ${invocation.memberName}');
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

SearchBook _bookWithCover(String coverUrl) => SearchBook(
  name: '雾港来信',
  author: '林舟',
  bookUrl: 'https://books.example/book/letters',
  intro: '旧港口寄来一封迟到的信。',
  kind: '散文',
  origin: 'https://books.example',
  originName: '琅灯书房',
  coverUrl: coverUrl,
);

Future<void> _pumpRow(
  WidgetTester tester,
  SearchBook book, {
  ImageProvider<Object>? coverImage,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildModuTheme(),
      home: Scaffold(
        body: SingleChildScrollView(
          child: BookResultRow(book: book, coverImage: coverImage),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    _requestedUrls.clear();
    final previous = HttpOverrides.current;
    HttpOverrides.global = _RecordingHttpOverrides();
    addTearDown(() => HttpOverrides.global = previous);
  });

  group('保留域 .invalid 封面', () {
    const reservedUrls = <String>[
      'https://liubai.invalid/cover.jpg',
      'https://search-only.invalid/',
      'https://a.b.invalid/x.png',
      'https://invalid/cover.jpg',
      'http://LIUBAI.INVALID:8080/cover.jpg',
      'https://Liubai.Invalid./cover.jpg',
      'https://liubai.invalid.:8443/cover.jpg?x=1#f',
      '  https://liubai.invalid  ',
    ];

    for (final url in reservedUrls) {
      testWidgets('不发起请求并回退排版封面：$url', (tester) async {
        await _pumpRow(tester, _bookWithCover(url));

        expect(find.byType(Image), findsNothing);
        expect(find.byType(BookCover), findsOneWidget);
        expect(_requestedUrls, isEmpty);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('详情布局同样回退排版封面且不请求网络', (tester) async {
      await _pumpRow(
        tester,
        _bookWithCover('https://liubai.invalid/detail-cover.jpg'),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildModuTheme(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: BookResultRow(
                book: _bookWithCover('https://liubai.invalid/detail-cover.jpg'),
                layout: BookResultLayout.detail,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(Image), findsNothing);
      expect(find.byType(BookCover), findsOneWidget);
      expect(_requestedUrls, isEmpty);
      expect(tester.takeException(), isNull);
    });
  });

  group('相似正常地址不扩大限制', () {
    const normalUrls = <String>[
      'https://www.tuku.cc/cover/01.jpg',
      'https://invalid.com/cover.jpg',
      'https://example.invalid.com/cover.jpg',
      'https://notinvalid.com/cover.jpg',
      'https://liubai.invalid.example.com/cover.jpg',
      'https://invalid-example.com/cover.jpg',
    ];

    for (final url in normalUrls) {
      testWidgets('保持网络封面加载：$url', (tester) async {
        await _pumpRow(tester, _bookWithCover(url));

        final imageFinder = find.byType(Image);
        expect(imageFinder, findsOneWidget);
        final image = tester.widget<Image>(imageFinder);
        expect(image.image, isA<NetworkImage>());
        expect((image.image as NetworkImage).url, Uri.parse(url).toString());
        expect(_requestedUrls, [Uri.parse(url)]);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('相对路径封面不拼 HTTP', () {
    const relativeUrls = <String>[
      'art/03.svg',
      '/art/04.svg',
      './art/05.svg',
      'cover.png',
      '//liubai.invalid/cover.jpg',
      '',
    ];

    for (final url in relativeUrls) {
      testWidgets('直接回退排版封面且 0 请求：${url.isEmpty ? '空字符串' : url}', (
        tester,
      ) async {
        await _pumpRow(tester, _bookWithCover(url));

        expect(find.byType(Image), findsNothing);
        expect(find.byType(BookCover), findsOneWidget);
        expect(_requestedUrls, isEmpty);
        expect(
          _requestedUrls.where(
            (uri) => uri.scheme == 'http' || uri.scheme == 'https',
          ),
          isEmpty,
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('04 回放夹具的封面相对路径不发出任何请求', (tester) async {
      final file = moduFixtureFile('04-tuku-comic.json');
      final fixture =
          jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final sample = fixture['offlineSample'] as Map<String, dynamic>;
      final books = sample['books'] as List<dynamic>;
      final entry = books.first as Map<String, dynamic>;
      final coverUrl = entry['coverUrl'] as String;

      expect(coverUrl, isNot(startsWith('http')));
      expect(coverUrl, isNot(startsWith('//')));
      expect(Uri.tryParse(coverUrl)!.hasScheme, isFalse);

      await _pumpRow(tester, _bookWithCover(coverUrl));

      expect(find.byType(Image), findsNothing);
      expect(find.byType(BookCover), findsOneWidget);
      expect(_requestedUrls, isEmpty);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('注入封面优先于 .invalid 地址，破图后仍回退排版封面', (tester) async {
    final provider = _PendingCover();
    await _pumpRow(
      tester,
      _bookWithCover('https://liubai.invalid/cover.jpg'),
      coverImage: provider,
    );

    final image = tester.widget<Image>(find.byType(Image));
    expect(image.image, same(provider));
    expect(_requestedUrls, isEmpty);

    provider.result.completeError(StateError('测试封面加载失败'));
    await tester.pumpAndSettle();
    expect(find.byType(BookCover), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
