import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'reader_theme.dart';

/// 书封面色调：按书名的稳定哈希选取，同一本书始终同色。
class _CoverTone {
  const _CoverTone(this.start, this.end);

  final Color start;
  final Color end;
}

const List<_CoverTone> _coverTones = <_CoverTone>[
  _CoverTone(Color(0xFFC08445), Color(0xFF7C4A22)), // 琥珀
  _CoverTone(Color(0xFF4C8A78), Color(0xFF21493E)), // 青瓷
  _CoverTone(Color(0xFF4A6895), Color(0xFF243756)), // 靛蓝
  _CoverTone(Color(0xFF9A4A48), Color(0xFF512424)), // 暗红
  _CoverTone(Color(0xFF6A8447), Color(0xFF354A22)), // 苔绿
  _CoverTone(Color(0xFF775585), Color(0xFF3C2A48)), // 紫檀
];

const Color _coverInk = Color(0xFFF8EFDD);

int _stableHash(String input) {
  var hash = 0;
  for (final unit in input.codeUnits) {
    hash = (hash * 31 + unit) & 0x7fffffff;
  }
  return hash;
}

String _firstChar(String title) {
  final trimmed = title.trim();
  final runes = trimmed.runes;
  if (runes.isEmpty) return '书';
  return String.fromCharCode(runes.first);
}

/// 本地生成的封面占位：渐变底色 + 书脊 + 装饰圆 + 首字与书名。
/// 不依赖网络图片，离线同样可用。
class BookCover extends StatelessWidget {
  const BookCover({
    super.key,
    required this.title,
    this.subtitle,
    this.width = 56,
    this.height = 78,
    this.radius = 8,
  });

  final String title;
  final String? subtitle;
  final double width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final tone = _coverTones[_stableHash(title.isEmpty ? '书' : title) % _coverTones.length];
    final compact = width < 68;
    final spineWidth = math.max(2.5, width * 0.085);
    final firstChar = _firstChar(title);
    final firstCharSize = math.min(width, height) * (compact ? 0.5 : 0.44);
    final titleSize = math.min(13.0, math.max(9.0, width * 0.125));

    return SizedBox(
      width: width,
      height: height,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[tone.start, tone.end],
            ),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              // 装饰：右上柔光圆
              Positioned(
                right: -width * 0.38,
                top: -width * 0.22,
                child: Container(
                  width: width * 1.15,
                  height: width * 1.15,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white.withValues(alpha: 0.08),
                  ),
                ),
              ),
              // 装饰：左下暗圆
              Positioned(
                left: -width * 0.24,
                bottom: -width * 0.32,
                child: Container(
                  width: width * 0.95,
                  height: width * 0.95,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.black.withValues(alpha: 0.14),
                  ),
                ),
              ),
              // 书脊：左缘深色条 + 细高光
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                child: Container(
                  width: spineWidth,
                  color: Colors.black.withValues(alpha: 0.24),
                ),
              ),
              Positioned(
                left: spineWidth,
                top: 0,
                bottom: 0,
                child: Container(
                  width: 1,
                  color: Colors.white.withValues(alpha: 0.12),
                ),
              ),
              // 首字
              Align(
                alignment: compact ? Alignment.center : const Alignment(0.22, -0.2),
                child: Text(
                  firstChar,
                  textScaler: TextScaler.noScaling,
                  style: TextStyle(
                    fontFamilyFallback: kReaderSerifFallback,
                    fontSize: firstCharSize,
                    height: 1,
                    fontWeight: FontWeight.w700,
                    color: _coverInk.withValues(alpha: 0.94),
                    shadows: <Shadow>[
                      Shadow(
                        color: Colors.black.withValues(alpha: 0.28),
                        offset: const Offset(0, 2),
                        blurRadius: 4,
                      ),
                    ],
                  ),
                ),
              ),
              // 底部书名（小尺寸封面只保留首字）
              if (!compact)
                Positioned(
                  left: spineWidth + width * 0.1,
                  right: width * 0.09,
                  bottom: height * 0.1,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textScaler: TextScaler.noScaling,
                        style: TextStyle(
                          fontFamilyFallback: kReaderSerifFallback,
                          fontSize: titleSize,
                          height: 1.25,
                          fontWeight: FontWeight.w600,
                          color: _coverInk.withValues(alpha: 0.9),
                        ),
                      ),
                      if (subtitle != null && subtitle!.trim().isNotEmpty) ...<Widget>[
                        const SizedBox(height: 3),
                        Text(
                          subtitle!.trim(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textScaler: TextScaler.noScaling,
                          style: TextStyle(
                            fontFamilyFallback: kShelfSansFallback,
                            fontSize: math.max(8.0, titleSize - 3),
                            height: 1.2,
                            color: _coverInk.withValues(alpha: 0.62),
                          ),
                        ),
                      ],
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
