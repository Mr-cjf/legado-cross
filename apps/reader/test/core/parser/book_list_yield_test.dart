/// 书单解析（`_parseBookList`）的让出事件循环与阶段标记测试：全 fake，不联网。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/contracts/rule_engine.dart';
import 'package:legado_cross/core/parser/parser.dart';
import 'package:legado_cross/core/services/source_operation_log.dart';

import 'parser_test_support.dart';

const List<String> _items = <String>['item-1', 'item-2', 'item-3'];

const String _listHtml = '<html><body>列表页</body></html>';

const String _searchUrl =
    'https://example.test/search?q=%E7%A4%BA%E4%BE%8B&page=2';

RuleHandler _handler() {
  return (request) {
    if (request.rule == '.result') return many(_items);
    if (!_items.contains(request.content)) return const RuleResponse();
    if (request.rule == 'h3@text') return one('书名-${request.content}');
    if (request.rule == 'h3@href') return one('/book/${request.content}');
    return one('x');
  };
}

void main() {
  group('_parseBookList 条目间让出事件循环', () {
    test('解析中途事件队列被处理，书单仍完整解析', () async {
      final http = FakeSourceHttpClient(<String, Object>{_searchUrl: _listHtml});
      final engine = FakeRuleEngine(_handler());
      final parser = SourceParser(ruleEngine: engine, httpClient: http);

      // 零延时周期定时器只在事件循环真正空闲时触发：解析链若只在 microtask
      // 里推进（不让出），它一次也轮不到。
      final tickCounts = <int>[];
      final timer = Timer.periodic(Duration.zero, (_) {
        tickCounts.add(engine.requests.length);
      });
      try {
        final books = await parser.search(searchSource(), '示例', page: 2);
        expect(books, hasLength(_items.length));
        expect(books.map((b) => b.name).toList(), <String>[
          '书名-item-1',
          '书名-item-2',
          '书名-item-3',
        ]);
        expect(books.first.bookUrl, 'https://example.test/book/item-1');

        final totalRequests = engine.requests.length;
        expect(totalRequests, greaterThan(_items.length));
        // 定时器在「请求尚未全部发出」的中间时刻被触发：证明条目之间让出了
        // 事件循环，而不是把整页条目一口气同步解析完。
        expect(
          tickCounts.any((count) => count > 0 && count < totalRequests),
          isTrue,
          reason: 'tickCounts=$tickCounts totalRequests=$totalRequests',
        );
      } finally {
        timer.cancel();
      }
    });

    test('书单解析开始阶段写入操作日志', () async {
      final http = FakeSourceHttpClient(<String, Object>{_searchUrl: _listHtml});
      final engine = FakeRuleEngine(_handler());
      final parser = SourceParser(ruleEngine: engine, httpClient: http);
      final log = SourceOperationLog();
      try {
        final books = await log.run(
          '搜索',
          () => parser.search(searchSource(), '示例', page: 2),
        );
        expect(books, hasLength(_items.length));
        final lines = log.lines();
        expect(
          lines.any((line) => line.contains('书单解析 开始')),
          isTrue,
          reason: lines.join('\n'),
        );
      } finally {
        log.dispose();
      }
    });
  });
}
