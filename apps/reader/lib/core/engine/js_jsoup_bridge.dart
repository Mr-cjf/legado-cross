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
/// - Document / Element 包装：`select(css)`（→ Elements）、
///   `selectFirst(css)`（→ Element 或 null）、`text()`、`attr(name)`（缺失返回
///   空字符串）、`hasClass(class)`、`nextElementSibling()`（无则 null）、
///   `equals(other)`；
/// - Elements 集合包装：`size()`、`get(index)`（越界返回 null）、`text()`、
///   `attr(name)`、`hasClass(class)`、`equals(other)`。
///
/// 包装对象不做身份缓存：每次调用都新建包装，`equals` 比较的是底层 DOM 节点
/// 引用（同一解析文档内同一节点实例相同），因此
/// `container.select('a').get(j).equals(link)` 这类写法成立。
///
/// 防护与容错：
/// - HTML 长度上限 [jsJsoupMaxHtmlLength]（2 MiB），超限按码元安全边界截断后
///   解析（不切断 UTF-16 代理对）；
/// - 选择结果上限 [jsJsoupMaxSelectResults]（5000），超限只保留前 N 个；
/// - 非字符串实参按空处理，解析/选择器异常与未实现的选择器一律吞掉并返回空
///   集合、空字符串或 null，不让脚本因桥内部异常而崩溃。
library;

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:js_interpreter/js_interpreter.dart';

/// 单次 `Jsoup.parse(html)` 接受的 HTML 最大字符数（2 MiB 量级）。
const int jsJsoupMaxHtmlLength = 2 * 1024 * 1024;

/// 单次 `select(css)` 返回的元素最大个数。
const int jsJsoupMaxSelectResults = 5000;

/// 包装对象内部槽名：底层 `dom.Element` / `dom.Document` / 元素列表。
const String _slotElement = 'jsoupElement';
const String _slotDocument = 'jsoupDocument';
const String _slotElements = 'jsoupElements';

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

  JSValue _parse(List<JSValue> args) {
    final html = _stringArg(args) ?? '';
    final clipped = _truncate(html, maxHtmlLength);
    dom.Document document;
    try {
      document = html_parser.parse(clipped);
    } catch (_) {
      // 解析异常不向脚本抛出：退回空文档，后续 select 得到空集合。
      document = html_parser.parse('');
    }
    return _documentObject(document);
  }

  /// Document 包装：选择器作用于整篇文档，`attr` / `hasClass` 恒为空。
  JSObject _documentObject(dom.Document document) {
    final object = JSValueFactory.object();
    object.setInternalSlot(_slotDocument, document);
    _defineMethod(object, 'select', 1, (args) {
      final css = _stringArg(args);
      if (css == null) return _elementsObject(const <dom.Element>[]);
      List<dom.Element> found;
      try {
        found = document.querySelectorAll(css);
      } catch (_) {
        // 选择器非法或解释器未实现：按无匹配处理。
        found = const <dom.Element>[];
      }
      return _elementsObject(found);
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
          : _elementObject(found);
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
      final target = _argObjectWithSlot(args, _slotDocument)
          ?.getInternalSlot(_slotDocument);
      return JSValueFactory.boolean(
        target is dom.Document && identical(target, document),
      );
    });
    return object;
  }

  /// Element 包装。
  JSObject _elementObject(dom.Element element) {
    final object = JSValueFactory.object();
    object.setInternalSlot(_slotElement, element);
    _defineMethod(object, 'select', 1, (args) {
      final css = _stringArg(args);
      if (css == null) return _elementsObject(const <dom.Element>[]);
      List<dom.Element> found;
      try {
        found = element.querySelectorAll(css);
      } catch (_) {
        // 选择器非法或解释器未实现：按无匹配处理。
        found = const <dom.Element>[];
      }
      return _elementsObject(found);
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
          : _elementObject(found);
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
          : _elementObject(next);
    });
    _defineMethod(object, 'equals', 1, (args) {
      final target = _argObjectWithSlot(args, _slotElement)
          ?.getInternalSlot(_slotElement);
      return JSValueFactory.boolean(
        target is dom.Element && identical(target, element),
      );
    });
    return object;
  }

  /// Elements 集合包装：只读，元素个数受 [maxSelectResults] 限制。
  JSObject _elementsObject(List<dom.Element> elements) {
    final capped = elements.length > maxSelectResults
        ? elements.sublist(0, maxSelectResults)
        : elements;
    final list = List<dom.Element>.unmodifiable(capped);
    final object = JSValueFactory.object();
    object.setInternalSlot(_slotElements, list);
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
      return _elementObject(list[index]);
    });
    _defineMethod(object, 'text', 0, (args) {
      final parts = <String>[];
      for (final element in list) {
        final text = element.text.trim();
        if (text.isNotEmpty) parts.add(text);
      }
      return JSValueFactory.string(parts.join(' '));
    });
    _defineMethod(object, 'attr', 1, (args) {
      final name = _stringArg(args);
      if (name == null || name.isEmpty || list.isEmpty) {
        return JSValueFactory.string('');
      }
      return JSValueFactory.string(list.first.attributes[name] ?? '');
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
    _defineMethod(object, 'equals', 1, (args) {
      final other = _argObjectWithSlot(args, _slotElements)
          ?.getInternalSlot(_slotElements);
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
    return object;
  }

  /// 以不可覆写、不可删除、可枚举的方式定义成员方法。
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
        enumerable: true,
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

/// Document 的 `text()`：正文元素（无 body 时退回根元素）的文本，去首尾空白。
String _documentText(dom.Document document) {
  final root = document.body ?? document.documentElement;
  if (root == null) return '';
  return root.text.trim();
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
