/// `org.jsoup.Jsoup` 全局桥的最小可用子集。
///
/// 只提供书源脚本常见用法所需的成员，全部是同步闭包，只对调用方传入的
/// HTML 文本做本地解析与选择器匹配：不发起任何 IO/网络、不执行任何 JS、
/// 不递归调用求值器、不暴露原生 DOM 对象或可变容器（JS 侧只能看到包装
/// 对象的方法，底层 `dom.Element` 只存在于内部槽中）。
///
/// 入口：[buildJsJsoupBridge] 返回 `org` 全局对象（`JSObject`），调用方在
/// 显式开启时才注入（见 `JsInterpreterEvaluator.enableJsoup`），默认注入表
/// 保持不变。
///
/// 暴露的成员：
/// - `org.jsoup.Jsoup.parse(html)` → Document 包装对象；
/// - Document 包装：`select(css)`（→ Elements）、`selectFirst(css)`（→ Element
///   或 null）、`text()`、`attr(name)`（恒为空字符串）、`hasClass(class)`（恒
///   false）、`nextElementSibling()`（恒 null）、`equals(other)`；
/// - Element 包装：`select(css)`（→ Elements）、`selectFirst(css)`（→ Element
///   或 null）、`text()`、`ownText()`（只取直接文本节点）、`attr(name)`（缺失
///   返回空字符串）、`hasAttr(name)`、`hasClass(class)`、`tagName()`（小写标签
///   名）、`id()`（缺失返回空字符串）、`children()`（直接子元素，→ Elements）、
///   `nextElementSibling()`（无则 null）、`html()` / `outerHtml()`（见下方语
///   义）、`equals(other)`；
/// - Elements 集合包装：`size()`、`get(index)`（越界返回 null）、`first()` /
///   `last()`（空集合返回 null）、`length` 属性与数字索引 `A[i]`（越界 / 负索
///   引得到 undefined）、`select(css)`（对各元素的后代做 CSS 选择，返回新的
///   Elements 包装）、`selectFirst(css)`（→ 首个匹配 Element 或 null）、
///   `html()` / `outerHtml()`、`toArray()`（每次调用新建的 JS 数组，元素与
///   `get(i)` 同为 Element 包装）、`text()`、`eachText()`（各元素文本的 JS 数
///   组，跳过空文本）、`attr(name)`、`eachAttr(name)`（各元素属性值的 JS 数
///   组，缺失为空字符串）、`hasAttr(name)`、`hasClass(class)`、`equals(other)`。
///   所有成员方法不可枚举，数值索引可枚举，因此 `for..in` 只枚举数字索引
///   `"0"`…`"n-1"`。
///
/// 复用入口：[buildJsoupElementsObject] 把已解析的 `dom.Element` 列表包装为
/// 同样的 Elements 对象，供 `java.getElement` 等本地文档桥共用同一套只读
/// 包装（不重复实现包装逻辑，也不暴露底层节点）。
///
/// `html()` 与 `outerHtml()` 的取值口径：Element 返回底层
/// `dom.Element.outerHtml`（与本仓库 `CssRule` 把 `html` 字段取 outerHtml 的
/// 既有语义一致）；Elements 把各元素的 outerHtml 以换行 `\n` 连接（空集合返回
/// 空字符串）。**与 Jsoup 的 `Element.html()`（innerHtml）不同**，此处选择
/// outerHtml 并锁定；`outerHtml()` 与 `html()` 同口径。
///
/// 包装对象不做身份缓存：每次调用都新建包装，`equals` 比较的是底层 DOM 节点
/// 引用（同一解析文档内同一节点实例相同），因此
/// `container.select('a').get(j).equals(link)` 这类写法成立。
/// 底层 HTML 解析结果按内容走 [HtmlDocumentCache] 的 LRU，两次 `Jsoup.parse`
/// 可能复用同一个 `dom.Document`；为保持上述身份语义，每次 `Jsoup.parse`
/// 仍分配独立的解析标识，`equals` 只在同一次 `parse` 内成立（两次 `parse`
/// 得到的文档互不相等）。
///
/// 防护与容错：
/// - HTML 长度上限 [jsJsoupMaxHtmlLength]（2 MiB），超限按码元安全边界截断后
///   解析（不切断 UTF-16 代理对）；
/// - 选择结果上限 [jsJsoupMaxSelectResults]（5000），超限只保留前 N 个；
/// - 非字符串实参按空处理，解析/选择器异常与未实现的选择器一律吞掉并返回空
///   集合、空字符串或 null，不让脚本因桥内部异常而崩溃。
library;

