/// 正文 HTML → 分段纯文本的等价层（对齐 Legado `HtmlFormatter`）。
///
/// 书源正文规则常以 `@html` 结尾（取 `outerHtml`，含 `<div>` 等标签）。
/// Legado 求值后会依次执行 `HtmlFormatter.formatKeepImg` 与
/// `unescapeHtml4`，把标签转成分段换行并还原实体；本文件是该步骤的纯函数
/// 等价实现，不执行脚本、不发起任何 IO、不改动全局状态。
///
/// 与 Legado 的差异（实现优化，语义一致）：
/// - 块级标签集合取 Legado 基线（`div/p/br/hr/h1-h6/article/dd/dl`）的
///   超集，补充 `li/tr/td/...` 等常见块级与表格标签，使正文分段更完整；
/// - 标签识别用逐字符扫描器而非单个正则：属性值里的 `>` 不会截断标签，
///   未闭合的 `<` 与纯文本比较符（`a<b`、`x < y`）不会被误删；
/// - 实体单次扫描解码（`&amp;lt;` → `&lt;`），不会重复解码；
/// - 处理顺序为「空白/不可见实体预处理 → 单次实体解码 → 剥标签 → 折叠空白」：
///   实体解码出的真实标签（`&lt;br /&gt;` → `<br />`）按标签语义分段或删除，
///   不会以字面标签文本残留；解码出的 `<` 若仍是纯文本比较符
///   （`a &lt; b` 里的 `<`）则按非标签字符保留。
/// - 与 Legado 的处理顺序相反：Legado 先 `formatKeepImg` 剥标签再
///   `unescapeHtml4` 还原实体，因此 `&lt;b&gt;` 在 Legado 里会字面保留为
///   `<b>` 文本；本模块先解实体再剥标签，`&lt;b&gt;` 按真实标签删除（输出
///   空串）。这样正文里被转义的排版标签（`&lt;br&gt;`、`&lt;p&gt;`）不会
///   以字面标签残留，代价是需要字面显示 `<tag>` 的正文会丢掉标签文本；
///   纯文本比较符（`a &lt; b`）不受影响，仍按 `<` 保留。
///
/// 职责边界：本模块只做「标签 → 换行 / 删除」与实体还原，**不**清除
/// `<script>` / `<style>` 的文本内容；这两类节点的剔除由正文规则在
/// `@html` 选择器求值阶段负责（与 Legado 在 Jsoup 取正文后格式化一致）。
library;

/// 正文 HTML 分段与实体还原（Legado `HtmlFormatter` 的 Dart 等价层）。
class HtmlFormatter {
  HtmlFormatter._();

  /// 把 HTML 转成分段纯文本，**保留** `<img ...>` 标签（其余标签删除）。
  ///
  /// 等价于 Legado 的 `HtmlFormatter.formatKeepImg`：正文后续还要按
  /// `<img>` 取图时使用。`<img>` 原样输出（不改写属性）。
  static String formatKeepImg(String html) => _format(html, keepImg: true);

  /// 把 HTML 转成分段纯文本，删除全部标签（含 `<img>`）。
  ///
  /// 等价于 Legado 的 `HtmlFormatter.format`。
  static String format(String html) => _format(html, keepImg: false);

  /// 还原 HTML 实体（命名实体子集与数字实体，未知实体原样保留），口径与
  /// Legado `StringEscapeUtils.unescapeHtml4` 的既有实现一致；供 JS 文档桥
  /// `java.getString(rule, unescape)` 复用同一张实体表。
  static String unescapeHtmlEntities(String input) => _decodeEntities(input);

  /// 启发式判断一段文本是否像 HTML，供调用方决定是否需要跑本模块。
  ///
  /// 只有存在**完整标签形态**（合法标签名 + 结束 `>`，起始标签还要求属性
  /// 语法合法）时才返回 `true`：`a<b`、`x < y`、`1 < 2 && 3 > 2`、
  /// `a<b && c>d` 这类纯文本比较表达式返回 `false`。判定偏保守（宁可漏判
  /// 也不把正文误当 HTML 处理）。
  static bool looksLikeHtml(String text) {
    if (!text.contains('<') || !text.contains('>')) return false;
    var cursor = 0;
    while (cursor < text.length) {
      final lt = text.indexOf('<', cursor);
      if (lt < 0) return false;
      if (_looksLikeTagAt(text, lt)) return true;
      cursor = lt + 1;
    }
    return false;
  }

