import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/features/reader/data/reader_image_headers.dart';

void main() {
  final target = Uri.parse('https://img.example.com/a.jpg');

  group('buildImageRequestHeaders', () {
    test('Referer 优先 block.referer，空则回退书源 Referer/Referrer', () {
      final withBlock = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {'Referer': 'https://source.example.com/'},
        blockReferer: 'https://page.example.com/ch/1',
      );
      expect(withBlock.headers['Referer'], 'https://page.example.com/ch/1');

      final fallbackReferer = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {'Referer': 'https://source.example.com/'},
      );
      expect(fallbackReferer.headers['Referer'], 'https://source.example.com/');

      final referrerSpelling = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {'Referrer': 'https://alt.example.com/'},
      );
      expect(referrerSpelling.headers['Referer'], 'https://alt.example.com/');

      final both = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {
          'Referer': 'https://first.example.com/',
          'Referrer': 'https://second.example.com/',
        },
      );
      expect(both.headers['Referer'], 'https://first.example.com/');

      final blankBlock = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {'Referer': 'https://source.example.com/'},
        blockReferer: '   ',
      );
      expect(blankBlock.headers['Referer'], 'https://source.example.com/');

      final blankSource = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {'Referer': '   '},
      );
      expect(blankSource.headers.containsKey('Referer'), isFalse);
    });

    test('User-Agent 取书源 header（键大小写不敏感），不附加其它头', () {
      final headers = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {'user-agent': 'Reader/1.0', 'Accept': 'image/webp'},
      );
      expect(headers.headers, {'User-Agent': 'Reader/1.0'});
      expect(headers['user-agent'], 'Reader/1.0');
      expect(headers['USER-AGENT'], 'Reader/1.0');
      expect(headers['Missing'], isNull);
    });

    test('Cookie 旧路径 sourceHost/pageHost：仅按 host 比较（向后兼容，忽略 scheme 与端口）', () {
      final sameAsSource = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {'Cookie': 'sid=1'},
        sourceHost: 'img.example.com',
      );
      expect(sameAsSource.headers['Cookie'], 'sid=1');

      final sameAsPageCaseInsensitive = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {'Cookie': 'sid=2'},
        sourceHost: 'other.example.com',
        pageHost: 'https://IMG.EXAMPLE.COM/chapter/1',
      );
      expect(sameAsPageCaseInsensitive.headers['Cookie'], 'sid=2');

      final sameWithPort = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {'Cookie': 'sid=3'},
        sourceHost: 'img.example.com:8443',
      );
      // 旧路径只比较 host（兼容既有接线）；新接线应传 sourceUri/pageUri。
      expect(sameWithPort.headers['Cookie'], 'sid=3');

      final crossOrigin = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {'Cookie': 'sid=4'},
        sourceHost: 'cdn.other.com',
        pageHost: 'https://book.example.com/chapter/1',
      );
      expect(crossOrigin.headers.containsKey('Cookie'), isFalse);

      final noHosts = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {'Cookie': 'sid=5'},
      );
      expect(noHosts.headers.containsKey('Cookie'), isFalse);
    });

    test('Cookie 同源 sourceUri/pageUri：按 scheme+host+有效端口 严格比较', () {
      // 同源：scheme/host/有效端口全部一致（https 缺省端口 = :443）。
      final sameOrigin = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {'Cookie': 'sid=1'},
        sourceUri: Uri.parse('https://img.example.com:443/source'),
        pageUri: Uri.parse('https://IMG.EXAMPLE.COM/chapter/1'),
      );
      expect(sameOrigin.headers['Cookie'], 'sid=1');

      final httpDefaultPort = buildImageRequestHeaders(
        targetUri: Uri.parse('http://img.example.com/a.jpg'),
        sourceHeaders: {'Cookie': 'sid=2'},
        pageUri: Uri.parse('http://img.example.com:80/chapter/1'),
      );
      expect(httpDefaultPort.headers['Cookie'], 'sid=2');

      // https 页面/书源 → http 图床：scheme 不同，不同源，不带 Cookie。
      final schemeMismatch = buildImageRequestHeaders(
        targetUri: Uri.parse('http://img.example.com/a.jpg'),
        sourceHeaders: {'Cookie': 'sid=3'},
        sourceUri: Uri.parse('https://img.example.com/'),
        pageUri: Uri.parse('https://img.example.com/chapter/1'),
      );
      expect(schemeMismatch.headers.containsKey('Cookie'), isFalse);

      // 端口不同（:8443 vs 443）：不同源，不带 Cookie。
      final portMismatch = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {'Cookie': 'sid=4'},
        sourceUri: Uri.parse('https://img.example.com:8443/'),
        pageUri: Uri.parse('https://img.example.com:8443/chapter/1'),
      );
      expect(portMismatch.headers.containsKey('Cookie'), isFalse);

      final portMismatchReverse = buildImageRequestHeaders(
        targetUri: Uri.parse('https://img.example.com:8443/a.jpg'),
        sourceHeaders: {'Cookie': 'sid=5'},
        pageUri: Uri.parse('https://img.example.com/chapter/1'),
      );
      expect(portMismatchReverse.headers.containsKey('Cookie'), isFalse);

      // Uri 参数与旧 host 参数同时传入：Uri 参数优先，仍判定不同源。
      final uriOverridesLegacyHost = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {'Cookie': 'sid=6'},
        sourceHost: 'img.example.com:8443',
        sourceUri: Uri.parse('https://img.example.com:8443/'),
      );
      expect(uriOverridesLegacyHost.headers.containsKey('Cookie'), isFalse);

      // 仅 pageUri 同源也附带；书源 Uri 不同源（host 不同）则忽略。
      final pageOnly = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {'Cookie': 'sid=7'},
        sourceUri: Uri.parse('https://cdn.other.com/'),
        pageUri: Uri.parse('https://img.example.com:443/chapter/1'),
      );
      expect(pageOnly.headers['Cookie'], 'sid=7');

      // Uri 缺少 scheme/host（非完整来源）时回退旧 host 参数比较。
      final fallbackToLegacyHost = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {'Cookie': 'sid=8'},
        sourceHost: 'img.example.com',
        sourceUri: Uri.parse('/relative/path'),
      );
      expect(fallbackToLegacyHost.headers['Cookie'], 'sid=8');

      // 无 Cookie 时即使来源无效也不输出 Cookie。
      final noCookie = buildImageRequestHeaders(
        targetUri: target,
        sourceUri: Uri.parse('https://img.example.com/'),
      );
      expect(noCookie.headers.containsKey('Cookie'), isFalse);
    });

    test('不复制 Authorization 等敏感头，只输出 Referer/User-Agent/Cookie', () {
      final headers = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {
          'Authorization': 'Bearer secret-token',
          'Proxy-Authorization': 'Basic secret',
          'X-Api-Key': 'api-key',
          'X-Custom': 'value',
          'Accept': 'image/*',
          'Cookie': 'sid=1',
          'User-Agent': 'Reader/1.0',
          'Referer': 'https://source.example.com/',
        },
        sourceHost: 'img.example.com',
      );
      expect(
        headers.headers.keys.toSet(),
        {'Referer', 'User-Agent', 'Cookie'},
      );
      expect(headers.headers.containsKey('Authorization'), isFalse);
      expect(headers.toMap().values, isNot(contains('Bearer secret-token')));
    });

    test('值为 @js: 的 header 键跳过', () {
      final headers = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {
          'Referer': '@js:getReferer()',
          'Referrer': '@js:other()',
          'User-Agent': '@js:getUA()',
          'Cookie': '@JS:cookie()',
        },
        sourceHost: 'img.example.com',
        pageHost: 'https://img.example.com/',
        blockReferer: '   ',
      );
      expect(headers.isEmpty, isTrue);

      final mixed = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {
          'Referer': '@js:getReferer()',
          'User-Agent': 'Reader/1.0',
        },
        blockReferer: '@js:blockReferer()',
      );
      expect(mixed.headers.containsKey('Referer'), isFalse);
      expect(mixed.headers['User-Agent'], 'Reader/1.0');
    });

    test('toMap 返回不可变副本，headers 非空判断', () {
      final headers = buildImageRequestHeaders(
        targetUri: target,
        sourceHeaders: {'User-Agent': 'Reader/1.0'},
      );
      expect(headers.isNotEmpty, isTrue);
      expect(() => headers.toMap()['X'] = 'y', throwsUnsupportedError);
      final empty = buildImageRequestHeaders(targetUri: target);
      expect(empty.isEmpty, isTrue);
      expect(empty.headers, isEmpty);
    });
  });
}