import 'package:html/dom.dart' as dom;
import 'package:js_interpreter/js_interpreter.dart';

import 'html_document_cache.dart';

/// 单次 `Jsoup.parse(html)` 接受的 HTML 最大字符数（2 MiB 量级）。
const int jsJsoupMaxHtmlLength = 2 * 1024 * 1024;

/// 单次 `select(css)` 返回的元素最大个数。
const int jsJsoupMaxSelectResults = 5000;

/// 包装对象内部槽名：底层 `dom.Element` / `dom.Document` / 元素列表 / 解析标识。
const String _slotElement = 'jsoupElement';
const String _slotDocument = 'jsoupDocument';
const String _slotElements = 'jsoupElements';
const String _slotParseToken = 'jsoupParseToken';

/// `org.jsoup.Jsoup` 桥：按调用参数构造包装对象。
class JsJsoupBridge {
  JsJsoupBridge({
    this.maxHtmlLength = jsJsoupMaxHtmlLength,
    this.maxSelectResults = jsJsoupMaxSelectResults,
  });

  /// HTML 字符上限，超限截断。
  final int maxHtmlLength;

  /// 选择结果个数上限，超限截断。
  final int maxSelectResults;

  /// 构造 `org` 全局对象：`org.jsoup.Jsoup.parse(html)`。
  JSObject buildGlobal() {
    final jsoupClass = JSValueFactory.object();
    _defineMethod(jsoupClass, 'parse', 1, _parse);
    final jsoup = JSValueFactory.object();
    jsoup.setProperty('Jsoup', jsoupClass);
    final org = JSValueFactory.object();
    org.setProperty('jsoup', jsoup);
    return org;
  }

  /// 把已解析的 [elements] 包装为 Elements 对象，供本地文档桥复用。
  ///
  /// 每次调用使用独立解析标识（[parseToken] 可传入调用方持有的标识）；
  /// 与 [buildGlobal] 的 `select` 结果共享同一套 `size` / `get` / `select` /
  /// `text` / 数字索引等只读包装，不暴露底层 `dom.Element`。
  JSObject buildElementsObject(
    List<dom.Element> elements, {
    Object? parseToken,
  }) => _elementsObject(elements, parseToken ?? Object());

  JSValue _parse(List<JSValue> args) {
    final html = _stringArg(args) ?? '';
    final clipped = _truncate(html, maxHtmlLength);
    // 每次 parse 独立的解析标识：底层文档可能来自 LRU 缓存，用它维持
    // 「两次 parse 得到的文档互不相等」的身份语义。
    final parseToken = Object();
    dom.Document document;
    try {
      document = HtmlDocumentCache.parse(clipped);
    } catch (_) {
      // 解析异常不向脚本抛出：退回空文档，后续 select 得到空集合。
      document = HtmlDocumentCache.parse('');
    }
    return _documentObject(document, parseToken);
  }