  // ---------------------------------------------------------------------
  // 主流程
  // ---------------------------------------------------------------------

  static String _format(String html, {required bool keepImg}) {
    if (html.isEmpty) return '';
    var text = html.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

    // 1) 空白 / 不可见实体与字符预处理：必须早于实体解码、标签扫描与折叠，
    //    这样 `&nbsp;` 产生的空格能与折叠规则（`\s*\n+\s*`）一致处理；
    //    `&amp;nbsp;` 这类双重转义不命中这里，保持「单次解码」语义。
    text = text
        .replaceAll(_spaceEntities, ' ')
        .replaceAll(_invisibleEntities, '')
        .replaceAll(_invisibleChars, '')
        .replaceAll('\u00a0', ' ');

    // 2) 实体解码（只有含 `&` 才走），单次扫描、绝不重复解码。
    //    必须先于标签剥离：`&lt;br /&gt;` 解码后就是真实标签，要按标签语义
    //    处理（分段/删除），不能残留字面 `<br />`；`&amp;lt;` 一次解码只得到
    //    `&lt;`，不会继续变成 `<`。
    if (text.contains('&')) {
      text = _decodeEntities(text);
    }

    // 3) 标签 → 分段换行 / 删除（keepImg 保留 `<img>`）。
    text = _stripTags(text, keepImg: keepImg);

    // 4) 折叠连续换行与周围空白，并去掉首尾空白。
    //    不添加缩进：缩进由数据层的 indent / indentPrefix 负责。
    text = text.replaceAll(_blankLineRuns, '\n').trim();

    return text;
  }

  // ---------------------------------------------------------------------
  // 标签扫描
  // ---------------------------------------------------------------------

  /// 扫描器版 `_stripTags`：非标签的 `<` 原样保留，因此 `a<b`、`x < y`
  /// 等纯文本不会被破坏。
  static String _stripTags(String input, {required bool keepImg}) {
    final out = StringBuffer();
    var cursor = 0;
    while (cursor < input.length) {
      final lt = input.indexOf('<', cursor);
      if (lt < 0) {
        out.write(input.substring(cursor));
        break;
      }
      if (lt > cursor) out.write(input.substring(cursor, lt));
      final next = _stripTagAt(input, lt, out, keepImg: keepImg);
      if (next < 0) {
        // 不是完整标签：保留 `<` 本身，继续扫描后面的文本。
        out.write('<');
        cursor = lt + 1;
      } else {
        cursor = next;
      }
    }
    return out.toString();
  }

  /// 尝试把 `s[start] == '<'` 处开始的标签消费掉；返回下一个游标位置。
  /// 返回 `-1` 表示该 `<` 不是完整标签，按纯文本保留。
  static int _stripTagAt(
    String s,
    int start,
    StringBuffer out, {
    required bool keepImg,
  }) {
    if (start + 1 >= s.length) return -1;
    final c1 = s.codeUnitAt(start + 1);

    // 注释 <!-- ... -->：整段删除。
    if (c1 == _bang && s.startsWith('<!--', start)) {
      final end = s.indexOf('-->', start + 4);
      if (end < 0) return -1; // 未闭合注释按文本保留，不吞正文。
      return end + 3;
    }
    // CDATA 段：内容视为文本保留。
    if (c1 == _bang && s.startsWith('<![CDATA[', start)) {
      final end = s.indexOf(']]>', start + 9);
      if (end < 0) return -1;
      out.write(s.substring(start + 9, end));
      return end + 3;
    }
    // <!DOCTYPE ...> / <?xml ...?> 之类声明：整段删除。
    if (c1 == _bang || c1 == _question) {
      final end = _findTagEnd(s, start + 2);
      if (end < 0) return -1;
      return end + 1;
    }

    final closing = c1 == _slash;
    final nameStart = closing ? start + 2 : start + 1;
    final nameEnd = _readTagName(s, nameStart);
    if (nameEnd == null || nameEnd >= s.length) return -1;
    final boundary = s.codeUnitAt(nameEnd);
    if (boundary != _gt &&
        boundary != _slash &&
        !_isHtmlWhitespace(boundary)) {
      return -1;
    }
    final end = _findTagEnd(s, nameEnd);
    if (end < 0) return -1;
    final name = s.substring(nameStart, nameEnd).toLowerCase();
    if (_blockTags.contains(name)) {
      // 块级标签（含 h1-h6、article、dd/dl 等）：替换为分段换行。
      out.write('\n');
    } else if (keepImg && !closing && name == 'img') {
      // keepImg：`<img ...>` 原样保留（大小写不敏感地识别 img）。
      out.write(s.substring(start, end + 1));
    }
    // 其余开/闭标签直接丢弃（闭合标签、内联标签、未知标签）。
    return end + 1;
  }

