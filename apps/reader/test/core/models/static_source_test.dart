import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/core/models/book_source.dart';
import 'package:legado_cross/core/models/static_source.dart';
import 'package:legado_cross/core/services/app_services.dart';

import '../../support/modu_fixtures.dart';

Map<String, dynamic> _readFixtureObject(String name) {
  final file = moduFixtureFile(name);
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}

List<dynamic> _readFixtureList(String name) {
  final file = moduFixtureFile(name);
  return jsonDecode(file.readAsStringSync()) as List<dynamic>;
}

BookSource _sourceWithUrl(String url, {Map<String, dynamic>? extra}) =>
    BookSource(
      bookSourceUrl: url,
      bookSourceName: '测试源',
      extra: extra ?? const <String, dynamic>{},
    );

void main() {
  group('isStaticExternalSource · 保留域名 .invalid', () {
    test('01 / 02 夹具的 .invalid 书源判定为静态外部源', () {
      final single = BookSource.fromJson(
        _readFixtureObject('01-liubai-single.json'),
      );
      final update = BookSource.fromJson(
        _readFixtureObject('02-liubai-update.json'),
      );

      expect(isStaticExternalSource(single), isTrue);
      expect(isStaticExternalSource(update), isTrue);
    });

    test('03 混合批次的 4 个 .invalid 书源均判定为静态外部源', () {
      final items = _readFixtureList('03-mixed-batch.json');
      expect(items, hasLength(4));
      for (final item in items) {
        final source = BookSource.fromJson(item as Map<String, dynamic>);
        expect(
          isStaticExternalSource(source),
          isTrue,
          reason: source.bookSourceUrl,
        );
      }
    });

    test('04 夹具为真实域名（带回放数据），不算静态外部源', () {
      final comic = BookSource.fromJson(
        _readFixtureObject('04-tuku-comic.json'),
      );
      expect(isStaticExternalSource(comic), isFalse);
      expect(isReservedInvalidUrl(comic.bookSourceUrl), isFalse);
    });

    test('子域、大小写、末尾点与端口均正确规范化', () {
      expect(
        isStaticExternalSource(_sourceWithUrl('https://a.b.invalid/')),
        isTrue,
      );
      expect(
        isStaticExternalSource(_sourceWithUrl('https://invalid/')),
        isTrue,
      );
      expect(
        isStaticExternalSource(_sourceWithUrl('HTTPS://LIUBAI.INVALID/')),
        isTrue,
      );
      expect(
        isStaticExternalSource(_sourceWithUrl('https://Liubai.Invalid./')),
        isTrue,
      );
      expect(
        isStaticExternalSource(
          _sourceWithUrl('https://liubai.invalid.:8443/path?q=1#frag'),
        ),
        isTrue,
      );
      expect(
        isStaticExternalSource(_sourceWithUrl('http://liubai.invalid:80')),
        isTrue,
      );
      expect(
        isStaticExternalSource(_sourceWithUrl('  https://liubai.invalid  ')),
        isTrue,
      );
    });
  });

  group('isReservedInvalidUrl · 独立 URL 判定（封面入口复用）', () {
    test('保留域名 URL 返回 true，与 isStaticExternalSource 口径一致', () {
      const reservedUrls = <String>[
        'https://liubai.invalid',
        'https://search-only.invalid/',
        'https://explore-only.invalid',
        'https://missing-rule.invalid',
        'https://missing-name.invalid',
        'https://a.b.invalid/x.png',
        'http://LIUBAI.INVALID:8080/cover.jpg',
        'https://liubai.invalid./cover.jpg',
        'https://liubai.invalid.:8443/cover.jpg',
        'https://invalid/cover.jpg',
      ];
      for (final url in reservedUrls) {
        expect(isReservedInvalidUrl(url), isTrue, reason: url);
        expect(
          isStaticExternalSource(_sourceWithUrl(url)),
          isReservedInvalidUrl(url),
          reason: url,
        );
      }
    });

    test('真实域名、相似后缀与非法 URL 返回 false', () {
      const nonReservedUrls = <String>[
        '',
        '   ',
        'not a url',
        'liubai.invalid',
        '//liubai.invalid/',
        'ftp://liubai.invalid/',
        'file:///liubai.invalid',
        'https://user:pass@liubai.invalid/',
        'https://user@liubai.invalid/',
        'https://liubai.invalid../',
        'https://.invalid/',
        'https://liubai.invalid:notaport/',
        'https://www.tuku.cc/',
        'https://www.wn10.shop/',
        'https://example.org/',
        'https://invalid.com/',
        'https://example.invalid.com/',
        'https://notinvalid/',
        'https://notinvalid.com/',
        'https://invalid-example.com/',
        'https://liubai.invalid.example.com/',
        'https://evil-invalid.net/',
        'http://127.0.0.1:8080/',
        'https://[::1]/',
      ];
      for (final url in nonReservedUrls) {
        expect(isReservedInvalidUrl(url), isFalse, reason: url);
        expect(
          isStaticExternalSource(_sourceWithUrl(url)),
          isFalse,
          reason: url,
        );
      }
    });
  });

  group('保留域名书源不因 extra 中的伪回放标记被豁免', () {
    test('offlineSample 为 truthy / 数字 / 残缺映射时仍拦截', () {
      final extras = <Map<String, dynamic>>[
        <String, dynamic>{'offlineSample': true},
        <String, dynamic>{'offlineSample': 1},
        <String, dynamic>{'offlineSample': 'truthy'},
        <String, dynamic>{
          'offlineSample': <String>['x'],
        },
        <String, dynamic>{
          'offlineSample': <String, dynamic>{
            'marker': 'DEMO-MARKER',
            'replayPathPrefix': '/offline-sample/',
          },
        },
        <String, dynamic>{
          'offlineSample': <String, dynamic>{'marker': 1},
        },
        <String, dynamic>{
          'offlineSample': <String, dynamic>{'only': null},
        },
        <String, dynamic>{'offlineSample': false},
        <String, dynamic>{'offlineSample': null},
        <String, dynamic>{'offlineSample': <String, dynamic>{}},
        <String, dynamic>{'offlineSample': <dynamic>[]},
      ];
      for (final extra in extras) {
        expect(
          isStaticExternalSource(
            _sourceWithUrl('https://liubai.invalid', extra: extra),
          ),
          isTrue,
          reason: '$extra',
        );
      }
    });

    test('sampleMarker / replayPathPrefix 为字符串、bool、数字或映射时仍拦截', () {
      final extras = <Map<String, dynamic>>[
        <String, dynamic>{'replayPathPrefix': '/offline-sample/'},
        <String, dynamic>{'replayPathPrefix': true},
        <String, dynamic>{'replayPathPrefix': 1},
        <String, dynamic>{
          'replayPathPrefix': <String, dynamic>{'path': '/offline-sample/'},
        },
        <String, dynamic>{'replayPathPrefix': ''},
        <String, dynamic>{'replayPathPrefix': '   '},
        <String, dynamic>{'sampleMarker': 'DEMO-MARKER'},
        <String, dynamic>{'sampleMarker': true},
        <String, dynamic>{'sampleMarker': 123},
        <String, dynamic>{
          'sampleMarker': <String, dynamic>{'id': 'DEMO-MARKER'},
        },
        <String, dynamic>{'sampleMarker': ''},
        <String, dynamic>{'sampleMarker': null},
        <String, dynamic>{
          'offlineSample': true,
          'sampleMarker': 'DEMO-MARKER',
          'replayPathPrefix': '/offline-sample/',
        },
      ];
      for (final extra in extras) {
        expect(
          isStaticExternalSource(
            _sourceWithUrl('https://liubai.invalid', extra: extra),
          ),
          isTrue,
          reason: '$extra',
        );
      }
    });

    test('夹具 04 的 url 换成 .invalid 后仍按保留域主机拦截', () {
      final fixture = _readFixtureObject('04-tuku-comic.json');
      fixture['bookSourceUrl'] = 'https://replay.invalid/';
      final source = BookSource.fromJson(fixture);
      expect(isStaticExternalSource(source), isTrue);
    });
  });

  group('AppServices.staticExternalSources 注入开关', () {
    test('默认关闭', () {
      final services = createDefaultAppServices();
      addTearDown(services.close);

      expect(services.staticExternalSources, isFalse);
    });

    test('显式开启', () {
      final services = createDefaultAppServices(staticExternalSources: true);
      addTearDown(services.close);

      expect(services.staticExternalSources, isTrue);
    });
  });
}