  /// Document 包装：选择器作用于整篇文档，`attr` / `hasClass` 恒为空。
  JSObject _documentObject(dom.Document document, Object parseToken) {
    final object = JSValueFactory.object();
    object.setInternalSlot(_slotDocument, document);
    object.setInternalSlot(_slotParseToken, parseToken);
    _defineMethod(object, 'select', 1, (args) {
      final css = _stringArg(args);
      if (css == null) {
        return _elementsObject(const <dom.Element>[], parseToken);
      }
      List<dom.Element> found;
      try {
        found = document.querySelectorAll(css);
      } catch (_) {
        // 选择器非法或解释器未实现：按无匹配处理。
        found = const <dom.Element>[];
      }
      return _elementsObject(found, parseToken);
    });
    _defineMethod(object, 'selectFirst', 1, (args) {
      final css = _stringArg(args);
      if (css == null) return JSValueFactory.nullValue();
      dom.Element? found;
      try {
        found = document.querySelector(css);
      } catch (_) {
        found = null;
      }
      return found == null
          ? JSValueFactory.nullValue()
          : _elementObject(found, parseToken);
    });
    _defineMethod(
      object,
      'text',
      0,
      (args) => JSValueFactory.string(_documentText(document)),
    );
    _defineMethod(object, 'attr', 1, (args) => JSValueFactory.string(''));
    _defineMethod(
      object,
      'hasClass',
      1,
      (args) => JSValueFactory.boolean(false),
    );
    _defineMethod(
      object,
      'nextElementSibling',
      0,
      (args) => JSValueFactory.nullValue(),
    );
    _defineMethod(object, 'equals', 1, (args) {
      final target = _argObjectWithSlot(args, _slotDocument);
      return JSValueFactory.boolean(
        target != null &&
            _hasSameParseToken(target, parseToken) &&
            identical(target.getInternalSlot(_slotDocument), document),
      );
    });
    return object;
  }

  /// Element 包装。
  JSObject _elementObject(dom.Element element, Object parseToken) {
    final object = JSValueFactory.object();
    object.setInternalSlot(_slotElement, element);
    object.setInternalSlot(_slotParseToken, parseToken);
    _defineMethod(object, 'select', 1, (args) {
      final css = _stringArg(args);
      if (css == null) {
        return _elementsObject(const <dom.Element>[], parseToken);
      }
      List<dom.Element> found;
      try {
        found = element.querySelectorAll(css);
      } catch (_) {
        // 选择器非法或解释器未实现：按无匹配处理。
        found = const <dom.Element>[];
      }
      return _elementsObject(found, parseToken);
    });
    _defineMethod(object, 'selectFirst', 1, (args) {
      final css = _stringArg(args);
      if (css == null) return JSValueFactory.nullValue();
      dom.Element? found;
      try {
        found = element.querySelector(css);
      } catch (_) {
        found = null;
      }
      return found == null
          ? JSValueFactory.nullValue()
          : _elementObject(found, parseToken);
    });
    _defineMethod(
      object,
      'text',
      0,
      (args) => JSValueFactory.string(element.text.trim()),
    );
    _defineMethod(object, 'attr', 1, (args) {
      final name = _stringArg(args);
      if (name == null || name.isEmpty) return JSValueFactory.string('');
      final value = element.attributes[name];
      return JSValueFactory.string(value ?? '');
    });
    _defineMethod(object, 'hasClass', 1, (args) {
      final name = _stringArg(args);
      if (name == null || name.isEmpty) return JSValueFactory.boolean(false);
      return JSValueFactory.boolean(element.classes.contains(name));
    });
    _defineMethod(object, 'nextElementSibling', 0, (args) {
      final next = element.nextElementSibling;
      return next == null
          ? JSValueFactory.nullValue()
          : _elementObject(next, parseToken);
    });
    _defineMethod(
      object,
      'html',
      0,
      (args) => JSValueFactory.string(element.outerHtml),
    );
    _defineMethod(
      object,
      'ownText',
      0,
      (args) => JSValueFactory.string(_elementOwnText(element)),
    );
    _defineMethod(
      object,
      'outerHtml',
      0,
      (args) => JSValueFactory.string(element.outerHtml),
    );
    _defineMethod(object, 'hasAttr', 1, (args) {
      final name = _stringArg(args);
      if (name == null || name.isEmpty) return JSValueFactory.boolean(false);
      return JSValueFactory.boolean(element.attributes.containsKey(name));
    });
    _defineMethod(
      object,
      'tagName',
      0,
      // 与 Jsoup 一致返回小写标签名。
      (args) => JSValueFactory.string(
        (element.localName ?? '').toLowerCase(),
      ),
    );
    _defineMethod(
      object,
      'id',
      0,
      (args) => JSValueFactory.string(element.id),
    );
    _defineMethod(
      object,
      'children',
      0,
      // 直接子元素，返回新的 Elements 包装。
      (args) => _elementsObject(element.children, parseToken),
    );
    _defineMethod(object, 'equals', 1, (args) {
      final target = _argObjectWithSlot(args, _slotElement);
      return JSValueFactory.boolean(
        target != null &&
            _hasSameParseToken(target, parseToken) &&
            identical(target.getInternalSlot(_slotElement), element),
      );
    });
    return object;
  }

