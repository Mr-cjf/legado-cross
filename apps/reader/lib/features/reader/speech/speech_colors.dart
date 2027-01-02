/// 多角色阅读的角色调色板：固定 6 色，按角色在名册中的顺序循环取色。
///
/// 浅色主题（纸白 / 羊皮纸 / 护眼）用深色系，夜间主题提亮；同一角色在
/// 名册中的序号固定，因此重命名或改派不会换色。
library;

import 'package:flutter/painting.dart';

/// 浅色纸面上的角色文字色（6 色循环，AA 小字对比度）。
const List<Color> kCastTintLight = <Color>[
  Color(0xFF8F4229),
  Color(0xFF2F6B4C),
  Color(0xFF7A5A21),
  Color(0xFF7B3F78),
  Color(0xFF3A5F8A),
  Color(0xFF8A3B4E),
];

/// 夜间纸面上的角色文字色（6 色循环，提亮后仍可读）。
const List<Color> kCastTintDark = <Color>[
  Color(0xFFE4A98A),
  Color(0xFF9FD0AC),
  Color(0xFFE0BC74),
  Color(0xFFD8A8D0),
  Color(0xFF9DB8E8),
  Color(0xFFE8A0B4),
];

/// 取第 [index] 个角色的颜色（按调色板长度循环）；负数按 0 处理。
Color castTintColorFor(int index, {required bool isDark}) {
  final palette = isDark ? kCastTintDark : kCastTintLight;
  final safe = index < 0 ? 0 : index;
  return palette[safe % palette.length];
}
