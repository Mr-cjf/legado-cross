import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_models.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/presentation/reader_page.dart';
import 'package:legado_cross/features/reader/presentation/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/parser/parser_test_support.dart';

void main() {
  for (final complete in [false, true]) {
    testWidgets(
      complete ? '完整目录继续使用越界回落并保存进度' : '后续目录页为空时保留进度，显式选章仍能保存',
      (tester) async {
        const sourceUrl = 'https://progress.test';
        const tocUrl = '$sourceUrl/toc';
        const nextUrl = '$tocUrl/2';
        const firstUrl = '$sourceUrl/chapter/1';
        const firstTitle = '第一章 试验章节';
        const firstBody = '这是用来验证阅读进度的合成正文。';
        final source = BookSource.fromJson({
          'bookSourceUrl': sourceUrl,
          'bookSourceName': '合成书源',
          'ruleToc': {
            'chapterList': '.entry',
            'chapterName': 'a@text',
            'chapterUrl': 'a@href',
            'nextTocUrl': '.more@href',
          },
          'ruleContent': {'content': 'article@text'},
        });
        final http = FakeSourceHttpClient({
          tocUrl: '<div class="entry"><a href="$firstUrl">$firstTitle</a></div>'
              '${complete ? '' : '<a class="more" href="$nextUrl">下一页</a>'}',
          nextUrl: '<main>没有章节</main>',
          firstUrl: '<article>$firstBody</article>',
        });
        final services = createDefaultAppServices(
          initialSources: [source],
          innerHttpClient: http,
        );
        addTearDown(services.close);
        final storage = InMemoryReaderStorage();
        final controller = ReaderController(storage: storage, services: services);
        addTearDown(controller.dispose);
        await controller.load();
        final now = DateTime(2026);
        final book = BookshelfBook(
          id: BookshelfBook.networkId(sourceUrl, tocUrl),
          title: '合成书籍',
          author: '测试作者',
          origin: BookOrigin.network,
          sourceUrl: sourceUrl,
          bookUrl: tocUrl,
          addedAt: now,
        );
        await controller.commitAddToShelf(book: book);
        await controller.saveProgress(
          ReadingProgress(
            bookId: book.id,
            chapterIndex: 17,
            charOffset: 8,
            chapterLength: 90,
            chapterCount: 20,
            updatedAt: now,
          ),
          immediate: true,
        );
        final saved = storage.snapshot[ReaderController.progressKey];
        expect(saved, isNotNull);

        await tester.pumpWidget(MaterialApp(
          theme: buildModuTheme(),
          home: ReaderPage(book: book, controller: controller),
        ));
        await tester.pumpAndSettle();

        if (!complete) {
          expect(http.requests.map((request) => request.url), contains(nextUrl));
          expect(controller.progressFor(book)?.chapterIndex, 17);
          expect(storage.snapshot[ReaderController.progressKey], saved);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
          expect(storage.snapshot[ReaderController.progressKey], saved);

          await tester.pumpWidget(MaterialApp(
            theme: buildModuTheme(),
            home: ReaderPage(book: book, controller: controller),
          ));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('目录'));
          await tester.pumpAndSettle();
          await tester.tap(find.text(firstTitle).last);
          await tester.pumpAndSettle();
        }

        expect(find.textContaining(firstBody), findsOneWidget);
        expect(controller.progressFor(book)?.chapterIndex, 0);
        final reopened = ReaderController(storage: storage);
        addTearDown(reopened.dispose);
        await reopened.load();
        expect(reopened.progressFor(book)?.chapterIndex, 0);
      },
    );
  }
}