  /// Elements 集合包装：只读，元素个数受 [maxSelectResults] 限制。
  JSObject _elementsObject(List<dom.Element> elements, Object parseToken) {
    final capped = elements.length > maxSelectResults
        ? elements.sublist(0, maxSelectResults)
        : elements;
    final list = List<dom.Element>.unmodifiable(capped);
    final object = JSValueFactory.object();
    object.setInternalSlot(_slotElements, list);
    object.setInternalSlot(_slotParseToken, parseToken);
    _defineMethod(
      object,
      'size',
      0,
      (args) => JSValueFactory.number(list.length.toDouble()),
    );
    _defineMethod(object, 'get', 1, (args) {
      final index = _intArg(args);
      if (index == null || index < 0 || index >= list.length) {
        return JSValueFactory.nullValue();
      }
      return _elementObject(list[index], parseToken);
    });
    _defineMethod(object, 'first', 0, (args) {
      if (list.isEmpty) return JSValueFactory.nullValue();
      return _elementObject(list.first, parseToken);
    });
    _defineMethod(object, 'last', 0, (args) {
      if (list.isEmpty) return JSValueFactory.nullValue();
      return _elementObject(list.last, parseToken);
    });
    _defineMethod(object, 'select', 1, (args) {
      final css = _stringArg(args);
      if (css == null || css.trim().isEmpty) {
        return _elementsObject(const <dom.Element>[], parseToken);
      }
      final found = <dom.Element>[];
      final seen = Set<dom.Element>.identity();
      for (final element in list) {
        List<dom.Element> children;
        try {
          children = element.querySelectorAll(css);
        } catch (_) {
          // 选择器非法或解释器未实现：按无匹配处理。
          children = const <dom.Element>[];
        }
        for (final child in children) {
          if (seen.add(child)) found.add(child);
        }
      }
      return _elementsObject(found, parseToken);
    });
    _defineMethod(object, 'selectFirst', 1, (args) {
      final css = _stringArg(args);
      if (css == null || css.trim().isEmpty) {
        return JSValueFactory.nullValue();
      }
      for (final element in list) {
        dom.Element? found;
        try {
          found = element.querySelector(css);
        } catch (_) {
          // 选择器非法或解释器未实现：按无匹配处理。
          found = null;
        }
        if (found != null) return _elementObject(found, parseToken);
      }
      return JSValueFactory.nullValue();
    });
    _defineMethod(object, 'html', 0, (args) {
      final parts = <String>[];
      for (final element in list) {
        parts.add(element.outerHtml);
      }
      return JSValueFactory.string(parts.join('\n'));
    });
    _defineMethod(
      object,
      'outerHtml',
      0,
      (args) => JSValueFactory.string(
        list.map((element) => element.outerHtml).join('\n'),
      ),
    );
    _defineMethod(
      object,
      'toArray',
      0,
      (args) => JSValueFactory.array(<JSValue>[
        for (final element in list) _elementObject(element, parseToken),
      ]),
    );
    _defineMethod(object, 'text', 0, (args) {
      final parts = <String>[];
      for (final element in list) {
        final text = element.text.trim();
        if (text.isNotEmpty) parts.add(text);
      }
      return JSValueFactory.string(parts.join(' '));
    });
    _defineMethod(object, 'eachText', 0, (args) {
      final texts = <JSValue>[];
      for (final element in list) {
        final text = element.text.trim();
        if (text.isNotEmpty) texts.add(JSValueFactory.string(text));
      }
      return JSValueFactory.array(texts);
    });
    _defineMethod(object, 'attr', 1, (args) {
      final name = _stringArg(args);
      if (name == null || name.isEmpty || list.isEmpty) {
        return JSValueFactory.string('');
      }
      return JSValueFactory.string(list.first.attributes[name] ?? '');
    });
    _defineMethod(object, 'eachAttr', 1, (args) {
      final name = _stringArg(args);
      if (name == null) return JSValueFactory.array(<JSValue>[]);
      return JSValueFactory.array(<JSValue>[
        for (final element in list)
          JSValueFactory.string(element.attributes[name] ?? ''),
      ]);
    });
    _defineMethod(object, 'hasClass', 1, (args) {
      final name = _stringArg(args);
      if (name == null || name.isEmpty) return JSValueFactory.boolean(false);
      for (final element in list) {
        if (element.classes.contains(name)) {
          return JSValueFactory.boolean(true);
        }
      }
      return JSValueFactory.boolean(false);
    });
    _defineMethod(object, 'hasAttr', 1, (args) {
      final name = _stringArg(args);
      if (name == null || name.isEmpty) return JSValueFactory.boolean(false);
      for (final element in list) {
        if (element.attributes.containsKey(name)) {
          return JSValueFactory.boolean(true);
        }
      }
      return JSValueFactory.boolean(false);
    });
    _defineMethod(object, 'equals', 1, (args) {
      final target = _argObjectWithSlot(args, _slotElements);
      if (target == null || !_hasSameParseToken(target, parseToken)) {
        return JSValueFactory.boolean(false);
      }
      final other = target.getInternalSlot(_slotElements);
      if (other is! List<dom.Element> || other.length != list.length) {
        return JSValueFactory.boolean(false);
      }
      for (var i = 0; i < list.length; i++) {
        if (!identical(other[i], list[i])) {
          return JSValueFactory.boolean(false);
        }
      }
      return JSValueFactory.boolean(true);
    });
    // 数字索引与 `length`：对齐 JS Array-like 语义，使 `A[i]` / `A.length`
    // 可用。索引属性用 getter 按需构造 Element 包装（与 `get(i)` 一样不缓存
    // 包装身份），不在 select 时预先分配全部元素包装；索引可枚举（供
    // `for..in` 只枚举下标），`length` 不可枚举。
    for (var i = 0; i < list.length; i++) {
      final index = i;
      object.defineProperty(
        '$index',
        PropertyDescriptor(
          getter: JSNativeFunction(
            functionName: 'jsoupElementsItem',
            expectedArgs: 0,
            nativeImpl: (args) => _elementObject(list[index], parseToken),
          ),
          enumerable: true,
          configurable: false,
        ),
      );
    }
    object.defineProperty(
      'length',
      PropertyDescriptor(
        value: JSValueFactory.number(list.length.toDouble()),
        writable: false,
        enumerable: false,
        configurable: false,
      ),
    );
    return object;
  }