  /// 读取标签名（字母起头，允许数字、`-`、`:`）；返回名字结束索引。
  /// 不是合法标签名起点时返回 `null`。
  static int? _readTagName(String s, int start) {
    if (start >= s.length || !_isAsciiLetter(s.codeUnitAt(start))) {
      return null;
    }
    var k = start + 1;
    while (k < s.length) {
      final c = s.codeUnitAt(k);
      if (_isAsciiLetter(c) || _isAsciiDigit(c) || c == _hyphen || c == _colon) {
        k++;
      } else {
        break;
      }
    }
    return k;
  }

  /// 从 [from] 起找标签的结束 `>`，跳过引号内的 `>`（属性值里的 `>`）。
  /// 找不到返回 `-1`。
  static int _findTagEnd(String s, int from) {
    int? quote;
    for (var k = from; k < s.length; k++) {
      final c = s.codeUnitAt(k);
      if (quote != null) {
        if (c == quote) quote = null;
      } else if (c == _quoteDouble || c == _quoteSingle) {
        quote = c;
      } else if (c == _gt) {
        return k;
      }
    }
    return -1;
  }

  // ---------------------------------------------------------------------
  // looksLikeHtml 的严格判定（属性语法校验，避免误判纯文本比较式）
  // ---------------------------------------------------------------------

  static bool _looksLikeTagAt(String s, int start) {
    if (start + 1 >= s.length) return false;
    final c1 = s.codeUnitAt(start + 1);
    if (c1 == _bang) {
      if (s.startsWith('<!--', start)) {
        return s.indexOf('-->', start + 4) >= 0;
      }
      return _findTagEnd(s, start + 2) >= 0;
    }
    if (c1 == _question) {
      return _findTagEnd(s, start + 2) >= 0;
    }
    final closing = c1 == _slash;
    final nameStart = closing ? start + 2 : start + 1;
    final nameEnd = _readTagName(s, nameStart);
    if (nameEnd == null || nameEnd >= s.length) return false;
    final boundary = s.codeUnitAt(nameEnd);
    if (boundary != _gt &&
        boundary != _slash &&
        !_isHtmlWhitespace(boundary)) {
      return false;
    }
    final end = _findTagEnd(s, nameEnd);
    if (end < 0) return false;
    if (closing) return true; // 闭合标签本身即 HTML 证据。
    return _hasValidAttributes(s, nameEnd, end);
  }

