import 'dart:ui' show ImageByteFormat;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/presentation/offline_comic_illustration.dart';

const _illustrationBoundary = ValueKey('illustration-boundary');

Widget _host(int index, Size size) => Directionality(
  textDirection: TextDirection.ltr,
  child: Center(
    child: SizedBox.fromSize(
      size: size,
      child: RepaintBoundary(
        key: _illustrationBoundary,
        child: OfflineComicIllustration(index: index),
      ),
    ),
  ),
);

void main() {
  testWidgets('fits a 300:430 plate inside differently sized placeholders', (
    tester,
  ) async {
    for (final (placeholderSize, plateSize) in [
      (const Size(150, 215), const Size(150, 215)),
      (const Size(320, 215), const Size(150, 215)),
      (const Size(150, 280), const Size(150, 215)),
    ]) {
      await tester.pumpWidget(_host(3, placeholderSize));
      final placeholder = tester.getRect(find.byKey(_illustrationBoundary));
      final plate = tester.getRect(find.byType(CustomPaint));

      expect(placeholder.size, placeholderSize);
      expect(plate.size, plateSize);
      expect(plate.center, placeholder.center);
    }
  });

  testWidgets('renders and identifies each numbered offline illustration', (
    tester,
  ) async {
    final scenes = <String>{};

    for (var index = 3; index <= 11; index++) {
      final number = index.toString().padLeft(2, '0');
      final label = '离线示意图，序号 $number';
      await tester.pumpWidget(_host(index, const Size(300, 430)));

      expect(find.text('离线示意图'), findsOneWidget);
      expect(find.text(number), findsOneWidget);
      final image = find.bySemanticsLabel(label);
      expect(image, findsOneWidget);
      expect(
        tester.getSemantics(image),
        matchesSemantics(label: label, isImage: true),
      );

      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(_illustrationBoundary),
      );
      final samples = await tester.runAsync(() => _artworkSamples(boundary));
      expect(samples, isNotNull);
      expect(samples!.toSet().length, greaterThan(20));
      expect(scenes.add(samples.join(',')), isTrue, reason: '回放图 $number');
      expect(tester.takeException(), isNull);
    }
  });

  test('rejects indices outside the offline artwork range', () {
    for (final index in [2, 12, 99]) {
      expect(
        () => OfflineComicIllustration(index: index),
        throwsAssertionError,
      );
    }
  });
}

Future<List<int>> _artworkSamples(RenderRepaintBoundary boundary) async {
  final image = boundary.toImageSync();
  try {
    final pixels = (await image.toByteData(format: ImageByteFormat.rawRgba))!;
    // Sample within the scene so a changing caption cannot hide a stale painter.
    return [
      for (var y = 30; y <= 365; y += 22)
        for (var x = 30; x <= 270; x += 22)
          pixels.getUint32(4 * (y * image.width + x)),
    ];
  } finally {
    image.dispose();
  }
}
