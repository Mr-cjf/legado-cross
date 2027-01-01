import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/browser/browser_bridge.dart';
import 'package:legado_cross/services/browser/browser_models.dart';

void main() {
  group('SNAPSHOT_JS', () {
    test('输出固定快照字段并内联 Dart 侧数量上限', () {
      expect(SNAPSHOT_JS.trimLeft(), startsWith('(function ()'));
      expect(SNAPSHOT_JS.trimRight(), endsWith('})()'));
      for (final marker in <String>[
        'location.href',
        'document.title',
        'document.readyState',
        'document.body',
        "document.querySelectorAll('a[href]')",
        'document.forms',
        'JSON.stringify',
        'forms: forms',
        'links: links',
        'text: text',
      ]) {
        expect(SNAPSHOT_JS, contains(marker), reason: marker);
      }
      expect(
        SNAPSHOT_JS,
        contains('MAX_TEXT = ${BrowserLimits.maxSnapshotChars};'),
      );
      expect(SNAPSHOT_JS, contains('MAX_LINKS = ${BrowserLimits.maxLinks};'));
      expect(SNAPSHOT_JS, contains('MAX_FORMS = ${BrowserLimits.maxForms};'));
      expect(
        SNAPSHOT_JS,
        contains('MAX_FIELDS = ${BrowserLimits.maxFormFields};'),
      );
      // JS 侧固定上限截断（文本/链接/表单/字段/字段长度）会标记 truncated 并回传。
      expect(SNAPSHOT_JS, contains('truncated: truncated'));
      expect(SNAPSHOT_JS, contains('var truncated = false;'));
    });

    test('不读取 cookie / Web Storage / 表单控件值，也不发起网络请求', () {
      final lower = SNAPSHOT_JS.toLowerCase();
      expect(lower.contains('cookie'), isFalse);
      expect(lower.contains('localstorage'), isFalse);
      expect(lower.contains('sessionstorage'), isFalse);
      expect(lower.contains('indexeddb'), isFalse);
      expect(lower.contains('xmlhttprequest'), isFalse);
      expect(lower.contains('fetch('), isFalse);
      expect(RegExp(r'\.value\b').hasMatch(SNAPSHOT_JS), isFalse);
    });

    test('转义正确：正则保留单个反斜杠，无 Dart 插值残留', () {
      expect(SNAPSHOT_JS.contains(r'\s+'), isTrue);
      expect(SNAPSHOT_JS.contains(r'\n'), isTrue);
      expect(SNAPSHOT_JS.contains(r'\t'), isTrue);
      expect(SNAPSHOT_JS.contains(r'\r'), isTrue);
      expect(SNAPSHOT_JS.contains(r'\\s'), isFalse);
      expect(SNAPSHOT_JS.contains(r'$'), isFalse);
    });
  });
}