  /// 粗粒度校验起始标签 [from, end) 的属性部分是否像 HTML 属性语法。
  /// `a<b && c>d` 的 `<b && c>` 会因为 `&&` 不是属性名而被判否。
  static bool _hasValidAttributes(String s, int from, int end) {
    var k = from;
    while (k < end) {
      while (k < end && _isHtmlWhitespace(s.codeUnitAt(k))) {
        k++;
      }
      if (k >= end) break;
      final c = s.codeUnitAt(k);
      if (c == _slash) {
        k++;
        continue;
      }
      if (!_isAttrNameStart(c)) return false;
      k++;
      while (k < end && _isAttrNameChar(s.codeUnitAt(k))) {
        k++;
      }
      while (k < end && _isHtmlWhitespace(s.codeUnitAt(k))) {
        k++;
      }
      if (k < end && s.codeUnitAt(k) == _equals) {
        k++;
        while (k < end && _isHtmlWhitespace(s.codeUnitAt(k))) {
          k++;
        }
        if (k >= end) return false;
        final quote = s.codeUnitAt(k);
        if (quote == _quoteDouble || quote == _quoteSingle) {
          final close = s.indexOf(String.fromCharCode(quote), k + 1);
          if (close < 0 || close > end) return false;
          k = close + 1;
        } else {
          final valueStart = k;
          while (k < end && !_isHtmlWhitespace(s.codeUnitAt(k))) {
            k++;
          }
          if (k == valueStart) return false;
        }
      }
    }
    return true;
  }

  // ---------------------------------------------------------------------
  // 实体解码（单次扫描，不重复解码）
  // ---------------------------------------------------------------------

  static String _decodeEntities(String input) {
    final out = StringBuffer();
    var cursor = 0;
    while (cursor < input.length) {
      final amp = input.indexOf('&', cursor);
      if (amp < 0) {
        out.write(input.substring(cursor));
        break;
      }
      if (amp > cursor) out.write(input.substring(cursor, amp));
      final semi = input.indexOf(';', amp + 1);
      final length = semi < 0 ? -1 : semi - amp - 1;
      final decoded = (length > 0 && length <= _maxEntityNameLength)
          ? _decodeEntityBody(input.substring(amp + 1, semi))
          : null;
      if (decoded != null) {
        out.write(decoded);
        cursor = semi + 1;
      } else {
        // 不是已知实体：原样输出 `&`，从下一个字符继续（不吞文本）。
        out.write('&');
        cursor = amp + 1;
      }
    }
    return out.toString();
  }

  /// 解码单个实体名（`&` 与 `;` 之间那截）；无法识别返回 `null`。
  /// 命名实体按大小写不敏感查表（宽松，兼容 `&AMP;` 等写法）。
  static String? _decodeEntityBody(String body) {
    if (body.isEmpty) return null;
    if (body.codeUnitAt(0) == _hash) {
      if (body.length < 2) return null;
      final hex = body.codeUnitAt(1) == _x || body.codeUnitAt(1) == _capitalX;
      final digits = hex ? body.substring(2) : body.substring(1);
      if (digits.isEmpty || digits.length > 8) return null;
      final codePoint = int.tryParse(digits, radix: hex ? 16 : 10);
      if (codePoint == null || codePoint <= 0 || codePoint > 0x10FFFF) {
        return null;
      }
      if (codePoint >= 0xD800 && codePoint <= 0xDFFF) return null; // 代理区
      if (_invisibleCodePoints.contains(codePoint)) return '';
      if (codePoint == 0xA0) return ' '; // &nbsp; 的数字写法
      return String.fromCharCode(codePoint);
    }
    return _namedEntities[body.toLowerCase()];
  }

  // ---------------------------------------------------------------------
  // 常量与字符判断
  // ---------------------------------------------------------------------

  /// 块级标签：替换为分段换行。Legado 基线为
  /// `div/p/br/hr/h1-h6/article/dd/dl`，这里是其超集（补充常见块级与表格
  /// 标签）；不包含 `a/span/b/i/em/strong` 等内联标签。
  static const Set<String> _blockTags = <String>{
    'address',
    'article',
    'aside',
    'blockquote',
    'br',
    'dd',
    'div',
    'dl',
    'dt',
    'figcaption',
    'figure',
    'footer',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'header',
    'hr',
    'li',
    'main',
    'nav',
    'ol',
    'p',
    'pre',
    'section',
    'table',
    'tbody',
    'td',
    'tfoot',
    'th',
    'thead',
    'tr',
    'ul',
  };

  /// 需要替换成普通空格的空白实体（折叠前处理）。
  static final RegExp _spaceEntities = RegExp(
    r'&(?:nbsp|ensp|emsp);',
    caseSensitive: false,
  );

