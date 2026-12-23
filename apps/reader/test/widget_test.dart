import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/legado_core.dart';
import 'package:legado_cross/features/reader/data/reader_controller.dart';
import 'package:legado_cross/features/reader/data/reader_storage.dart';
import 'package:legado_cross/features/reader/data/source_import_service.dart';
import 'package:legado_cross/features/reader/presentation/reader_shell.dart';

void main() {
  testWidgets('ReaderApp 启动后显示本地书架', (tester) async {
    final services = createDefaultAppServices();
    final controller = ReaderController(
      storage: InMemoryReaderStorage(),
      services: services,
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      ReaderApp(
        controller: controller,
        importService: SourceImportService(services),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('你的书架还是空的'), findsOneWidget);
    expect(find.text('加入演示书籍'), findsWidgets);
  });
}
