// 书源能力静态审计器（tool/source_audit/audit.dart）的单元测试。
//
// 只做静态审计，不联网、不执行脚本：fixture 全部是内联的小 JSON。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/source_audit/audit.dart' as audit;

audit.AuditReport _report(Object? json) => audit.auditSource(json);

List<String> _capabilities(audit.AuditReport report) =>
    report.hits.map((h) => h.capability).toList(growable: false);

void main() {
  group('能力命中', () {
    test('loginCheckJs 里的 result.code() 命中', () {
      final report = _report(<String, Object?>{
        'bookSourceName': 'code-src',
        'bookSourceUrl': 'https://example.com',
        'loginCheckJs': 'if (result.code() !== 200) { return; }\nresult;',
      });
      expect(_capabilities(report), contains('result.code()'));
      final hit = report.hits
          .firstWhere((h) => h.capability == 'result.code()');
      expect(hit.fields, <String>['loginCheckJs']);
      expect(hit.status, audit.kStatusSupported);
    });

    test('result.body() 与 result.url() 在 loginCheckJs 命中', () {
      final report = _report(<String, Object?>{
        'bookSourceUrl': 'https://example.com',
        'loginCheckJs': 'var src = result.body();\nvar u = result.url();',
      });
      expect(_capabilities(report), containsAll(<String>[
        'result.body()',
        'result.url()',
      ]));
    });

    test('java.connect 在 exploreUrl 命中且状态为部分', () {
      final report = _report(<String, Object?>{
        'bookSourceUrl': 'https://example.com',
        'exploreUrl': '<js>\nvar html = java.connect(baseUrl + "/so").getBody();\n</js>',
      });
      final hit =
          report.hits.firstWhere((h) => h.capability == 'java.connect');
      expect(hit.fields, <String>['exploreUrl']);
      expect(hit.status, audit.kStatusPartial);
    });

    test('选择器 && 在规则字段命中', () {
      final report = _report(<String, Object?>{
        'bookSourceUrl': 'https://example.com',
        'ruleSearch': <String, Object?>{
          'bookList': '.novel-grid-item&&.other-item',
        },
      });
      final hit = report.hits.firstWhere((h) => h.capability == '&&');
      expect(hit.fields, <String>['ruleSearch.bookList']);
    });

    test('JS 字段里的 && 不误报为选择器组合', () {
      final report = _report(<String, Object?>{
        'bookSourceUrl': 'https://example.com',
        'loginCheckJs': 'if (a && b) { result = result.body(); }',
      });
      expect(_capabilities(report), isNot(contains('&&')));
      expect(_capabilities(report), isNot(contains('||')));
    });

    test('ruleSearch.kind 里 <js> 的 java.getString 走 JS 处理', () {
      final report = _report(<String, Object?>{
        'bookSourceUrl': 'https://example.com',
        'ruleSearch': <String, Object?>{
          'kind': '<js>\nvar href = java.getString("a@href");\nresult;\n</js>',
        },
      });
      // <js> 开头按 JS 处理：不匹配 @text 这类选择器语法。
      expect(_capabilities(report), isNot(contains('@text')));
    });

    test('模板占位 {{page}} / {{book.name}} / {{book.coverUrl}} 命中', () {
      final report = _report(<String, Object?>{
        'bookSourceUrl': 'https://example.com',
        'searchUrl': '/so/{{key}}/{{page}}',
        'ruleBookInfo': <String, Object?>{
          'name': '{{book.name}}',
          'coverUrl': '{{book.coverUrl}}',
        },
      });
      expect(_capabilities(report), containsAll(<String>[
        '{{page}}',
        '{{book.name}}',
        '{{book.coverUrl}}',
      ]));
      final page =
          report.hits.firstWhere((h) => h.capability == '{{page}}');
      expect(page.fields, <String>['searchUrl']);
      expect(page.status, audit.kStatusSupported);
      final name =
          report.hits.firstWhere((h) => h.capability == '{{book.name}}');
      expect(name.fields, <String>['ruleBookInfo.name']);
      expect(name.status, audit.kStatusPartial);
    });

    test('imageStyle FULL 命中，其它取值不命中', () {
      final full = _report(<String, Object?>{
        'bookSourceUrl': 'https://example.com',
        'ruleContent': <String, Object?>{
          'content': '.cartoon@html',
          'imageStyle': 'FULL',
        },
      });
      expect(_capabilities(full), contains('imageStyle FULL'));

      final text = _report(<String, Object?>{
        'bookSourceUrl': 'https://example.com',
        'ruleContent': <String, Object?>{
          'content': '.cartoon@html',
          'imageStyle': 'TEXT',
        },
      });
      expect(_capabilities(text), isNot(contains('imageStyle FULL')));
    });

    test('负索引 / @html / @text / id.xxx / p.1 命中', () {
      final report = _report(<String, Object?>{
        'bookSourceUrl': 'https://example.com',
        'ruleSearch': <String, Object?>{
          'bookList': '.novelContainer[-1]@.novel-grid-item',
        },
        'ruleBookInfo': <String, Object?>{
          'kind': 'p.1@text',
          'lastChapter': 'p.-1@text',
        },
        'ruleToc': <String, Object?>{
          'chapterList': 'id.myList@li@a',
        },
        'ruleContent': <String, Object?>{
          'content': '.cartoon@html||id.art-content@html',
        },
      });
      expect(_capabilities(report), containsAll(<String>[
        '[-1]/[-2]',
        '@html',
        '@text',
        'id.xxx',
        'p.1',
        '||',
      ]));
      final neg = report.hits
          .firstWhere((h) => h.capability == '[-1]/[-2]');
      expect(neg.fields, <String>['ruleSearch.bookList']);
    });

    test('java.startBrowserAwait / java.longToast / cookie.removeCookie / '
        'org.jsoup.Jsoup / JSON.stringify 命中', () {
      final report = _report(<String, Object?>{
        'bookSourceUrl': 'https://example.com',
        'exploreUrl': '<js>\n'
            'java.longToast("刷新");\n'
            'cookie.removeCookie(source.bookSourceUrl);\n'
            'java.startBrowserAwait(baseUrl, "验证");\n'
            'var doc = org.jsoup.Jsoup.parse(java.connect(baseUrl).getBody());\n'
            'return JSON.stringify([{t: doc.select("a").size()}]);\n'
            '</js>',
      });
      expect(_capabilities(report), containsAll(<String>[
        'java.startBrowserAwait',
        'java.longToast',
        'cookie.removeCookie',
        'org.jsoup.Jsoup',
        'JSON.stringify',
        'java.connect',
      ]));
      final jsoup =
          report.hits.firstWhere((h) => h.capability == 'org.jsoup.Jsoup');
      expect(jsoup.status, audit.kStatusPartial);
    });

    test('未命中的能力不出现在 hits 里', () {
      final report = _report(<String, Object?>{
        'bookSourceUrl': 'https://example.com',
        'ruleToc': <String, Object?>{'chapterName': 'text'},
      });
      expect(_capabilities(report), isNot(contains('java.connect')));
      expect(_capabilities(report), isNot(contains('&&')));
    });

    test('非 Map 输入返回空报告', () {
      final report = _report('not-a-map');
      expect(report.hits, isEmpty);
      expect(report.scannedFields, isEmpty);
      expect(report.risk, audit.kRiskNone);
    });
  });

  group('风险汇总', () {
    test('全部命中都是「支持」时汇总为无风险', () {
      final report = _report(<String, Object?>{
        'bookSourceUrl': 'https://example.com',
        'searchUrl': '/so/{{key}}/{{page}}',
        'ruleContent': <String, Object?>{
          'content': 'id.art-content@html',
        },
      });
      expect(
        _capabilities(report),
        containsAll(<String>['{{page}}', 'id.xxx', '@html']),
      );
      expect(report.hits.every((h) => h.status == audit.kStatusSupported),
          isTrue);
      expect(report.risk, audit.kRiskNone);
    });

    test('没有任何命中时汇总为无风险', () {
      final report = _report(<String, Object?>{
        'bookSourceUrl': 'https://example.com',
        'ruleToc': <String, Object?>{'chapterName': 'text'},
      });
      expect(report.hits, isEmpty);
      expect(report.risk, audit.kRiskNone);
    });

    test('有「部分」命中时汇总为需注意', () {
      final report = _report(<String, Object?>{
        'bookSourceUrl': 'https://example.com',
        'exploreUrl': '<js>java.connect(baseUrl);</js>',
      });
      expect(report.risk, audit.kRiskCaution);
    });

    test('countStatus 按状态计数', () {
      final report = _report(<String, Object?>{
        'bookSourceUrl': 'https://example.com',
        'searchUrl': '/so/{{key}}/{{page}}',
        'exploreUrl': '<js>java.connect(baseUrl);</js>',
      });
      expect(report.countStatus(audit.kStatusSupported), 1);
      expect(report.countStatus(audit.kStatusPartial), 1);
      expect(report.countStatus(audit.kStatusUnsupported), 0);
      expect(report.hits.length, 2);
    });
  });

  group('字段收集', () {
    test('只把实际存在的字段记入 scannedFields', () {
      final report = _report(<String, Object?>{
        'bookSourceUrl': 'https://example.com',
        'ruleToc': <String, Object?>{'chapterName': 'text'},
      });
      expect(report.scannedFields, <String>['ruleToc']);
    });

    test('嵌套字段路径按点号拼接', () {
      final report = _report(<String, Object?>{
        'bookSourceUrl': 'https://example.com',
        'ruleBookInfo': <String, Object?>{
          'name': '{{book.name}}',
        },
      });
      final hit =
          report.hits.firstWhere((h) => h.capability == '{{book.name}}');
      expect(hit.fields, <String>['ruleBookInfo.name']);
    });

    test('书源名与地址写入报告', () {
      final report = _report(<String, Object?>{
        'bookSourceName': 'Icu',
        'bookSourceUrl': 'https://example.com',
      });
      expect(report.sourceName, 'Icu');
      expect(report.sourceUrl, 'https://example.com');
    });
  });

  group('报告渲染', () {
    test('文本报告含命中行与汇总行', () {
      final report = _report(<String, Object?>{
        'bookSourceName': 'demo',
        'bookSourceUrl': 'https://example.com',
        'exploreUrl': '<js>java.connect(baseUrl);</js>',
      });
      final text = audit.renderTextReport(report);
      expect(text, contains('书源：demo（https://example.com）'));
      expect(text, contains('[部分] java.connect'));
      expect(text, contains('需注意'));
    });

    test('无命中时文本报告写明「无」', () {
      final report = _report(<String, Object?>{
        'bookSourceUrl': 'https://example.com',
      });
      final text = audit.renderTextReport(report);
      expect(text, contains('命中能力（0）：无'));
      expect(text, contains('无风险'));
    });

    test('JSON 报告结构稳定且可解码', () {
      final report = _report(<String, Object?>{
        'bookSourceName': 'demo',
        'bookSourceUrl': 'https://example.com',
        'ruleSearch': <String, Object?>{'bookList': '.a&&.b'},
      });
      final decoded =
          jsonDecode(audit.renderJsonReport(report)) as Map<String, Object?>;
      expect(decoded['source'], isA<Map<String, Object?>>());
      expect(decoded['scannedFields'], <Object?>['ruleSearch']);
      final summary = decoded['summary']! as Map<String, Object?>;
      expect(summary['risk'], audit.kRiskNone);
      final hits = decoded['hits']! as List<Object?>;
      expect((hits.first! as Map<String, Object?>)['capability'], '&&');
    });
  });

  group('参数解析', () {
    test('--source 与 --json', () {
      final args = audit.parseAuditArgs(<String>[
        '--source',
        '/tmp/x.json',
        '--json',
      ]);
      expect(args.source, '/tmp/x.json');
      expect(args.json, isTrue);
      expect(args.help, isFalse);
    });

    test('--source=path 形态', () {
      final args = audit.parseAuditArgs(<String>['--source=/tmp/x.json']);
      expect(args.source, '/tmp/x.json');
    });

    test('--help', () {
      expect(audit.parseAuditArgs(<String>['--help']).help, isTrue);
    });

    test('--source 缺参数抛 FormatException', () {
      expect(
        () => audit.parseAuditArgs(<String>['--source']),
        throwsA(isA<FormatException>()),
      );
    });

    test('未知参数抛 FormatException', () {
      expect(
        () => audit.parseAuditArgs(<String>['--nope']),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('能力表自检', () {
    test('能力名唯一且每条都有风险提示', () {
      final names = audit.kCapabilityRules.map((r) => r.name).toList();
      expect(names.toSet().length, names.length);
      for (final rule in audit.kCapabilityRules) {
        expect(rule.hint.trim(), isNotEmpty, reason: rule.name);
        expect(
          <String>[
            audit.kStatusSupported,
            audit.kStatusPartial,
            audit.kStatusUnsupported,
          ],
          contains(rule.status),
          reason: rule.name,
        );
      }
    });
  });
}