  /// 不可见实体：直接移除（细空格、零宽连接符、软连字符等）。
  static final RegExp _invisibleEntities = RegExp(
    r'&(?:thinsp|zwnj|zwj|lrm|rlm|shy);',
    caseSensitive: false,
  );

  /// 原始不可见字符（零宽空格、零宽连接/非连接符、方向标记、BOM 等）。
  static final RegExp _invisibleChars = RegExp(
    '[\u200b\u200c\u200d\u200e\u200f\u2060\ufeff]',
  );

  /// `\s*\n+\s*` → `\n`：折叠连续换行与行首尾空白。
  static final RegExp _blankLineRuns = RegExp(r'\s*\n+\s*');

  /// 不可见 Unicode 标量（数字实体写法）。
  static const Set<int> _invisibleCodePoints = <int>{
    0x00AD, // soft hyphen
    0x200B, // zero width space
    0x200C, // zero width non-joiner
    0x200D, // zero width joiner
    0x200E, // left-to-right mark
    0x200F, // right-to-left mark
    0x2060, // word joiner
    0xFEFF, // zero width no-break space / BOM
  };

  /// 命名实体表（HTML4 常用子集，键统一小写）。未列出的实体保留原样，
  /// 与 Legado 使用 `StringEscapeUtils.unescapeHtml4` 时失败即原样保留的
  /// 行为一致（不猜测、不吞字）。
  static const Map<String, String> _namedEntities = <String, String>{
    'amp': '&',
    'lt': '<',
    'gt': '>',
    'quot': '"',
    'apos': '\'',
    'nbsp': ' ',
    'ensp': ' ',
    'emsp': ' ',
    'thinsp': '',
    'zwnj': '',
    'zwj': '',
    'lrm': '',
    'rlm': '',
    'shy': '',
    'copy': '©',
    'reg': '®',
    'trade': '™',
    'hellip': '…',
    'mdash': '—',
    'ndash': '–',
    'minus': '−',
    'lsquo': '‘',
    'rsquo': '’',
    'sbquo': '‚',
    'ldquo': '“',
    'rdquo': '”',
    'bdquo': '„',
    'lsaquo': '‹',
    'rsaquo': '›',
    'middot': '·',
    'bull': '•',
    'times': '×',
    'divide': '÷',
    'plusmn': '±',
    'deg': '°',
    'sect': '§',
    'para': '¶',
    'laquo': '«',
    'raquo': '»',
    'yen': '¥',
    'pound': '£',
    'euro': '€',
    'cent': '¢',
    'frac12': '½',
    'frac14': '¼',
    'frac34': '¾',
    'frac13': '⅓',
    'sup2': '²',
    'sup3': '³',
    'permil': '‰',
    'micro': 'µ',
    'prime': '′',
  };

  /// 实体名（`&` 与 `;` 之间）允许的最大长度；超过即视为普通文本。
  static const int _maxEntityNameLength = 12;

  static const int _gt = 0x3E;
  static const int _slash = 0x2F;
  static const int _bang = 0x21;
  static const int _question = 0x3F;
  static const int _equals = 0x3D;
  static const int _quoteDouble = 0x22;
  static const int _quoteSingle = 0x27;
  static const int _hyphen = 0x2D;
  static const int _colon = 0x3A;
  static const int _hash = 0x23;
  static const int _x = 0x78;
  static const int _capitalX = 0x58;
  static const int _underscore = 0x5F;
  static const int _dot = 0x2E;

  static bool _isAsciiLetter(int c) =>
      (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);

  static bool _isAsciiDigit(int c) => c >= 0x30 && c <= 0x39;

  static bool _isHtmlWhitespace(int c) =>
      c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C;

  static bool _isAttrNameStart(int c) =>
      _isAsciiLetter(c) || c == _underscore || c == _colon;

  static bool _isAttrNameChar(int c) =>
      _isAsciiLetter(c) ||
      _isAsciiDigit(c) ||
      c == _underscore ||
      c == _colon ||
      c == _hyphen ||
      c == _dot;
}
