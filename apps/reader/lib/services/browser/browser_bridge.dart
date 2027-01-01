/// 浏览器页面桥接脚本：由 UI 层的 WebView 控制器通过 `evaluateJavascript` 执行。
///
/// 约束：
/// - 只读取页面可见文本、标题、表单控件名称/类型与链接；
/// - 不读取 Cookie、Web Storage、也不读取表单控件的 value（避免密码/令牌泄漏）；
/// - 输出固定 JSON 结构，字段与 [BrowserSnapshot] 一致。
library;

import 'browser_models.dart';

/// 采集页面快照的 JS（ES5 语法，返回 JSON 字符串）。
///
/// 文本硬上限、链接/表单数量上限与 Dart 侧 [BrowserLimits] 保持一致；
/// JS 侧因固定上限发生截断时会在结果中标记 `truncated: true`（Dart 侧合并上报）。
// ignore: constant_identifier_names
const String SNAPSHOT_JS = '''
(function () {
  var MAX_TEXT = ${BrowserLimits.maxSnapshotChars};
  var MAX_LINKS = ${BrowserLimits.maxLinks};
  var MAX_FORMS = ${BrowserLimits.maxForms};
  var MAX_FIELDS = ${BrowserLimits.maxFormFields};
  var MAX_LABEL = 120;
  var MAX_HREF = 2048;
  var truncated = false;

  function clean(value, limit) {
    if (value === null || value === undefined) {
      return '';
    }
    var text = String(value).replace(/\\s+/g, ' ').trim();
    if (text.length > limit) {
      truncated = true;
      return text.slice(0, limit);
    }
    return text;
  }

  function attr(node, name) {
    try {
      var value = node.getAttribute(name);
      if (value === null || value === undefined) {
        return '';
      }
      return String(value);
    } catch (error) {
      return '';
    }
  }

  var text = '';
  try {
    var body = document.body;
    if (body) {
      if (typeof body.innerText === 'string') {
        text = body.innerText;
      } else {
        text = body.textContent || '';
      }
    }
  } catch (error) {
    text = '';
  }
  text = String(text || '')
    .replace(/\\r\\n?/g, '\\n')
    .replace(/[ \\t]+\\n/g, '\\n')
    .replace(/\\n{3,}/g, '\\n\\n')
    .trim();
  if (text.length > MAX_TEXT) {
    truncated = true;
    text = text.slice(0, MAX_TEXT);
  }

  var links = [];
  try {
    var anchors = document.querySelectorAll('a[href]');
    for (var i = 0; i < anchors.length; i++) {
      if (links.length >= MAX_LINKS) {
        truncated = true;
        break;
      }
      var anchor = anchors[i];
      var href = clean(anchor.href, MAX_HREF);
      if (!href) {
        continue;
      }
      var linkLabel = attr(anchor, 'aria-label');
      var linkText = clean(anchor.innerText || anchor.textContent || linkLabel, MAX_LABEL);
      links.push({ text: linkText, href: href });
    }
  } catch (error) {
    links = [];
  }

  var forms = [];
  try {
    var formNodes = document.forms || [];
    for (var f = 0; f < formNodes.length; f++) {
      if (forms.length >= MAX_FORMS) {
        truncated = true;
        break;
      }
      var formNode = formNodes[f];
      var fields = [];
      var controls = formNode.querySelectorAll('input, textarea, select');
      for (var c = 0; c < controls.length; c++) {
        if (fields.length >= MAX_FIELDS) {
          truncated = true;
          break;
        }
        var control = controls[c];
        var fieldName = clean(attr(control, 'name') || attr(control, 'id'), 80);
        if (!fieldName) {
          continue;
        }
        var tagName = control.tagName ? String(control.tagName).toLowerCase() : '';
        var fieldType = tagName === 'input'
          ? (clean(attr(control, 'type'), 24) || 'text')
          : tagName;
        fields.push({ name: fieldName, type: fieldType || 'text' });
      }
      forms.push({
        action: clean(attr(formNode, 'action'), MAX_HREF),
        method: clean(attr(formNode, 'method'), 16) || 'get',
        fields: fields
      });
    }
  } catch (error) {
    forms = [];
  }

  return JSON.stringify({
    url: String(location.href || ''),
    title: clean(document.title || '', 512),
    readyState: String(document.readyState || ''),
    text: text,
    forms: forms,
    links: links,
    truncated: truncated
  });
})()
''';
