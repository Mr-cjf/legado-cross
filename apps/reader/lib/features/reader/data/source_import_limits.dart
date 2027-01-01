/// 书源导入的体积判定工具：统一按 UTF-8 编码字节数比较，
/// 不用 UTF-16 码元数（`String.length`）判断字节上限。
library;

/// 不分配 UTF-8 字节数组地计算 [text] 的 UTF-8 编码字节数。
///
/// 与 `utf8.encode(text).length` 等值：任意位置码点算 1 字节、两字节码点算
/// 2 字节、其余 BMP 码点算 3 字节、代理对（BMP 外码点）算 4 字节；孤立的
/// 代理码元按替换字符 U+FFFD 计 3 字节。
int utf8ByteLengthOf(String text) {
  var bytes = 0;
  for (var i = 0; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    if (unit < 0x80) {
      bytes += 1;
    } else if (unit < 0x800) {
      bytes += 2;
    } else if (unit >= 0xD800 && unit <= 0xDBFF) {
      final next = i + 1 < text.length ? text.codeUnitAt(i + 1) : 0;
      if (next >= 0xDC00 && next <= 0xDFFF) {
        bytes += 4;
        i += 1;
      } else {
        bytes += 3;
      }
    } else {
      bytes += 3;
    }
  }
  return bytes;
}

/// 导入体积提示文案：字节数按 KB / MB 保留一位小数。
String formatSourceImportBytes(int bytes) {
  if (bytes < 1024) return '$bytes 字节';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}