  /// 目标包装对象是否来自同一次 `Jsoup.parse` 调用。
  static bool _hasSameParseToken(JSObject target, Object parseToken) =>
      identical(target.getInternalSlot(_slotParseToken), parseToken);

  /// 以不可覆写、不可删除、不可枚举的方式定义成员方法。
  ///
  /// 不可枚举使 `for..in` 不会枚举到方法名；Elements 只额外暴露可枚举的
  /// 数字索引属性。
  static void _defineMethod(
    JSObject object,
    String name,
    int expectedArgs,
    NativeFunction impl,
  ) {
    object.defineProperty(
      name,
      PropertyDescriptor(
        value: JSNativeFunction(
          functionName: name,
          expectedArgs: expectedArgs,
          nativeImpl: impl,
        ),
        writable: false,
        enumerable: false,
        configurable: false,
      ),
    );
  }
}

/// 构造 `org` 全局对象（`org.jsoup.Jsoup.parse`）。
///
/// 只有显式开启 `JsInterpreterEvaluator.enableJsoup` 时才注入，默认注入表
/// 不变。
JSObject buildJsJsoupBridge({
  int maxHtmlLength = jsJsoupMaxHtmlLength,
  int maxSelectResults = jsJsoupMaxSelectResults,
}) => JsJsoupBridge(
  maxHtmlLength: maxHtmlLength,
  maxSelectResults: maxSelectResults,
).buildGlobal();

