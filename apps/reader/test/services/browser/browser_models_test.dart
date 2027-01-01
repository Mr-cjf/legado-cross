import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/browser/browser_models.dart';

void main() {
  group('BrowserLimits', () {
    test('固定上限与默认值', () {
      expect(BrowserLimits.maxPending, 20);
      expect(BrowserLimits.defaultMaxChars, 8000);
      expect(BrowserLimits.evalResultMaxBytes, 16 * 1024);
      expect(BrowserLimits.minEvalTimeoutSeconds, 5);
      expect(BrowserLimits.maxEvalTimeoutSeconds, 15);
      expect(
        BrowserLimits.defaultEvalTimeoutSeconds,
        inInclusiveRange(
          BrowserLimits.minEvalTimeoutSeconds,
          BrowserLimits.maxEvalTimeoutSeconds,
        ),
      );
    });

    test('evalJs 超时秒数收敛到 5–15 秒', () {
      expect(BrowserLimits.evalTimeoutSeconds(null), 10);
      expect(BrowserLimits.evalTimeoutSeconds(1), 5);
      expect(BrowserLimits.evalTimeoutSeconds(5), 5);
      expect(BrowserLimits.evalTimeoutSeconds(7), 7);
      expect(BrowserLimits.evalTimeoutSeconds(15), 15);
      expect(BrowserLimits.evalTimeoutSeconds(99), 15);
    });
  });

  group('截断工具', () {
    test('truncateBrowserText 按 rune 截断不切代理对', () {
      expect(truncateBrowserText('😀a中', 2), '😀a');
      expect(truncateBrowserText('😀a中', 10), '😀a中');
      expect(truncateBrowserText('abc', 0), '');
      expect(truncateBrowserText('abc', -1), '');
      expect(truncateBrowserText('', 3), '');
    });

    test('truncateUtf8Text 不超字节上限且保持合法 UTF-8', () {
      final text = '中' * 6000;
      final truncated = truncateUtf8Text(text, 16384);
      expect(utf8.encode(truncated).length, lessThanOrEqualTo(16384));
      expect(utf8.decode(utf8.encode(truncated)), truncated);
      expect(
        truncated.runes.every((rune) => rune == '中'.runes.first),
        isTrue,
      );
      expect(truncateUtf8Text('abc', 16384), 'abc');
      expect(truncateUtf8Text('abc', 0), '');
      final emoji = truncateUtf8Text('😀' * 5, 9);
      expect(emoji, '😀😀');
      expect(utf8.encode(emoji).length, 8);
    });
  });

  group('BrowserSnapshot.limited', () {
    test('截断文本/链接/表单与字段并标记 truncated，不修改原对象', () {
      final original = BrowserSnapshot(
        url: 'https://example.com',
        title: '标题',
        readyState: 'complete',
        text: '😀' * 10,
        links: List<BrowserLink>.generate(
          BrowserLimits.maxLinks + 1,
          (index) => BrowserLink(
            text: 'l$index',
            href: 'https://example.com/$index',
          ),
        ),
        forms: List<BrowserForm>.generate(
          BrowserLimits.maxForms + 1,
          (index) => BrowserForm(
            action: '/f$index',
            fields: List<BrowserFormField>.generate(
              BrowserLimits.maxFormFields + 1,
              (field) => BrowserFormField(name: 'f$field'),
            ),
          ),
        ),
      );
      final limited = original.limited(maxChars: 3);
      expect(limited.text, '😀😀😀');
      expect(limited.truncated, isTrue);
      expect(limited.links, hasLength(BrowserLimits.maxLinks));
      expect(limited.forms, hasLength(BrowserLimits.maxForms));
      expect(limited.forms.first.fields, hasLength(BrowserLimits.maxFormFields));
      expect(limited.url, original.url);
      expect(limited.title, original.title);
      expect(original.text, '😀' * 10);
      expect(original.truncated, isFalse);
      expect(original.links, hasLength(BrowserLimits.maxLinks + 1));
      expect(original.forms, hasLength(BrowserLimits.maxForms + 1));
      expect(
        original.forms.first.fields,
        hasLength(BrowserLimits.maxFormFields + 1),
      );
    });

    test('未超限时返回自身并保留已标记的 truncated', () {
      const snapshot = BrowserSnapshot(
        text: 'short',
        links: <BrowserLink>[
          BrowserLink(text: 'a', href: 'https://example.com'),
        ],
      );
      expect(identical(snapshot.limited(), snapshot), isTrue);
      const already = BrowserSnapshot(text: 'short', truncated: true);
      expect(identical(already.limited(), already), isTrue);
      expect(already.limited().truncated, isTrue);
    });

    test('maxChars<=0 返回空文本并标记截断', () {
      const snapshot = BrowserSnapshot(text: 'abc');
      final limited = snapshot.limited(maxChars: 0);
      expect(limited.text, '');
      expect(limited.truncated, isTrue);
      expect(snapshot.limited(maxChars: -5).text, '');
    });
  });

  group('BrowserSnapshot 解析', () {
    test('从 JSON 字符串解析字段并丢弃未知 cookie 字段', () {
      final jsonText = jsonEncode(<String, Object?>{
        'url': 'https://example.com/book',
        'title': '示例',
        'readyState': 'complete',
        'text': '正文',
        'forms': <Map<String, Object?>>[
          <String, Object?>{
            'action': '/search',
            'method': 'post',
            'fields': <Map<String, Object?>>[
              <String, Object?>{'name': 'q', 'type': 'search'},
              <String, Object?>{'name': 'only-name'},
            ],
          },
        ],
        'links': <Map<String, Object?>>[
          <String, Object?>{
            'text': '下一页',
            'href': 'https://example.com/book?page=2',
          },
        ],
        'cookies': 'sid=top-secret',
        'cookie': 'token=top-secret',
      });
      final snapshot = parseBrowserSnapshot(jsonText);
      expect(snapshot.url, 'https://example.com/book');
      expect(snapshot.title, '示例');
      expect(snapshot.readyState, 'complete');
      expect(snapshot.text, '正文');
      expect(snapshot.truncated, isFalse);
      final form = snapshot.forms.single;
      expect(form.action, '/search');
      expect(form.method, 'post');
      expect(form.fields, hasLength(2));
      expect(form.fields[0].name, 'q');
      expect(form.fields[0].type, 'search');
      expect(form.fields[1].name, 'only-name');
      expect(form.fields[1].type, 'text');
      expect(snapshot.links.single.text, '下一页');
      expect(snapshot.links.single.href, 'https://example.com/book?page=2');

      final output = jsonEncode(snapshot.toJson());
      expect(output.toLowerCase().contains('cookie'), isFalse);
      expect(output.contains('top-secret'), isFalse);
      expect(snapshot.toJson().containsKey('cookies'), isFalse);
      expect(snapshot.toJson().containsKey('cookie'), isFalse);
    });

    test('接受 Map 结果并截断', () {
      final snapshot = parseBrowserSnapshot(
        <String, Object?>{
          'url': 'https://example.com/',
          'text': 'abcdef',
          'forms': <Object?>[
            <Object?, Object?>{
              'action': '/go',
              'fields': <Object?>[
                <Object?, Object?>{'name': 'q', 'type': 'text'},
              ],
            },
          ],
          'links': <Object?>[
            <Object?, Object?>{'text': 'x', 'href': 'https://example.com/x'},
          ],
        },
        maxChars: 3,
      );
      expect(snapshot.text, 'abc');
      expect(snapshot.truncated, isTrue);
      expect(snapshot.forms.single.fields.single.name, 'q');
      expect(snapshot.links.single.href, 'https://example.com/x');
    });

    test('接受双层 JSON 字符串（Android InAppWebView 平台形状）', () {
      final inner = jsonEncode(<String, Object?>{
        'url': 'https://example.com/double',
        'title': '双层',
        'text': '正文',
        'truncated': true,
      });
      final snapshot = parseBrowserSnapshot(jsonEncode(inner));
      expect(snapshot.url, 'https://example.com/double');
      expect(snapshot.title, '双层');
      expect(snapshot.text, '正文');
      // JS 侧因固定上限截断时上报的 truncated 要保留。
      expect(snapshot.truncated, isTrue);
      expect(
        () => parseBrowserSnapshot(jsonEncode('   ')),
        throwsFormatException,
      );
      expect(() => parseBrowserSnapshot(jsonEncode('not-json')), throwsFormatException);
    });

    test('JS 侧上报的 truncated 在未触发 Dart 侧截断时保留', () {
      final snapshot = parseBrowserSnapshot(<String, Object?>{
        'text': 'short',
        'truncated': true,
      });
      expect(snapshot.truncated, isTrue);
      expect(identical(snapshot.limited(maxChars: 100), snapshot), isTrue);
    });

    test('缺失字段使用默认值', () {
      final snapshot = parseBrowserSnapshot(<String, Object?>{});
      expect(snapshot.url, '');
      expect(snapshot.title, '');
      expect(snapshot.readyState, '');
      expect(snapshot.text, '');
      expect(snapshot.forms, isEmpty);
      expect(snapshot.links, isEmpty);
      expect(snapshot.truncated, isFalse);
    });

    test('非法结果或非法字段类型抛 FormatException', () {
      expect(() => parseBrowserSnapshot(''), throwsFormatException);
      expect(() => parseBrowserSnapshot('   '), throwsFormatException);
      expect(() => parseBrowserSnapshot('not-json'), throwsFormatException);
      expect(() => parseBrowserSnapshot(42), throwsFormatException);
      expect(() => parseBrowserSnapshot('[1,2]'), throwsFormatException);
      expect(
        () => parseBrowserSnapshot(<String, Object?>{'text': 5}),
        throwsFormatException,
      );
      expect(
        () => parseBrowserSnapshot(<String, Object?>{'links': 'no'}),
        throwsFormatException,
      );
      expect(
        () => parseBrowserSnapshot(<String, Object?>{'forms': <Object?>[1]}),
        throwsFormatException,
      );
      expect(
        () => parseBrowserSnapshot(<String, Object?>{
          'links': <Object?>[
            <String, Object?>{'href': 1},
          ],
        }),
        throwsFormatException,
      );
      expect(
        () => parseBrowserSnapshot(<String, Object?>{
          'forms': <Object?>[
            <String, Object?>{
              'fields': <Object?>[
                <String, Object?>{'name': 7},
              ],
            },
          ],
        }),
        throwsFormatException,
      );
    });
  });

  group('PendingBrowserRequest', () {
    test('kind 线上字符串固定', () {
      expect(PendingBrowserRequestKind.makeSource.wireValue, 'make_source');
      expect(PendingBrowserRequestKind.ask.wireValue, 'ask');
      expect(
        PendingBrowserRequestKind.parse('make_source'),
        PendingBrowserRequestKind.makeSource,
      );
      expect(PendingBrowserRequestKind.parse('ask'), PendingBrowserRequestKind.ask);
      expect(
        () => PendingBrowserRequestKind.parse('other'),
        throwsFormatException,
      );
      expect(() => PendingBrowserRequestKind.parse(null), throwsFormatException);
      expect(PendingBrowserRequestStatus.parse('claimed'), PendingBrowserRequestStatus.claimed);
      expect(
        () => PendingBrowserRequestStatus.parse('unknown'),
        throwsFormatException,
      );
    });

    test('toJson/fromJson 往返并省略空 selection', () {
      final ts = DateTime.utc(2027, 1, 2, 3, 4, 5);
      final request = PendingBrowserRequest(
        id: 'pending-1',
        kind: PendingBrowserRequestKind.makeSource,
        url: 'https://example.com/book',
        title: '书名',
        text: '页面正文',
        selection: '选中的段落',
        ts: ts,
      );
      final json = request.toJson();
      expect(json['kind'], 'make_source');
      expect(json['status'], 'pending');
      expect(json['ts'], '2027-01-02T03:04:05.000Z');
      expect(json['selection'], '选中的段落');
      expect(json['title'], '书名');
      expect(json['text'], '页面正文');

      final restored = PendingBrowserRequest.fromJson(json);
      expect(restored.id, request.id);
      expect(restored.kind, request.kind);
      expect(restored.url, request.url);
      expect(restored.title, request.title);
      expect(restored.text, request.text);
      expect(restored.selection, request.selection);
      expect(restored.ts, ts);
      expect(restored.status, PendingBrowserRequestStatus.pending);

      final noSelection = PendingBrowserRequest(
        id: 'pending-2',
        kind: PendingBrowserRequestKind.ask,
        url: 'https://example.com',
        ts: ts,
      );
      expect(noSelection.toJson().containsKey('selection'), isFalse);
      final restoredNoSelection = PendingBrowserRequest.fromJson(
        noSelection.toJson(),
      );
      expect(restoredNoSelection.selection, isNull);
      expect(restoredNoSelection.title, '');
      expect(restoredNoSelection.text, '');
      expect(restoredNoSelection.status, PendingBrowserRequestStatus.pending);
    });

    test('copyWith 只变更 status', () {
      final ts = DateTime.utc(2027);
      final request = PendingBrowserRequest(
        id: 'pending-1',
        kind: PendingBrowserRequestKind.ask,
        url: 'https://example.com',
        ts: ts,
      );
      final claimed = request.copyWith(
        status: PendingBrowserRequestStatus.claimed,
      );
      expect(claimed.status, PendingBrowserRequestStatus.claimed);
      expect(request.status, PendingBrowserRequestStatus.pending);
      expect(claimed.id, request.id);
      expect(claimed.url, request.url);
      expect(claimed.ts, request.ts);
      expect(claimed.copyWith().status, PendingBrowserRequestStatus.claimed);
    });

    test('fromJson 缺字段或非法值抛 FormatException', () {
      expect(
        () => PendingBrowserRequest.fromJson(<String, Object?>{}),
        throwsFormatException,
      );
      expect(
        () => PendingBrowserRequest.fromJson(<String, Object?>{
          'id': 'x',
          'kind': 'make_source',
          'url': 'https://example.com',
        }),
        throwsFormatException,
      );
      expect(
        () => PendingBrowserRequest.fromJson(<String, Object?>{
          'id': 'x',
          'kind': 'bad',
          'url': 'https://example.com',
          'ts': '2027-01-01T00:00:00Z',
        }),
        throwsFormatException,
      );
      expect(
        () => PendingBrowserRequest.fromJson(<String, Object?>{
          'id': 'x',
          'kind': 'ask',
          'url': 'https://example.com',
          'ts': 'not-a-time',
        }),
        throwsFormatException,
      );
    });
  });
}
