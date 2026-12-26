import 'dart:math' as math;
import 'dart:ui' show PointMode;

import 'package:flutter/widgets.dart';

/// 图库漫画 04 离线回放的原创示意图。调用方须先确认正在回放该夹具。
class OfflineComicIllustration extends StatelessWidget {
  const OfflineComicIllustration({super.key, required this.index})
    : assert(index >= 3 && index <= 11);

  /// 离线夹具中素材文件的序号（03–11）。
  final int index;

  @override
  Widget build(BuildContext context) {
    final number = index.toString().padLeft(2, '0');
    return Semantics(
      image: true,
      label: '离线示意图，序号 $number',
      excludeSemantics: true,
      child: FittedBox(
        fit: BoxFit.contain,
        child: SizedBox.fromSize(
          size: _plateSize,
          child: Stack(
            fit: StackFit.expand,
            children: [
              CustomPaint(
                painter: _IllustrationPainter(index),
                isComplex: true,
              ),
              Positioned(
                left: 15,
                right: 15,
                bottom: 17,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      '离线示意图',
                      style: _captionStyle,
                      textScaler: TextScaler.noScaling,
                    ),
                    Text(
                      number,
                      style: _captionStyle,
                      textScaler: TextScaler.noScaling,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

const _plateSize = Size(300, 430);
const _artwork = Rect.fromLTWH(13, 13, 274, 370);
const _sceneBounds = Rect.fromLTWH(0, 0, 274, 370);

const _paper = Color(0xFFF6EFDF);
const _cream = Color(0xFFF6E4BA);
const _sand = Color(0xFFD9C39C);
const _ochre = Color(0xFFB09060);
const _clay = Color(0xFFA17058);
const _mist = Color(0xFFE0E3D4);
const _haze = Color(0xFFAFBEB1);
const _sage = Color(0xFF879B83);
const _jade = Color(0xFF729183);
const _water = Color(0xFF92ABA4);
const _teal = Color(0xFF54746A);
const _pine = Color(0xFF3C5A51);
const _ink = Color(0xFF304940);
const _wood = Color(0xFF746959);

const _captionStyle = TextStyle(
  inherit: false,
  color: Color(0xFF48594F),
  fontFamily: 'serif',
  fontFamilyFallback: ['Noto Serif CJK SC', 'Songti SC', 'SimSun'],
  fontSize: 14,
  height: 1.15,
  letterSpacing: 1.3,
);

class _IllustrationPainter extends CustomPainter {
  const _IllustrationPainter(this.index);

  final int index;

  @override
  void paint(Canvas canvas, Size size) {
    final plate = Offset.zero & size;
    canvas.drawRect(
      plate,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [_paper, Color(0xFFECE3CE)],
        ).createShader(plate),
    );
    canvas.save();
    canvas.clipRect(_artwork);
    canvas.translate(_artwork.left, _artwork.top);
    final scene = _Scene(canvas);
    switch (index) {
      case 3:
        scene.dawn();
      case 4:
        scene.lane();
      case 5:
        scene.eaves();
      case 6:
        scene.tree();
      case 7:
        scene.tram();
      case 8:
        scene.harbor();
      case 9:
        scene.carriage();
      case 10:
        scene.bridge();
      case 11:
        scene.beacon();
      default:
        throw RangeError.range(index, 3, 11, 'index');
    }
    canvas.restore();

    // 固定种子让纸纹在重绘或滚动时保持稳定。
    final random = math.Random(18);
    for (final color in [_paper.withAlpha(64), _ink.withAlpha(36)]) {
      canvas.drawPoints(
        PointMode.points,
        List.generate(
          950,
          (_) => Offset(
            random.nextDouble() * size.width,
            random.nextDouble() * size.height,
          ),
        ),
        Paint()
          ..color = color
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 0.8,
      );
    }
    canvas.drawRect(
      _artwork.inflate(0.35),
      Paint()
        ..color = _ink.withAlpha(81)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.7,
    );
  }

  @override
  bool shouldRepaint(_IllustrationPainter oldDelegate) =>
      index != oldDelegate.index;
}

typedef _Point = (double, double);

class _Scene {
  _Scene(this.canvas);

  final Canvas canvas;

  void field(List<Color> colors, {Rect bounds = _sceneBounds}) {
    canvas.drawRect(
      bounds,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: colors,
        ).createShader(bounds),
    );
  }

  void fill(Path path, Color color) {
    canvas.drawPath(path, Paint()..color = color);
  }

  void stroke(Path path, Color color, [double width = 1]) {
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  void shape(Color color, List<_Point> points) {
    fill(
      Path()..addPolygon([for (final (x, y) in points) Offset(x, y)], true),
      color,
    );
  }

  void line(
    Color color,
    double width,
    double x1,
    double y1,
    double x2,
    double y2,
  ) {
    canvas.drawLine(
      Offset(x1, y1),
      Offset(x2, y2),
      Paint()
        ..color = color
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round,
    );
  }

  void oval(Color color, double x, double y, double width, double height) {
    canvas.drawOval(
      Rect.fromCenter(center: Offset(x, y), width: width, height: height),
      Paint()..color = color,
    );
  }

  void ripples(Rect bounds, int seed, {int count = 90}) {
    final random = math.Random(seed);
    for (var i = 0; i < count; i++) {
      final depth = random.nextDouble();
      final y = bounds.top + bounds.height * depth;
      final x = bounds.left + bounds.width * random.nextDouble();
      final length = 1.5 + random.nextDouble() * (5 + 22 * depth);
      final color = i.isEven ? _paper.withAlpha(96) : _pine.withAlpha(52);
      line(color, 0.45 + depth * 0.8, x, y, x + length, y - depth * 0.6);
    }
  }

  void leaves(
    Offset center,
    Size spread,
    int seed,
    List<Color> colors, {
    int count = 65,
  }) {
    final random = math.Random(seed);
    for (var i = 0; i < count; i++) {
      final angle = random.nextDouble() * 2 * math.pi;
      final radius = math.sqrt(random.nextDouble());
      final x = center.dx + math.cos(angle) * radius * spread.width / 2;
      final y = center.dy + math.sin(angle) * radius * spread.height / 2;
      final size = 0.9 + random.nextDouble() * 5.1;
      oval(colors[i % colors.length], x, y, size * 1.4, size * 0.71);
    }
  }

  void gull(double x, double y, double span) {
    stroke(
      Path()
        ..moveTo(x - span / 2, y - span * 0.1)
        ..quadraticBezierTo(x - span * 0.22, y - span * 0.23, x, y)
        ..quadraticBezierTo(
          x + span * 0.25,
          y - span * 0.27,
          x + span / 2,
          y - span * 0.17,
        ),
      _pine.withAlpha(182),
      0.9,
    );
  }

  void reed(double x, double y, double height, double lean, Color color) {
    stroke(
      Path()
        ..moveTo(x, y)
        ..quadraticBezierTo(
          x + lean * 0.28,
          y - height * 0.64,
          x + lean,
          y - height,
        ),
      color,
      0.85,
    );
    fill(
      Path()
        ..moveTo(x + lean * 0.68, y - height * 0.86)
        ..quadraticBezierTo(
          x + lean * 0.77 - 2,
          y - height,
          x + lean + 1,
          y - height - 3,
        )
        ..quadraticBezierTo(
          x + lean + 3,
          y - height * 0.97,
          x + lean * 0.68,
          y - height * 0.86,
        ),
      color,
    );
  }

  void walker(double x, double y, double scale, Color coat) {
    canvas.save();
    canvas.translate(x, y);
    canvas.scale(scale);
    stroke(
      Path()
        ..moveTo(-3, -18)
        ..lineTo(-4, -7)
        ..lineTo(-8, 0),
      _ink,
      2.6,
    );
    stroke(
      Path()
        ..moveTo(3, -18)
        ..lineTo(5, -9)
        ..lineTo(4, -1),
      _ink,
      2.6,
    );
    fill(
      Path()
        ..moveTo(-5, -33)
        ..quadraticBezierTo(0, -38, 6, -32)
        ..lineTo(8, -17)
        ..quadraticBezierTo(0, -14, -8, -17)
        ..close(),
      coat,
    );
    stroke(
      Path()
        ..moveTo(-5, -31)
        ..quadraticBezierTo(-6, -26, -10, -21),
      coat,
      2.5,
    );
    oval(_sand, 1, -38, 8, 10);
    fill(
      Path()
        ..moveTo(-3, -36)
        ..quadraticBezierTo(-6, -45, 2, -44)
        ..quadraticBezierTo(7, -43, 5, -37)
        ..close(),
      _ink,
    );
    oval(_pine, 2, -27, 9, 11);
    line(_sand.withAlpha(185), 0.8, 0, -29, 5, -29);
    canvas.restore();
  }

  void dawn() {
    field([const Color(0xFFD9DCD0), _cream, _haze]);
    final glow = Rect.fromCircle(center: const Offset(178, 102), radius: 90);
    canvas.drawRect(
      glow,
      Paint()
        ..shader = const RadialGradient(colors: [_cream, Color(0x00F6E4BA)])
            .createShader(glow),
    );
    oval(const Color(0xFFF6DB9F), 178, 104, 53, 53);
    for (final (x, y, length) in [
      (20.0, 71.0, 76.0),
      (155.0, 128.0, 87.0),
      (85.0, 112.0, 54.0),
      (203.0, 78.0, 53.0),
    ]) {
      stroke(
        Path()
          ..moveTo(x, y)
          ..quadraticBezierTo(x + length * 0.4, y - 3, x + length, y),
        _paper.withAlpha(168),
        1.4,
      );
    }
    gull(116, 84, 17);
    gull(130, 73, 11);

    fill(
      Path()
        ..moveTo(0, 165)
        ..cubicTo(49, 139, 75, 150, 115, 176)
        ..cubicTo(167, 209, 199, 137, 274, 155)
        ..lineTo(274, 227)
        ..lineTo(0, 227)
        ..close(),
      _haze,
    );
    fill(
      Path()
        ..moveTo(0, 183)
        ..cubicTo(55, 165, 69, 200, 142, 201)
        ..cubicTo(197, 204, 225, 176, 274, 174)
        ..lineTo(274, 241)
        ..lineTo(0, 255)
        ..close(),
      _sage,
    );
    field([
      _mist,
      _water,
      _teal,
    ], bounds: const Rect.fromLTWH(0, 216, 274, 154));
    for (var i = 0; i < 14; i++) {
      final y = 222.0 + i * i * 0.53;
      final x = 167.0 - i * 1.7 + (i % 3) * 3;
      line(
        _cream.withAlpha(188 - i * 5),
        1 + i * 0.11,
        x,
        y,
        x + 12 + i * 2,
        y,
      );
    }
    ripples(const Rect.fromLTWH(0, 223, 274, 144), 3);
    fill(
      Path()
        ..moveTo(0, 204)
        ..cubicTo(77, 203, 87, 226, 134, 235)
        ..cubicTo(180, 245, 104, 265, 76, 278)
        ..cubicTo(21, 304, 109, 348, 178, 370)
        ..lineTo(0, 370)
        ..close(),
      _sage,
    );
    stroke(
      Path()
        ..moveTo(0, 222)
        ..cubicTo(32, 222, 91, 230, 118, 242)
        ..cubicTo(143, 254, 36, 267, 30, 289),
      _cream.withAlpha(168),
      1.15,
    );
    for (final (x, y, w) in [
      (17.0, 215.0, 17.0),
      (33.0, 220.0, 22.0),
      (54.0, 220.0, 12.0),
      (73.0, 228.0, 15.0),
    ]) {
      shape(_sand, [(x, y), (x + w, y), (x + w, y + 8), (x, y + 8)]);
      shape(_teal, [(x - 3, y + 1), (x + w * 0.42, y - 7), (x + w + 3, y + 1)]);
      line(_pine, 1.1, x + w * 0.58, y + 4, x + w * 0.78, y + 4);
    }
    fill(
      Path()
        ..moveTo(0, 317)
        ..cubicTo(62, 326, 56, 353, 128, 370)
        ..lineTo(0, 370)
        ..close(),
      _pine,
    );
    for (var i = 0; i < 26; i++) {
      reed(
        i * 4.1,
        348 + i * 0.92,
        21 + (i * 17 % 47),
        (i * 7 % 25) - 9.0,
        i.isEven ? _teal : _ochre,
      );
    }
    leaves(const Offset(35, 350), const Size(110, 53), 30, [
      _jade,
      _teal,
      _pine,
    ]);
  }

  void lane() {
    field([_mist, _cream, _sand]);
    fill(
      Path()
        ..moveTo(67, 188)
        ..quadraticBezierTo(113, 130, 160, 167)
        ..quadraticBezierTo(199, 184, 235, 154)
        ..lineTo(235, 228)
        ..lineTo(67, 228)
        ..close(),
      _sage,
    );
    shape(const Color(0xFFE0CBA9), [
      (0, 370),
      (96, 236),
      (161, 192),
      (227, 240),
      (274, 370),
    ]);
    shape(_cream.withAlpha(151), [
      (112, 370),
      (139, 242),
      (162, 202),
      (181, 224),
      (206, 370),
    ]);
    shape(_pine.withAlpha(61), [
      (0, 370),
      (64, 253),
      (151, 215),
      (130, 258),
      (74, 370),
    ]);
    shape(_cream, [(1, 37), (82, 95), (82, 258), (0, 327)]);
    shape(_sand, [(82, 95), (141, 149), (141, 225), (82, 258)]);
    shape(_paper, [(129, 162), (158, 181), (158, 219), (129, 232)]);
    shape(const Color(0xFFAFA58B), [
      (194, 117),
      (274, 39),
      (274, 329),
      (194, 252),
    ]);
    shape(const Color(0xFFCEBB98), [
      (176, 157),
      (221, 135),
      (221, 275),
      (176, 234),
    ]);
    shape(_teal, [(0, 22), (85, 91), (92, 106), (76, 104), (0, 53)]);
    shape(_pine, [(75, 95), (148, 146), (150, 157), (136, 155), (77, 114)]);
    shape(_teal, [(169, 156), (218, 115), (228, 125), (213, 144), (171, 166)]);
    shape(_pine, [(211, 120), (274, 23), (274, 59), (222, 134)]);
    for (var i = 0; i < 11; i++) {
      final x = i * 7.1;
      line(_mist.withAlpha(113), 0.9, x, 30 + x * 0.83, x + 4, 51 + x * 0.69);
      line(
        _haze.withAlpha(143),
        0.9,
        219 + i * 5.4,
        116 - i * 7.6,
        224 + i * 4.9,
        122 - i * 6.0,
      );
    }
    shape(_wood, [(17, 164), (62, 174), (62, 270), (17, 305)]);
    shape(const Color(0xFF957E60), [
      (23, 172),
      (55, 180),
      (55, 265),
      (23, 289),
    ]);
    for (var i = 0; i < 5; i++) {
      final x = 25.0 + i * 6.2;
      line(_wood, 0.95, x, 175 + i * 1.1, x, 288 - i * 4.8);
    }
    oval(_cream, 50, 229, 3.4, 3.4);
    shape(_pine, [(22, 94), (60, 112), (60, 145), (22, 134)]);
    shape(_haze, [(27, 101), (55, 114), (55, 139), (27, 130)]);
    line(_teal, 1.6, 39, 106, 39, 133);
    line(_teal, 1.5, 26, 116, 57, 128);
    shape(_wood, [(95, 143), (123, 156), (123, 181), (95, 175)]);
    for (var i = 0; i < 4; i++) {
      line(
        _sand,
        1,
        100 + i * 5.9,
        148 + i * 2.5,
        100 + i * 5.9,
        174 + i * 1.2,
      );
    }
    shape(_wood, [(230, 172), (269, 146), (269, 294), (230, 266)]);
    shape(_pine, [(236, 179), (260, 166), (260, 281), (236, 265)]);
    line(_haze, 1.15, 248, 173, 248, 272);
    for (var i = 0; i < 8; i++) {
      final y = 183.0 + i * 7;
      line(_sage, 1, 236, y, 260, y - 11 + i * 1.3);
    }
    stroke(
      Path()
        ..moveTo(212, 166)
        ..lineTo(198, 169)
        ..lineTo(198, 181),
      _ink,
      1.35,
    );
    shape(_paper, [(194, 181), (203, 178), (204, 194), (193, 196)]);
    line(_wood, 1.6, 193, 196, 204, 194);
    for (var i = 0; i < 10; i++) {
      final t = i / 9;
      final y = 231 + t * t * 138;
      final left = 119 - t * 128;
      final right = 195 + t * 89;
      stroke(
        Path()
          ..moveTo(left, y + t * 9)
          ..quadraticBezierTo(151, y - 4, right, y + t * 7),
        _wood.withAlpha(101),
        0.55 + t * 0.8,
      );
      final joint = 147 + (i.isEven ? t * 22 : -t * 21);
      line(_wood.withAlpha(88), 0.8, joint, y, joint + 2, y + 4 + t * 23);
    }
    walker(158, 245, 0.39, _clay);
    walker(173, 248, 0.43, _teal);
    shape(_clay, [(22, 310), (48, 306), (44, 323), (27, 328)]);
    shape(_wood, [(216, 285), (238, 288), (234, 306), (221, 305)]);
    leaves(const Offset(33, 301), const Size(45, 32), 41, [
      _pine,
      _sage,
      _teal,
    ], count: 35);
    leaves(const Offset(225, 279), const Size(31, 31), 42, [
      _pine,
      _sage,
      _teal,
    ], count: 32);
    leaves(const Offset(11, 35), const Size(70, 83), 43, [
      _sage,
      _teal,
      _pine,
    ], count: 72);
  }

  void eaves() {
    field([_mist, _cream, _haze]);
    fill(
      Path()
        ..moveTo(58, 262)
        ..cubicTo(115, 251, 170, 192, 217, 223)
        ..quadraticBezierTo(247, 235, 274, 218)
        ..lineTo(274, 370)
        ..lineTo(0, 370)
        ..close(),
      _haze,
    );
    fill(
      Path()
        ..moveTo(0, 269)
        ..cubicTo(103, 298, 179, 239, 274, 268)
        ..lineTo(274, 370)
        ..lineTo(0, 370)
        ..close(),
      _sage,
    );
    gull(204, 168, 19);
    gull(225, 157, 15);
    final roof = Path()
      ..moveTo(0, 0)
      ..lineTo(274, 0)
      ..lineTo(274, 39)
      ..cubicTo(193, 112, 97, 147, 0, 177)
      ..close();
    fill(roof, _teal);
    canvas.save();
    canvas.clipPath(roof);
    for (var i = -3; i < 18; i++) {
      final x = i * 16.0;
      stroke(
        Path()
          ..moveTo(x + 60, -7)
          ..cubicTo(x + 40, 60, x + 32, 120, x - 14, 169),
        _pine,
        2.8,
      );
      stroke(
        Path()
          ..moveTo(x + 66, -8)
          ..cubicTo(x + 48, 61, x + 40, 120, x - 8, 171),
        _haze.withAlpha(153),
        1.2,
      );
    }
    for (var i = 0; i < 6; i++) {
      final y = i * 16.0;
      stroke(
        Path()
          ..moveTo(0, y + 48)
          ..cubicTo(84, y + 43, 204, y + 5, 274, y - 38),
        _ink.withAlpha(112),
        1.05,
      );
    }
    canvas.restore();
    final fascia = Path()
      ..moveTo(0, 166)
      ..cubicTo(89, 150, 193, 106, 274, 35)
      ..lineTo(274, 51)
      ..cubicTo(189, 126, 90, 173, 0, 190)
      ..close();
    fill(fascia, _pine);
    stroke(
      Path()
        ..moveTo(0, 171)
        ..cubicTo(100, 151, 197, 108, 274, 40),
      _sage,
      1.7,
    );
    shape(_wood, [(0, 188), (30, 181), (27, 370), (0, 370)]);
    shape(_sand, [(11, 188), (18, 185), (16, 370), (9, 370)]);
    shape(_pine, [(26, 183), (47, 176), (47, 185), (26, 194)]);

    line(_wood, 1.15, 138, 145, 138, 194);
    final bell = Path()
      ..moveTo(126, 220)
      ..lineTo(129, 207)
      ..cubicTo(131, 194, 145, 193, 148, 207)
      ..lineTo(151, 220)
      ..quadraticBezierTo(139, 225, 126, 220)
      ..close();
    fill(bell, _ochre);
    stroke(bell, _wood, 1);
    stroke(
      Path()
        ..moveTo(132, 215)
        ..quadraticBezierTo(133, 200, 138, 199),
      _cream,
      1.5,
    );
    oval(_wood, 138.5, 222, 24, 4);
    line(_wood, 0.9, 139, 222, 139, 246);
    shape(_paper, [(136, 240), (144, 242), (141, 273), (132, 276)]);
    line(_clay, 0.85, 136, 269, 141, 267);

    shape(_sand, [(30, 309), (274, 268), (274, 279), (30, 326)]);
    shape(_wood, [(30, 326), (274, 279), (274, 286), (30, 333)]);
    for (var i = 0; i < 7; i++) {
      final x = 46.0 + i * 33;
      final y = 327.0 - i * 6.3;
      shape(_wood, [(x, y), (x + 6, y - 1), (x + 5, y + 31), (x, y + 33)]);
    }
    stroke(
      Path()
        ..moveTo(248, 370)
        ..quadraticBezierTo(249, 317, 223, 297)
        ..quadraticBezierTo(234, 314, 260, 309),
      _pine,
      3.3,
    );
    leaves(const Offset(244, 306), const Size(84, 51), 51, [
      _sage,
      _teal,
      _pine,
    ]);
    leaves(const Offset(264, 343), const Size(60, 39), 52, [
      _haze,
      _teal,
      _pine,
    ], count: 55);
  }

  void tree() {
    field([const Color(0xFFDAE1CF), _cream, _sand]);
    fill(
      Path()
        ..moveTo(0, 202)
        ..cubicTo(66, 236, 123, 183, 168, 204)
        ..quadraticBezierTo(223, 225, 274, 190)
        ..lineTo(274, 370)
        ..lineTo(0, 370)
        ..close(),
      _sage,
    );
    const road = Color(0xFFE0CCAB);
    final path = Path()
      ..moveTo(191, 198)
      ..cubicTo(165, 224, 176, 246, 153, 272)
      ..cubicTo(138, 292, 89, 325, 64, 370)
      ..lineTo(274, 370)
      ..cubicTo(221, 319, 224, 276, 211, 259)
      ..cubicTo(186, 230, 181, 222, 194, 198)
      ..close();
    fill(path, road);
    canvas.save();
    canvas.clipPath(path);
    for (var i = 0; i < 8; i++) {
      final y = 234.0 + i * 13;
      stroke(
        Path()
          ..moveTo(98, y + 17)
          ..cubicTo(137, y + 31, 203, y + 6, 283, y + 10),
        _pine.withAlpha(37 + i * 4),
        4 + i * 1.1,
      );
    }
    leaves(const Offset(166, 312), const Size(119, 82), 61, [
      _cream,
      _ochre.withAlpha(145),
      _paper,
    ], count: 52);
    canvas.restore();
    fill(
      Path()
        ..moveTo(0, 370)
        ..lineTo(0, 308)
        ..quadraticBezierTo(34, 302, 46, 320)
        ..quadraticBezierTo(67, 344, 99, 370)
        ..close(),
      _teal,
    );
    final trunk = Path()
      ..moveTo(12, 370)
      ..cubicTo(52, 308, 26, 227, 13, 174)
      ..lineTo(0, 133)
      ..lineTo(0, 63)
      ..cubicTo(22, 94, 30, 130, 48, 161)
      ..cubicTo(58, 155, 75, 137, 89, 121)
      ..quadraticBezierTo(129, 89, 179, 91)
      ..lineTo(185, 101)
      ..cubicTo(119, 105, 82, 149, 55, 187)
      ..cubicTo(69, 248, 51, 315, 72, 346)
      ..quadraticBezierTo(91, 358, 114, 365)
      ..quadraticBezierTo(77, 360, 66, 370)
      ..close();
    fill(trunk, _pine);
    stroke(
      Path()
        ..moveTo(38, 356)
        ..cubicTo(67, 295, 44, 197, 33, 152)
        ..quadraticBezierTo(24, 127, 11, 105),
      _haze.withAlpha(150),
      2.4,
    );
    stroke(
      Path()
        ..moveTo(56, 281)
        ..quadraticBezierTo(61, 230, 51, 202)
        ..cubicTo(44, 176, 91, 117, 141, 104),
      _ochre.withAlpha(174),
      1.2,
    );

    fill(
      Path()
        ..moveTo(0, 0)
        ..lineTo(241, 0)
        ..quadraticBezierTo(253, 38, 205, 57)
        ..cubicTo(217, 93, 169, 101, 144, 93)
        ..cubicTo(114, 129, 83, 106, 63, 135)
        ..quadraticBezierTo(35, 151, 0, 126)
        ..close(),
      _sage,
    );
    fill(
      Path()
        ..moveTo(0, 0)
        ..lineTo(171, 0)
        ..quadraticBezierTo(154, 33, 109, 29)
        ..cubicTo(126, 67, 55, 80, 57, 108)
        ..quadraticBezierTo(29, 103, 0, 120)
        ..close(),
      _teal,
    );
    leaves(const Offset(92, 29), const Size(177, 91), 62, [
      _jade,
      _haze,
      _sage,
      _pine,
    ], count: 160);
    leaves(const Offset(181, 61), const Size(146, 73), 63, [
      _haze,
      _sage,
      _cream,
      _jade,
    ], count: 113);
    leaves(const Offset(43, 102), const Size(107, 69), 64, [
      _jade,
      _pine,
      _sage,
      _sand,
    ], count: 101);
    leaves(const Offset(132, 115), const Size(94, 47), 65, [
      _haze,
      _sage,
      _teal,
    ], count: 49);
    leaves(const Offset(5, 340), const Size(64, 66), 66, [
      _teal,
      _sage,
      _ochre,
    ], count: 62);
    for (var i = 0; i < 14; i++) {
      reed(
        244 + (i * 7 % 31).toDouble(),
        351 + (i * 11 % 30).toDouble(),
        14 + (i * 19 % 25).toDouble(),
        -7 + (i * 3 % 14).toDouble(),
        _teal,
      );
    }
    walker(177, 292, 0.74, _clay);
    walker(200, 285, 0.77, _jade);
  }

  void tram() {
    field([_mist, _cream, _sage]);
    fill(
      Path()
        ..moveTo(0, 179)
        ..cubicTo(43, 145, 100, 160, 140, 178)
        ..cubicTo(176, 195, 232, 153, 274, 159)
        ..lineTo(274, 251)
        ..lineTo(0, 244)
        ..close(),
      _haze,
    );
    fill(
      Path()
        ..moveTo(0, 224)
        ..cubicTo(81, 211, 132, 226, 180, 219)
        ..quadraticBezierTo(230, 216, 274, 227)
        ..lineTo(274, 370)
        ..lineTo(0, 370)
        ..close(),
      _jade,
    );
    shape(const Color(0xFFB5AB90), [
      (31, 370),
      (111, 263),
      (175, 206),
      (199, 208),
      (265, 370),
    ]);
    final nearRail = Path()
      ..moveTo(69, 370)
      ..cubicTo(103, 296, 147, 237, 184, 208);
    final farRail = Path()
      ..moveTo(239, 370)
      ..cubicTo(210, 290, 194, 242, 192, 209);
    for (var i = 0; i < 13; i++) {
      final t = i / 12;
      final y = 248 + t * t * 118;
      line(
        _wood,
        1.4 + t * 4.2,
        147 - t * 88,
        y + t * 2,
        208 + t * 43,
        y + t * 2,
      );
    }
    for (final rail in [nearRail, farRail]) {
      stroke(rail, _pine, 4);
      stroke(rail, _cream, 1.2);
    }
    for (final (x, top, bottom) in [
      (47.0, 101.0, 279.0),
      (222.0, 138.0, 237.0),
      (246.0, 158.0, 227.0),
    ]) {
      line(_wood, x < 100 ? 5 : 2.1, x, top, x - 1, bottom);
      line(_pine, 1.5, x - 7, top + 13, x + 23, top + 7);
      oval(_ink, x + 15, top + 8, 4.5, 3);
    }
    stroke(
      Path()
        ..moveTo(62, 109)
        ..cubicTo(109, 143, 182, 181, 266, 163),
      _pine,
      0.9,
    );
    stroke(
      Path()
        ..moveTo(4, 57)
        ..quadraticBezierTo(95, 121, 199, 166)
        ..lineTo(273, 175),
      _wood.withAlpha(164),
      0.8,
    );

    oval(_pine.withAlpha(98), 147, 270, 149, 23);
    shape(_pine, [(80, 238), (229, 217), (218, 244), (121, 277), (87, 265)]);
    final side = Path()
      ..moveTo(156, 155)
      ..lineTo(219, 166)
      ..quadraticBezierTo(230, 168, 229, 180)
      ..lineTo(226, 235)
      ..lineTo(162, 260)
      ..close();
    fill(side, _pine);
    shape(_ochre, [(166, 209), (229, 202), (228, 213), (166, 225)]);
    for (var i = 0; i < 4; i++) {
      final x = 170.0 + i * 14.2;
      shape(_wood, [
        (x, 171 + i * 2.3),
        (x + 11, 173 + i * 2.3),
        (x + 11, 210 - i * 1.5),
        (x, 212 - i * 1.5),
      ]);
      shape(_haze, [
        (x + 2, 176 + i * 2.1),
        (x + 9, 177 + i * 2.2),
        (x + 9, 201.0 - i),
        (x + 2, 202.0 - i),
      ]);
      line(_mist, 0.75, x + 2, 185.0 + i, x + 8, 188.0 + i);
    }
    final front = Path()
      ..moveTo(82, 171)
      ..quadraticBezierTo(86, 153, 110, 151)
      ..lineTo(143, 150)
      ..quadraticBezierTo(166, 149, 171, 166)
      ..lineTo(168, 254)
      ..quadraticBezierTo(150, 271, 116, 272)
      ..quadraticBezierTo(91, 271, 81, 257)
      ..close();
    fill(front, _teal);
    stroke(front, _ink, 1.45);
    shape(_sand, [(82, 173), (171, 167), (169, 217), (82, 224)]);
    for (final (x, y, w) in [(88.0, 180.0, 31.0), (128.0, 176.0, 35.0)]) {
      shape(_pine, [(x, y), (x + w, y - 3), (x + w, y + 34), (x, y + 36)]);
      shape(_water, [
        (x + 3, y + 3),
        (x + w - 3, y + 1),
        (x + w - 3, y + 30),
        (x + 3, y + 32),
      ]);
      shape(_mist.withAlpha(191), [
        (x + 3, y + 16),
        (x + w - 3, y + 5),
        (x + w - 3, y + 11),
        (x + 3, y + 23),
      ]);
      line(_ink, 0.9, x + 7, y + 31, x + w - 8, y + 18);
    }
    stroke(
      Path()
        ..moveTo(85, 171)
        ..quadraticBezierTo(110, 166, 168, 164),
      _haze,
      1.1,
    );
    shape(_ink, [
      (80, 253),
      (111, 261),
      (169, 248),
      (167, 259),
      (113, 272),
      (79, 263),
    ]);
    oval(_ink, 125, 239, 21, 21);
    oval(_cream, 125, 239, 15, 15);
    oval(_paper, 123, 237, 7, 7);
    stroke(
      Path()
        ..moveTo(120, 151)
        ..lineTo(140, 127)
        ..lineTo(158, 139)
        ..lineTo(137, 151),
      _ink,
      1.75,
    );
    line(_ink, 1.35, 134, 127, 147, 126);
    for (var i = 0; i < 23; i++) {
      final left = i < 13;
      final x = left ? (i * 11 % 61).toDouble() : 242.0 + (i * 9 % 39);
      reed(
        x,
        325 + (i * 17 % 53).toDouble(),
        14 + (i * 7 % 27).toDouble(),
        left ? 9 : -8,
        i.isEven ? _pine : _ochre,
      );
    }
  }

  void harbor() {
    field([_mist, _cream, _haze]);
    fill(
      Path()
        ..moveTo(0, 165)
        ..cubicTo(104, 118, 133, 186, 182, 159)
        ..quadraticBezierTo(226, 129, 274, 143)
        ..lineTo(274, 201)
        ..lineTo(0, 207)
        ..close(),
      _haze,
    );
    field([
      _mist,
      _water,
      _teal,
    ], bounds: const Rect.fromLTWH(0, 188, 274, 182));
    ripples(const Rect.fromLTWH(0, 189, 274, 175), 8, count: 122);
    for (var i = 0; i < 11; i++) {
      final x = 167.0 + i * 10.8;
      final y = 173.0 + (i * 7 % 11);
      shape(i.isEven ? _sand : _paper, [
        (x, y),
        (x + 10, y),
        (x + 10, 192),
        (x, 192),
      ]);
      shape(i.isEven ? _clay : _teal, [
        (x - 2, y),
        (x + 4, y - 5),
        (x + 12, y),
      ]);
    }
    shape(_sage, [(152, 193), (274, 189), (274, 198), (165, 199)]);
    gull(176, 107, 24);
    gull(204, 116, 15);
    gull(219, 104, 12);

    boat(193, 218, 0.49, _clay);
    boat(127, 255, 0.82, _teal);
    boat(208, 284, 0.64, _wood);
    final pier = Path()
      ..moveTo(0, 244)
      ..quadraticBezierTo(40, 264, 78, 308)
      ..lineTo(132, 370)
      ..lineTo(0, 370)
      ..close();
    fill(pier, _wood);
    fill(
      Path()
        ..moveTo(0, 240)
        ..quadraticBezierTo(45, 264, 93, 322)
        ..lineTo(111, 346)
        ..lineTo(0, 348)
        ..close(),
      _sand,
    );
    canvas.save();
    canvas.clipPath(pier);
    for (var i = 0; i < 12; i++) {
      final y = 247.0 + i * 11;
      stroke(
        Path()
          ..moveTo(0, y)
          ..quadraticBezierTo(57, y + 10, 123, y - 8),
        _pine.withAlpha(107),
        0.85,
      );
      final joint = 8 + (i * 19 % 67).toDouble();
      line(_wood, 0.8, joint, y + 3, joint - 3, y + 14);
    }
    canvas.restore();
    for (final (x, y, height) in [
      (24.0, 275.0, 25.0),
      (58.0, 314.0, 38.0),
      (97.0, 352.0, 48.0),
    ]) {
      line(_ink, 6, x, y, x - 2, y - height);
      line(_ochre, 1.35, x - 1, y - 2, x - 3, y - height + 3);
      oval(_wood, x - 2, y - height, 6, 3);
    }
    stroke(
      Path()
        ..moveTo(21, 256)
        ..quadraticBezierTo(28, 286, 56, 287)
        ..quadraticBezierTo(70, 324, 95, 316)
        ..quadraticBezierTo(114, 337, 138, 267),
      _ochre,
      1.55,
    );
  }

  void boat(double x, double y, double scale, Color hull) {
    canvas.save();
    canvas.translate(x, y);
    canvas.scale(scale);
    oval(_pine.withAlpha(75), 2, 13, 85, 8);
    fill(
      Path()
        ..moveTo(-45, -4)
        ..quadraticBezierTo(3, 8, 51, -8)
        ..lineTo(37, 9)
        ..quadraticBezierTo(7, 19, -34, 8)
        ..close(),
      hull,
    );
    stroke(
      Path()
        ..moveTo(-44, -3)
        ..quadraticBezierTo(5, 9, 51, -8),
      _paper,
      1.65,
    );
    shape(_sand, [(-13, 1), (-12, -14), (13, -15), (21, -2)]);
    shape(_pine, [(-14, -15), (15, -17), (19, -13), (-14, -11)]);
    line(_teal, 4, -5, -8, 11, -9);
    line(_wood, 1.65, 3, -13, 3, -65);
    line(_wood, 1, 3, -59, 35, -5);
    stroke(
      Path()
        ..moveTo(3, -56)
        ..quadraticBezierTo(-9, -25, -32, -1),
      _ink.withAlpha(152),
      0.85,
    );
    shape(_clay, [(4, -64), (19, -61), (4, -56)]);
    canvas.restore();
  }

  void carriage() {
    field([const Color(0xFF9A8367), _sand, _wood]);
    final window = RRect.fromRectAndRadius(
      const Rect.fromLTRB(23, 48, 251, 264),
      const Radius.circular(16),
    );
    canvas.drawRRect(window.inflate(6), Paint()..color = _ink);
    canvas.save();
    canvas.clipRRect(window);
    field([_mist, _cream, _haze], bounds: window.outerRect);
    fill(
      Path()
        ..moveTo(12, 161)
        ..cubicTo(91, 100, 137, 174, 197, 141)
        ..quadraticBezierTo(230, 126, 256, 135)
        ..lineTo(256, 185)
        ..lineTo(12, 185)
        ..close(),
      _haze,
    );
    field([
      _mist,
      _water,
      _teal,
    ], bounds: const Rect.fromLTWH(22, 169, 232, 101));
    ripples(const Rect.fromLTWH(24, 176, 229, 92), 9, count: 76);
    boat(174, 190, 0.34, _teal);
    shape(_paper.withAlpha(67), [(39, 46), (62, 46), (174, 267), (145, 267)]);
    shape(_paper.withAlpha(50), [(73, 46), (80, 46), (194, 267), (186, 267)]);
    canvas.restore();
    canvas.drawRRect(
      window,
      Paint()
        ..color = _sand
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    shape(_wood, [(112, 46), (122, 46), (122, 264), (112, 264)]);
    line(_sand, 1.4, 119, 48, 119, 263);
    shape(_sand, [(13, 266), (260, 266), (273, 282), (0, 282)]);
    line(_pine, 2.4, 0, 283, 274, 283);
    for (var i = 0; i < 4; i++) {
      line(_cream.withAlpha(91), 1.2, 0, 12 + i * 6, 274, 13 + i * 6);
      line(_wood.withAlpha(129), 0.9, 0, 292 + i * 7, 274, 301 + i * 6);
    }
    final seat = Path()
      ..moveTo(0, 307)
      ..cubicTo(45, 306, 60, 321, 76, 346)
      ..lineTo(93, 370)
      ..lineTo(0, 370)
      ..close();
    fill(seat, _teal);
    stroke(
      Path()
        ..moveTo(0, 318)
        ..quadraticBezierTo(47, 312, 78, 370),
      _haze,
      1.45,
    );
    fill(
      Path()
        ..moveTo(166, 370)
        ..lineTo(185, 330)
        ..cubicTo(197, 300, 240, 294, 274, 302)
        ..lineTo(274, 370)
        ..close(),
      _pine,
    );
    stroke(
      Path()
        ..moveTo(180, 370)
        ..cubicTo(201, 314, 222, 313, 274, 313),
      _sage,
      1.55,
    );
    stroke(
      Path()
        ..moveTo(217, 343)
        ..quadraticBezierTo(205, 325, 180, 328)
        ..quadraticBezierTo(160, 333, 161, 355),
      _sand,
      3.6,
    );
  }

  void bridge() {
    field([_mist, _paper, _haze]);
    fill(
      Path()
        ..moveTo(0, 179)
        ..cubicTo(50, 109, 110, 132, 155, 176)
        ..cubicTo(195, 178, 232, 133, 274, 151)
        ..lineTo(274, 217)
        ..lineTo(0, 217)
        ..close(),
      _haze,
    );
    field([
      _mist,
      _water,
      _teal,
    ], bounds: const Rect.fromLTWH(0, 210, 274, 160));
    ripples(const Rect.fromLTWH(0, 218, 274, 148), 10, count: 103);
    fill(
      Path()
        ..moveTo(0, 187)
        ..quadraticBezierTo(45, 173, 83, 210)
        ..lineTo(52, 255)
        ..quadraticBezierTo(27, 258, 0, 282)
        ..close(),
      _sage,
    );
    fill(
      Path()
        ..moveTo(274, 188)
        ..quadraticBezierTo(236, 178, 206, 216)
        ..lineTo(235, 261)
        ..lineTo(274, 273)
        ..close(),
      _sage,
    );
    final masonry = Path()
      ..fillType = PathFillType.evenOdd
      ..moveTo(0, 188)
      ..quadraticBezierTo(131, 145, 274, 194)
      ..lineTo(274, 254)
      ..lineTo(0, 252)
      ..close();
    final arches = <Path>[];
    for (final (left, right, peak) in [
      (29.0, 83.0, 203.0),
      (100.0, 179.0, 185.0),
      (195.0, 241.0, 205.0),
    ]) {
      final arch = Path()
        ..moveTo(left, 254)
        ..cubicTo(left, peak, right, peak, right, 254);
      arches.add(arch);
      masonry.addPath(Path.from(arch)..close(), Offset.zero);
    }
    fill(masonry, _sand);
    canvas.save();
    canvas.clipPath(masonry);
    for (var row = 0; row < 8; row++) {
      final y = 180.0 + row * 10;
      stroke(
        Path()
          ..moveTo(0, y + 13)
          ..quadraticBezierTo(135, y - 8, 274, y + 20),
        _wood.withAlpha(120),
        0.8,
      );
      for (var x = 9.0 + (row % 2) * 10; x < 274; x += 21) {
        final curve = (x - 135) * (x - 135) / 1150;
        line(_wood.withAlpha(105), 0.75, x, y + curve + 3, x, y + curve + 12);
      }
    }
    canvas.restore();
    for (final arch in arches) {
      stroke(arch, _wood, 3.6);
      stroke(arch.shift(const Offset(0, -2)), _cream, 1.4);
    }
    stroke(
      Path()
        ..moveTo(0, 187)
        ..quadraticBezierTo(129, 143, 274, 193),
      _wood,
      4.8,
    );
    stroke(
      Path()
        ..moveTo(0, 183)
        ..quadraticBezierTo(129, 140, 274, 189),
      _cream,
      2.6,
    );
    for (var i = 0; i < 16; i++) {
      final x = 33.0 + i * 3.4;
      reed(
        x,
        365,
        21 + (i * 17 % 53).toDouble(),
        6 + (i * 5 % 18).toDouble(),
        i.isEven ? _pine : _ochre,
      );
      reed(
        269 - x * 0.51,
        379,
        23 + (i * 11 % 46).toDouble(),
        -18 + (i * 3 % 12).toDouble(),
        _teal,
      );
    }
    leaves(const Offset(51, 363), const Size(126, 38), 101, [
      _pine,
      _jade,
      _teal,
    ], count: 79);
  }

  void beacon() {
    field([const Color(0xFFCDD9CF), _paper, _cream]);
    gull(55, 110, 19);
    gull(83, 98, 15);
    gull(100, 108, 10);
    fill(
      Path()
        ..moveTo(0, 173)
        ..cubicTo(68, 161, 101, 184, 140, 174)
        ..quadraticBezierTo(210, 156, 274, 159)
        ..lineTo(274, 210)
        ..lineTo(0, 212)
        ..close(),
      _haze,
    );
    field([
      _mist,
      _water,
      _jade,
    ], bounds: const Rect.fromLTWH(0, 188, 274, 182));
    ripples(const Rect.fromLTWH(0, 192, 274, 175), 11, count: 114);
    fill(
      Path()
        ..moveTo(55, 301)
        ..cubicTo(96, 243, 204, 277, 192, 205)
        ..lineTo(183, 191)
        ..quadraticBezierTo(217, 186, 229, 196)
        ..cubicTo(253, 226, 219, 282, 165, 298)
        ..quadraticBezierTo(122, 318, 110, 370)
        ..lineTo(0, 370)
        ..close(),
      _pine,
    );
    fill(
      Path()
        ..moveTo(0, 351)
        ..cubicTo(56, 231, 206, 275, 199, 202)
        ..lineTo(193, 192)
        ..lineTo(220, 192)
        ..cubicTo(246, 248, 150, 278, 125, 304)
        ..quadraticBezierTo(96, 334, 94, 370)
        ..lineTo(0, 370)
        ..close(),
      _sage,
    );
    fill(
      Path()
        ..moveTo(31, 370)
        ..cubicTo(65, 302, 112, 288, 154, 270)
        ..quadraticBezierTo(224, 241, 213, 194)
        ..lineTo(205, 194)
        ..quadraticBezierTo(210, 244, 149, 261)
        ..cubicTo(98, 278, 40, 310, 8, 370)
        ..close(),
      _sand,
    );
    for (var i = 0; i < 6; i++) {
      final y = 322.0 + i * 7;
      final x = 48.0 - i * 5;
      line(_wood.withAlpha(155), 1, x, y, x + 22 + i * 2, y + 4);
    }

    shape(_paper, [(188, 196), (194, 132), (213, 132), (219, 196)]);
    shape(_sand, [(206, 132), (213, 132), (219, 196), (209, 197)]);
    shape(_clay, [(192, 151), (215, 151), (216, 166), (191, 165)]);
    shape(_pine, [(192, 120), (214, 120), (214, 133), (192, 133)]);
    shape(_cream, [(195, 121), (211, 121), (211, 129), (195, 129)]);
    line(_wood, 1.2, 203, 121, 203, 131);
    shape(_clay, [(188, 120), (202, 107), (219, 120)]);
    line(_pine, 2.2, 189, 133, 217, 133);
    fill(
      Path()
        ..moveTo(201, 195)
        ..lineTo(201, 183)
        ..quadraticBezierTo(205, 178, 209, 182)
        ..lineTo(210, 196)
        ..close(),
      _pine,
    );
    walker(193, 242, 0.34, _clay);
    leaves(const Offset(70, 350), const Size(103, 68), 111, [
      _sage,
      _teal,
      _pine,
    ], count: 93);
    leaves(const Offset(12, 345), const Size(59, 47), 112, [
      _haze,
      _ochre,
      _jade,
    ], count: 78);
  }
}