/// 构造 Elements 包装对象（复用 [JsJsoupBridge] 的只读包装）。
///
/// 供本地文档桥（如 `java.getElement`）把已解析的元素列表交给脚本；只暴露
/// 包装对象方法（`size` / `get` / `select` / `text` / 数字索引等），不暴露
/// 底层 `dom.Element`。
JSObject buildJsoupElementsObject(
  List<dom.Element> elements, {
  int maxSelectResults = jsJsoupMaxSelectResults,
}) => JsJsoupBridge(
  maxSelectResults: maxSelectResults,
).buildElementsObject(elements);

/// Document 的 `text()`：正文元素（无 body 时退回根元素）的文本，去首尾空白。
String _documentText(dom.Document document) {
  final root = document.body ?? document.documentElement;
  if (root == null) return '';
  return root.text.trim();
}

/// Element 的 `ownText()`：只取直接文本节点（不含子元素文本），去首尾空白。
String _elementOwnText(dom.Element element) {
  final buffer = StringBuffer();
  for (final node in element.nodes) {
    if (node is dom.Text) buffer.write(node.data);
  }
  return buffer.toString().trim();
}

/// 取第一个字符串实参；对象实参视为解释器可能前置的 this 绑定并跳过，
/// 其它类型实参视为非法（返回 null）。
String? _stringArg(List<JSValue> args) {
  for (final arg in args) {
    if (arg is JSString) return arg.value;
    if (arg is JSObject) continue;
    if (arg.isUndefined || arg.isNull) continue;
    return null;
  }
  return null;
}

/// 取第一个数值实参（`get(index)`）；非数值实参返回 null。
int? _intArg(List<JSValue> args) {
  for (final arg in args) {
    if (arg is JSNumber) {
      final value = arg.value;
      if (value.isNaN || value.isInfinite) return null;
      return value.toInt();
    }
    if (arg is JSObject) continue;
    if (arg.isUndefined || arg.isNull) continue;
    return null;
  }
  return null;
}

/// 取最后一个带指定内部槽的对象实参（`equals(other)`）。
///
/// 取最后一个而非第一个：即使解释器前置了 this 绑定，真正的实参也在末尾，
/// 不会误判成「自己等于自己」。
JSObject? _argObjectWithSlot(List<JSValue> args, String slot) {
  JSObject? found;
  for (final arg in args) {
    if (arg is JSObject && arg.hasInternalSlot(slot)) found = arg;
  }
  return found;
}

/// 按字符上限截断，避免切断 UTF-16 代理对留下孤立码元。
String _truncate(String text, int maxChars) {
  if (text.length <= maxChars) return text;
  var end = maxChars;
  if (end > 0) {
    final unit = text.codeUnitAt(end - 1);
    if (unit >= 0xD800 && unit <= 0xDBFF) end -= 1;
  }
  return text.substring(0, end);
}
