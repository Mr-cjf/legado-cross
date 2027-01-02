/// 微软 Edge 在线朗读（Read Aloud）WebSocket 客户端。
///
/// 协议：连接 `wss://speech.platform.bing.com/consumer/speech/synthesize/readaloud/edge/v1`，
/// 依次发送 `Path:speech.config` 与 `Path:ssml` 文本帧，接收文本帧（`Path:turn.end`
/// 表示完成）与二进制音频帧（前 2 字节大端为 header 长度，header 含 `Path:audio`
/// 时其后为 mp3 字节）。长文本先经 [splitText] 分片再逐片合成、字节拼接。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// Edge 朗读失败：带可选 HTTP 状态码（WebSocket 握手失败时可能有）。
class EdgeTtsException implements Exception {
  EdgeTtsException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() =>
      'EdgeTtsException($message${statusCode == null ? '' : ', status=$statusCode'})';
}

/// Edge TTS 客户端。
class EdgeTtsClient {
  EdgeTtsClient({
    this.timeout = const Duration(seconds: 20),
    this.maxRetries = 2,
    Future<WebSocket> Function(String url, Map<String, dynamic> headers)?
        connector,
  }) : _connector = connector ?? _defaultConnector;

  final Duration timeout;
  final int maxRetries;
  final Future<WebSocket> Function(String url, Map<String, dynamic> headers)
      _connector;

  static const String _token = '6A5AA1D4EAFF4E9FB37E23D68491D6F4';
  static const String _version = '2-143.0.3650.75';
  static const String _endpoint =
      'wss://speech.platform.bing.com/consumer/speech/synthesize/readaloud/edge/v1';
  static const String _origin = 'chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold';
  static const String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 Edg/143.0.0.0';
  static const String _outputFormat = 'audio-24khz-48kbitrate-mono-mp3';

  static final Random _random = Random.secure();

  /// 默认连接器：用自定义 [HttpClient] 发起 WebSocket 握手。
  ///
  /// 关键点：`dart:io` 的 `WebSocket.connect` 会对传入 headers 做 `add`，而
  /// [HttpClient] 默认已带 `Dart/3.x (dart:io)` 的 User-Agent，结果实际发出的是
  /// `Dart/3.x (dart:io), Mozilla/5.0 ...`，Edge 朗读服务端对此直接返回 403。
  /// 因此这里把默认 UA 替换为纯 Edge UA，并去掉 headers 里的 User-Agent 避免拼接。
  /// 同时关闭 permessage-deflate 协商，保持与参考实现一致的最小握手。
  static Future<WebSocket> _defaultConnector(
    String url,
    Map<String, dynamic> headers,
  ) async {
    final client = HttpClient()..userAgent = _userAgent;
    final safeHeaders = Map<String, dynamic>.of(headers)
      ..remove('User-Agent');
    try {
      return await WebSocket.connect(
        url,
        headers: safeHeaders,
        customClient: client,
        compression: CompressionOptions.compressionOff,
      );
    } finally {
      // 连接已升级并脱离 HttpClient，关闭它只释放内部空闲资源。
      client.close();
    }
  }

  static String _hexId(int length) {
    final sb = StringBuffer();
    for (var i = 0; i < length; i++) {
      sb.write(_random.nextInt(16).toRadixString(16));
    }
    return sb.toString();
  }

  /// 合成语音，返回完整 mp3 字节。
  ///
  /// [rate] 与 [pitch] 为倍率（0.5–2.0），超出范围会被夹到边界。
  Future<Uint8List> synthesize({
    required String text,
    required String voice,
    required double rate,
    required double pitch,
  }) async {
    final safeText = text.trim();
    if (safeText.isEmpty) {
      throw EdgeTtsException('朗读文本为空');
    }
    if (voice.trim().isEmpty) {
      throw EdgeTtsException('音色名为空');
    }
    final safeRate = rate.isFinite ? rate.clamp(0.5, 2.0).toDouble() : 1.0;
    final safePitch = pitch.isFinite ? pitch.clamp(0.5, 2.0).toDouble() : 1.0;
    final chunks = splitText(safeText, maxChars: 150);
    final trimmedVoice = voice.trim();
    return synthesizeChunks(
      chunks: chunks,
      synthesizeOnce: (chunk) =>
          _synthesizeOnce(chunk, trimmedVoice, safeRate, safePitch),
      maxRetries: maxRetries,
    );
  }

  /// 逐片合成并按顺序拼字节；某片返回空字节视为该分片失败：
  /// 走同一分片的重试（共 [maxRetries] 次退避重试），重试后仍为空则抛出
  /// 带分片序号的 [EdgeTtsException]，不会静默丢弃（避免长文本缺字无感知）。
  ///
  /// [synthesizeOnce] 为单次分片合成（不含重试），[delay] 仅供测试注入零延迟。
  static Future<Uint8List> synthesizeChunks({
    required List<String> chunks,
    required Future<Uint8List> Function(String chunk) synthesizeOnce,
    int maxRetries = 2,
    Future<void> Function(Duration duration)? delay,
  }) async {
    final wait = delay ?? (Duration d) => Future<void>.delayed(d);
    final out = BytesBuilder(copy: false);
    for (var i = 0; i < chunks.length; i++) {
      final bytes = await _synthesizeChunkWithRetry(
        text: chunks[i],
        chunkIndex: i,
        totalChunks: chunks.length,
        synthesizeOnce: synthesizeOnce,
        maxRetries: maxRetries,
        delay: wait,
      );
      out.add(bytes);
    }
    if (out.isEmpty) {
      throw EdgeTtsException('Edge 未返回可用音频');
    }
    return out.takeBytes();
  }

  static Future<Uint8List> _synthesizeChunkWithRetry({
    required String text,
    required int chunkIndex,
    required int totalChunks,
    required Future<Uint8List> Function(String chunk) synthesizeOnce,
    required int maxRetries,
    required Future<void> Function(Duration duration) delay,
  }) async {
    var attempt = 0;
    while (true) {
      Uint8List bytes;
      try {
        bytes = await synthesizeOnce(text);
      } on EdgeTtsException {
        if (attempt >= maxRetries) rethrow;
        await delay(Duration(seconds: 1 << attempt));
        attempt++;
        continue;
      } catch (e) {
        if (attempt >= maxRetries) {
          throw EdgeTtsException('Edge 朗读失败：$e');
        }
        await delay(Duration(seconds: 1 << attempt));
        attempt++;
        continue;
      }
      if (bytes.isNotEmpty) return bytes;
      // 分片返回空字节：视为本分片失败，重试该分片；仍为空则抛错带分片序号。
      if (attempt >= maxRetries) {
        throw EdgeTtsException(
          'Edge 第 ${chunkIndex + 1}/$totalChunks 个分片未返回可用音频'
          '（已重试 $maxRetries 次）',
        );
      }
      await delay(Duration(seconds: 1 << attempt));
      attempt++;
    }
  }

  Future<Uint8List> _synthesizeOnce(
    String text,
    String voice,
    double rate,
    double pitch,
  ) async {
    final connectionId = _hexId(32);
    final url = '$_endpoint?TrustedClientToken=$_token'
        '&ConnectionId=$connectionId'
        '&Sec-MS-GEC=${generateSecMsGec()}'
        '&Sec-MS-GEC-Version=$_version';
    final headers = <String, dynamic>{
      'Origin': _origin,
      'User-Agent': _userAgent,
      'Pragma': 'no-cache',
      'Cache-Control': 'no-cache',
      'Accept-Language': 'en-US,en;q=0.9',
      // 参考实现（edge-tts）会在握手时带上随机 muid Cookie，缺失时部分节点直接 403。
      'Cookie': 'muid=${_hexId(32).toUpperCase()};',
    };
    WebSocket? socket;
    try {
      socket = await _connector(url, headers);
    } catch (e) {
      throw EdgeTtsException('无法连接 Edge 朗读服务：$e');
    }
    final ws = socket;
    final requestId = _hexId(32);
    final timestamp = _edgeTimestamp(DateTime.now());
    final completer = Completer<Uint8List>();
    final audio = BytesBuilder(copy: false);

    void fail(Object error, [StackTrace? st]) {
      if (!completer.isCompleted) completer.completeError(error, st);
    }

    ws.listen(
      (message) {
        if (message is String) {
          final idx = message.indexOf('\r\n\r\n');
          final head = idx < 0 ? message : message.substring(0, idx);
          final body = idx < 0 ? '' : message.substring(idx + 4);
          if (head.contains('Path:turn.end')) {
            if (!completer.isCompleted) {
              completer.complete(audio.takeBytes());
            }
            return;
          }
          if (head.contains('Path:response')) {
            final trimmed = body.trim();
            if (trimmed.contains('"error"') ||
                trimmed.contains('Error') ||
                trimmed.contains('error')) {
              fail(EdgeTtsException('Edge 返回错误：$trimmed'));
            }
          }
        } else if (message is List<int>) {
          final bytes = extractAudioFromBinaryFrame(message);
          if (bytes.isNotEmpty) audio.add(bytes);
        }
      },
      onError: (Object error) => fail(EdgeTtsException('Edge 连接出错：$error')),
      onDone: () {
        if (!completer.isCompleted) {
          if (audio.isEmpty) {
            fail(EdgeTtsException('Edge 连接在返回音频前关闭'));
          } else {
            completer.complete(audio.takeBytes());
          }
        }
      },
      cancelOnError: true,
    );

    try {
      final config = 'X-Timestamp:$timestamp\r\n'
          'Content-Type:application/json; charset=utf-8\r\n'
          'Path:speech.config\r\n\r\n'
          '{"context":{"synthesis":{"audio":{"metadataoptions":'
          '{"sentenceBoundaryEnabled":"false","wordBoundaryEnabled":"false"},'
          '"outputFormat":"$_outputFormat"}}}}\r\n';
      ws.add(config);
      final ssml = buildSsml(
        text: text,
        voice: voice,
        rate: rate,
        pitch: pitch,
      );
      final ssmlFrame = 'X-RequestId:$requestId\r\n'
          'Content-Type:application/ssml+xml\r\n'
          'X-Timestamp:${timestamp}Z\r\n'
          'Path:ssml\r\n\r\n'
          '$ssml';
      ws.add(ssmlFrame);
      return await completer.future.timeout(
        timeout,
        onTimeout: () =>
            throw EdgeTtsException('Edge 朗读超时（${timeout.inSeconds}s）'),
      );
    } finally {
      try {
        await ws.close();
      } catch (_) {
        // 关闭失败忽略。
      }
    }
  }

  /// 生成 `Sec-MS-GEC` 令牌，格式 `<16位hex>-<64位hex>`（大写）。
  ///
  /// 算法推导自公开参考实现 rany2/edge-tts 的 `drm.py`（`generate_sec_ms_gec_v2`）：
  /// 1. 取 UTC 秒数加上 Windows file time 纪元偏移 11644473600（1601→1970 的秒数），
  ///    向下取整到 5 分钟窗口（300s），再乘 1e7 得到 100ns 刻度的十进制串；
  /// 2. 种子 = 「刻度串 + TrustedClientToken」的 ASCII 字节；
  /// 3. 前 16 位 hex 不是普通 SHA-256 截断，而是参考实现中自定义的 CS64 摘要
  ///    （由种子与摘要经多轮 32 位乘加/循环移位混合得到），后 64 位 hex 是修改过
  ///    初始状态与轮常量的 SHA-256 变体摘要。两者都用大写 hex 拼接。
  static String generateSecMsGec([DateTime? now]) {
    final t = (now ?? DateTime.now()).toUtc();
    const winEpochSeconds = 11644473600; // 1601→1970 的秒偏移
    final seconds =
        t.millisecondsSinceEpoch ~/ 1000 + winEpochSeconds;
    final windowSeconds = seconds - (seconds % 300);
    final ticks = windowSeconds * 10000000;
    final seed = '$ticks$_token';
    final hash = _edgeTokenHash(ascii.encode(seed));
    return '${hash[0]}-${hash[1]}';
  }

  /// 构造 SSML；文本会做 XML 转义。
  static String buildSsml({
    required String text,
    required String voice,
    required double rate,
    required double pitch,
  }) {
    final rateValue = rate.isFinite ? rate.clamp(0.5, 2.0).toDouble() : 1.0;
    final pitchValue =
        pitch.isFinite ? pitch.clamp(0.5, 2.0).toDouble() : 1.0;
    final ratePct = ((rateValue - 1) * 100).round();
    final pitchHz = ((pitchValue - 1) * 100).round();
    final rateAttr = '${ratePct >= 0 ? '+' : ''}$ratePct%';
    final pitchAttr = '${pitchHz >= 0 ? '+' : ''}${pitchHz}Hz';
    return "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' "
        "xml:lang='en-US'><voice name='${escapeXml(voice)}'>"
        "<prosody pitch='$pitchAttr' rate='$rateAttr' volume='+0%'>"
        '${escapeXml(text)}</prosody></voice></speak>';
  }

  /// XML 文本转义（& < > " '）。
  static String escapeXml(String input) {
    return input
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }

  /// 按句末标点把长文本切成不超过 [maxChars] 个 UTF-16 单元的片段。
  ///
  /// 空文本返回空列表；不可分的长句按 [maxChars] 硬切。不产生空串。
  static List<String> splitText(String text, {int maxChars = 150}) {
    final safeMax = maxChars < 1 ? 1 : maxChars;
    final trimmed = text.trim();
    if (trimmed.isEmpty) return <String>[];
    final sentences = <String>[];
    final buf = StringBuffer();
    const enders = '。！？!?；;\n…';
    const closers = '”’」』）)》】"\')';
    for (var i = 0; i < trimmed.length; i++) {
      final ch = trimmed[i];
      buf.write(ch);
      if (enders.contains(ch)) {
        // 吸收紧随其后的收尾符号。
        while (i + 1 < trimmed.length && closers.contains(trimmed[i + 1])) {
          i++;
          buf.write(trimmed[i]);
        }
        sentences.add(buf.toString().trim());
        buf.clear();
      }
    }
    final tail = buf.toString().trim();
    if (tail.isNotEmpty) sentences.add(tail);
    final chunks = <String>[];
    final current = StringBuffer();
    for (final sentence in sentences) {
      if (sentence.isEmpty) continue;
      if (sentence.length > safeMax) {
        if (current.isNotEmpty) {
          chunks.add(current.toString());
          current.clear();
        }
        for (var start = 0; start < sentence.length; start += safeMax) {
          final end =
              (start + safeMax) < sentence.length ? start + safeMax : sentence.length;
          chunks.add(sentence.substring(start, end));
        }
        continue;
      }
      if (current.length + sentence.length > safeMax && current.isNotEmpty) {
        chunks.add(current.toString());
        current.clear();
      }
      current.write(sentence);
    }
    if (current.isNotEmpty) chunks.add(current.toString());
    return chunks;
  }

  /// 解析二进制帧：前 2 字节大端 header 长度；header 含 `Path:audio` 时返回其后的
  /// 音频字节，否则返回空字节。
  static Uint8List extractAudioFromBinaryFrame(List<int> data) {
    if (data.length < 2) return Uint8List(0);
    final headerLen = (data[0] << 8) | data[1];
    final start = 2 + headerLen;
    if (start > data.length) return Uint8List(0);
    final header = latin1.decode(data.sublist(2, start), allowInvalid: true);
    if (!header.contains('Path:audio')) return Uint8List(0);
    if (start == data.length) return Uint8List(0);
    return Uint8List.fromList(data.sublist(start));
  }
}

/// 与参考实现一致的 JS 风格时间戳（UTC），如
/// `Fri Jan 02 2026 03:04:05 GMT+0000 (Coordinated Universal Time)`。
String _edgeTimestamp(DateTime time) {
  const weekdays = <String>['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = <String>[
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  final u = time.toUtc();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${weekdays[u.weekday - 1]} ${months[u.month - 1]} ${two(u.day)} '
      '${u.year.toString().padLeft(4, '0')} ${two(u.hour)}:${two(u.minute)}:'
      '${two(u.second)} GMT+0000 (Coordinated Universal Time)';
}

// ---------------------------------------------------------------------------
// Sec-MS-GEC v2 摘要实现（Dart 移植，仅 32 位算术语义）。
// 参考：rany2/edge-tts `drm.py` 的 `_sha256_digest` / `_cs64_digest` /
// `_token_hash`。全部中间量按 32 位掩码截断；Dart VM 的 64 位有符号整数
// 乘法溢出按 2^64 回绕，取低 32 位与参考实现的模 2^32 语义一致。
// ---------------------------------------------------------------------------

const int _m32 = 0xFFFFFFFF;

int _rol16(int value) {
  final v = value & _m32;
  return ((v << 16) | (v >> 16)) & _m32;
}

int _sigma0(int value) {
  final v = value & _m32;
  return ((v >> 7) ^ (v << 25) ^ (v >> 18) ^ (v << 14) ^ (v >> 3)) & _m32;
}

int _sigma1(int value) {
  final v = value & _m32;
  return ((v >> 17) ^ (v << 15) ^ (v >> 19) ^ (v << 13) ^ (v >> 10)) & _m32;
}

const List<int> _sha256Initial = <int>[
  0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
  0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19,
];
const List<int> _sha256State = <int>[
  0xFD9FBEA2, 0x91243CE7, 0xBE499094, 0xCD2E1E0A,
  0x6C006F49, 0x04BD35AB, 0xFEB0A7E4, 0x03EFFBD2,
];
const List<int> _sha256Schedule = <int>[
  0xEB24BF9E, 0x1558691F, 0xA0C09EE2, 0x0CFA32BA, 0xA622EE8C, 0xD1DD9491,
  0xC0DD25A0, 0xF9E70AB6, 0xF0C31573, 0x7058CE4E, 0x7188E606, 0x00E5AB33,
  0xD258B060, 0x72766564,
];
const List<int> _sha256RoundConstants = <int>[
  0x428A2F98, 0x71374491, 0xB5C0FBCF, 0xE9B5DBA5, 0x3956C25B, 0x59F111F1,
  0x923F82A4, 0xAB1C5ED5, 0xD807AA98, 0x12835B01, 0x243185BE, 0x550C7DC3,
  0x72BE5D74, 0x80DEB1FE, 0x9BDC06A7, 0xC19BF174, 0xE49B69C1, 0xEFBE4786,
  0x0FC19DC6, 0x240CA1CC, 0x2DE92C6F, 0x4A7484AA, 0x5CB0A9DC, 0x76F988DA,
  0x983E5152, 0xA831C66D, 0xB00327C8, 0xBF597FC7, 0xC6E00BF3, 0xD5A79147,
  0x06CA6351, 0x14292967, 0x27B70A85, 0x2E1B2138, 0x4D2C6DFC, 0x53380D13,
  0x650A7354, 0x766A0ABB, 0x81C2C92E, 0x92722C85, 0xA2BFE8A1, 0xA81A664B,
  0xC24B8B70, 0xC76C51A3, 0xD192E819, 0xD6990624, 0xF40E3585, 0x106AA070,
  0x19A4C116, 0x1E376C08, 0x2748774C, 0x34B0BCB5, 0x391C0CB3, 0x4ED8AA4A,
  0x5B9CCA4F, 0x682E6FF3, 0x748F82EE, 0x78A5636F, 0x84C87814, 0x8CC70208,
  0x90BEFFFA, 0xA4506CEB, 0xBEF9A3F7, 0xC67178F2,
];
const int _sha256Adjustment = 0xC9DC06A7; // 第 15 个轮常量被替换后的值
const int _sha256Sigma0Adjustment = 0x059C0B80;
const int _sha256Sigma1Adjustment = 0x000B92C0;

const List<List<int>> _cs64Coefficients = <List<int>>[
  <int>[0xE82E91B1, 0xB32700D0],
  <int>[0x44DE24C6, 0x88DFF51D],
  <int>[0x3BEB65BC, 0x29514038],
  <int>[0xC89C5933, 0xB328CBDF],
  <int>[0x8D1EC211, 0xD405B4D5],
  <int>[0x314EF5D5, 0x26E55F3C],
  <int>[0xE92491B1, 0x607801C6],
  <int>[0xF0A5B9D5, 0x82B2C1FB],
  <int>[0x06064CF3, 0xFA51A3DA],
  <int>[0xDA79FA60, 0x207CC464],
  <int>[0xBED20560, 0x3C3C74F3],
  <int>[0x89F9C9F8, 0xD2D14B61],
  <int>[0x35FA38C6, 0xBB04A2C1],
  <int>[0xCB49E3C6, 0xC5626167],
];
const int _cs64Factor = 0x82893933;
const int _cs64Adjustment0 = 0xF2F90B1A;
const int _cs64Adjustment1 = 0x0B1A0000;

/// 修改版 SHA-256 的压缩函数：`firstRound` 为 0 时跑完整 64 轮，
/// 为 14 时从第 15 轮起用替换过的常量继续（参考实现 `_sha256_rounds`）。
List<int> _sha256Rounds(List<int> state, List<int> words,
    [int firstRound = 0]) {
  var a = state[0], b = state[1], c = state[2], d = state[3];
  var e = state[4], f = state[5], g = state[6], h = state[7];
  final aligned = firstRound == 14 ? 16 : 0;
  for (var index = firstRound; index < aligned; index++) {
    final rotE = e * 0x100000001;
    final rotA = a * 0x100000001;
    // 从第 15 轮续跑时，第 15 个轮常量被替换（参考实现的 _SHA256_BLOCK_CONSTANTS）。
    final constant = firstRound == 14 && index == 14
        ? _sha256Adjustment
        : _sha256RoundConstants[index];
    final t1 = h +
        ((rotE >> 6) ^ (rotE >> 11) ^ (rotE >> 25)) +
        (g ^ (e & (f ^ g))) +
        constant +
        words[index];
    final t2 = ((rotA >> 2) ^ (rotA >> 13) ^ (rotA >> 22)) +
        ((a & b) | (c & (a | b)));
    final na = (t1 + t2) & _m32;
    final ne = (d + t1) & _m32;
    h = g;
    g = f;
    f = e;
    e = ne;
    d = c;
    c = b;
    b = a;
    a = na;
  }
  for (var index = aligned; index < 64; index += 8) {
    var rotE = e * 0x100000001;
    var rotA = a * 0x100000001;
    var t1 = h +
        ((rotE >> 6) ^ (rotE >> 11) ^ (rotE >> 25)) +
        (g ^ (e & (f ^ g))) +
        _sha256RoundConstants[index] +
        words[index];
    d = (d + t1) & _m32;
    h = (t1 +
            ((rotA >> 2) ^ (rotA >> 13) ^ (rotA >> 22)) +
            ((a & b) | (c & (a | b)))) &
        _m32;

    rotE = d * 0x100000001;
    rotA = h * 0x100000001;
    t1 = g +
        ((rotE >> 6) ^ (rotE >> 11) ^ (rotE >> 25)) +
        (f ^ (d & (e ^ f))) +
        _sha256RoundConstants[index + 1] +
        words[index + 1];
    c = (c + t1) & _m32;
    g = (t1 +
            ((rotA >> 2) ^ (rotA >> 13) ^ (rotA >> 22)) +
            ((h & a) | (b & (h | a)))) &
        _m32;

    rotE = c * 0x100000001;
    rotA = g * 0x100000001;
    t1 = f +
        ((rotE >> 6) ^ (rotE >> 11) ^ (rotE >> 25)) +
        (e ^ (c & (d ^ e))) +
        _sha256RoundConstants[index + 2] +
        words[index + 2];
    b = (b + t1) & _m32;
    f = (t1 +
            ((rotA >> 2) ^ (rotA >> 13) ^ (rotA >> 22)) +
            ((g & h) | (a & (g | h)))) &
        _m32;

    rotE = b * 0x100000001;
    rotA = f * 0x100000001;
    t1 = e +
        ((rotE >> 6) ^ (rotE >> 11) ^ (rotE >> 25)) +
        (d ^ (b & (c ^ d))) +
        _sha256RoundConstants[index + 3] +
        words[index + 3];
    a = (a + t1) & _m32;
    e = (t1 +
            ((rotA >> 2) ^ (rotA >> 13) ^ (rotA >> 22)) +
            ((f & g) | (h & (f | g)))) &
        _m32;

    rotE = a * 0x100000001;
    rotA = e * 0x100000001;
    t1 = d +
        ((rotE >> 6) ^ (rotE >> 11) ^ (rotE >> 25)) +
        (c ^ (a & (b ^ c))) +
        _sha256RoundConstants[index + 4] +
        words[index + 4];
    h = (h + t1) & _m32;
    d = (t1 +
            ((rotA >> 2) ^ (rotA >> 13) ^ (rotA >> 22)) +
            ((e & f) | (g & (e | f)))) &
        _m32;

    rotE = h * 0x100000001;
    rotA = d * 0x100000001;
    t1 = c +
        ((rotE >> 6) ^ (rotE >> 11) ^ (rotE >> 25)) +
        (b ^ (h & (a ^ b))) +
        _sha256RoundConstants[index + 5] +
        words[index + 5];
    g = (g + t1) & _m32;
    c = (t1 +
            ((rotA >> 2) ^ (rotA >> 13) ^ (rotA >> 22)) +
            ((d & e) | (f & (d | e)))) &
        _m32;

    rotE = g * 0x100000001;
    rotA = c * 0x100000001;
    t1 = b +
        ((rotE >> 6) ^ (rotE >> 11) ^ (rotE >> 25)) +
        (a ^ (g & (h ^ a))) +
        _sha256RoundConstants[index + 6] +
        words[index + 6];
    f = (f + t1) & _m32;
    b = (t1 +
            ((rotA >> 2) ^ (rotA >> 13) ^ (rotA >> 22)) +
            ((c & d) | (e & (c | d)))) &
        _m32;

    rotE = f * 0x100000001;
    rotA = b * 0x100000001;
    t1 = a +
        ((rotE >> 6) ^ (rotE >> 11) ^ (rotE >> 25)) +
        (h ^ (f & (g ^ h))) +
        _sha256RoundConstants[index + 7] +
        words[index + 7];
    e = (e + t1) & _m32;
    a = (t1 +
            ((rotA >> 2) ^ (rotA >> 13) ^ (rotA >> 22)) +
            ((b & c) | (d & (b | c)))) &
        _m32;
  }
  return <int>[a, b, c, d, e, f, g, h];
}

/// 展开消息调度表：从 [firstWord] 起补到 64 个字（参考实现
/// `_expand_sha256_schedule`，大 σ 的移位异或未提前截断）。
void _expandSha256Schedule(List<int> words, [int firstWord = 16]) {
  for (var index = firstWord; index < 64; index++) {
    final x = words[index - 2];
    final y = words[index - 15];
    final s1 = (x >> 17) ^ (x << 15) ^ (x >> 19) ^ (x << 13) ^ (x >> 10);
    final s0 = (y >> 7) ^ (y << 25) ^ (y >> 18) ^ (y << 14) ^ (y >> 3);
    words.add((s1 + words[index - 7] + s0 + words[index - 16]) & _m32);
  }
}

/// 修改版 SHA-256 的初始状态推导：种子前 7 个字节进入消息字并参与特殊调度，
/// 从预置状态续跑第 15–64 轮，再加回标准初始值（参考实现 `_sha256_init`）。
List<int> _sha256Init(List<int> data) {
  final words = List<int>.filled(16, 0, growable: true);
  words[14] = (data[0] << 16) | (data[1] << 8) | data[2];
  words[15] =
      (data[3] << 24) | (data[4] << 16) | (data[5] << 8) | data[6];
  for (var index = 16; index < 30; index++) {
    var value = _sha256Schedule[index - 16];
    if (index - 2 >= 14) {
      value += index == 16
          ? (_sigma1(words[index - 2]) ^ _sha256Sigma1Adjustment)
          : _sigma1(words[index - 2]);
    }
    if (index - 7 >= 14) {
      value += words[index - 7];
    }
    if (index - 15 >= 14) {
      value += index == 29
          ? (_sigma0(words[index - 15]) ^ _sha256Sigma0Adjustment)
          : _sigma0(words[index - 15]);
    }
    words.add(value & _m32);
  }
  words.add((_sigma1(words[28]) +
          words[23] +
          _sigma0(words[15]) +
          words[14] +
          _sha256Adjustment -
          _sha256RoundConstants[14]) &
      _m32);
  _expandSha256Schedule(words, 31);
  final working = _sha256Rounds(_sha256State, words, 14);
  return <int>[
    for (var i = 0; i < 8; i++) (_sha256Initial[i] + working[i]) & _m32,
  ];
}

/// 修改版 SHA-256 摘要：前 7 字节被吸收进自定义初始状态，其余字节按标准填充
/// （长度按完整种子计算）。
List<int> _sha256Digest(List<int> data) {
  final length = 57 + data.length;
  final padded = <int>[
    ...data.sublist(7),
    0x80,
    ...List<int>.filled(((55 - length) % 64 + 64) % 64, 0),
  ];
  final bitLength = length * 8;
  for (var shift = 56; shift >= 0; shift -= 8) {
    padded.add((bitLength >> shift) & 0xFF);
  }
  var state = _sha256Init(data.sublist(0, 7));
  for (var offset = 0; offset < padded.length; offset += 64) {
    final words = List<int>.filled(16, 0, growable: true);
    for (var i = 0; i < 16; i++) {
      final o = offset + i * 4;
      words[i] = (padded[o] << 24) |
          (padded[o + 1] << 16) |
          (padded[o + 2] << 8) |
          padded[o + 3];
    }
    _expandSha256Schedule(words);
    final working = _sha256Rounds(state, words);
    state = <int>[
      for (var i = 0; i < 8; i++) (state[i] + working[i]) & _m32,
    ];
  }
  return <int>[
    for (final word in state) ...<int>[
      (word >> 24) & 0xFF,
      (word >> 16) & 0xFF,
      (word >> 8) & 0xFF,
      word & 0xFF,
    ],
  ];
}

/// 把字节按小端拆成 32 位字，先补零到 4 的倍数，若字数为奇数再补一个 0 字。
List<int> _wordsLe4Even(List<int> data) {
  final padded = <int>[
    ...data,
    ...List<int>.filled((4 - data.length % 4) % 4, 0),
  ];
  if (padded.isEmpty) return <int>[];
  final words = <int>[];
  for (var i = 0; i < padded.length; i += 4) {
    words.add(padded[i] |
        (padded[i + 1] << 8) |
        (padded[i + 2] << 16) |
        (padded[i + 3] << 24));
  }
  if (words.length.isOdd) words.add(0);
  return words;
}

/// CS64 摘要：参考实现 `_cs64_digest`，返回两个 32 位字。
List<int> _cs64Digest(List<int> data, List<int> digest) {
  final keyA = (digest[0] |
          (digest[1] << 8) |
          (digest[2] << 16) |
          (digest[3] << 24)) |
      1;
  final keyB = (digest[4] |
          (digest[5] << 8) |
          (digest[6] << 16) |
          (digest[7] << 24)) |
      1;
  final factors = <int>[
    (keyA * _cs64Factor) & _m32,
    (keyB * _cs64Factor) & _m32,
  ];
  final terms = <int>[];
  final offsets = <int>[];
  for (var i = 0; i < _cs64Coefficients.length; i++) {
    terms.add((_cs64Coefficients[i][0] * factors[i % 2]) & _m32);
    offsets.add(_cs64Coefficients[i][1]);
  }
  final words = _wordsLe4Even(<int>[0, ...data]);
  for (var index = 0; index < words.length; index++) {
    final word = words[index];
    var term = word * (index.isEven ? keyA : keyB);
    var offset = _rol16(word) * (index.isEven ? 0xEF0569FB : 0xC31713DB);
    if (index == 0) {
      term += _cs64Adjustment0 * factors[0];
      offset += _cs64Adjustment1;
    }
    terms.add(term & _m32);
    offsets.add(offset & _m32);
  }
  var swapAcc = 0, swapLast = 0, state = 0, acc = 0;
  for (var index = 0; index < terms.length; index += 2) {
    final x = terms[index];
    final y = terms[index + 1];
    var t = _rol16((offsets[index] + x) & _m32);
    var q = (t * 0x76F50F34) & _m32;
    swapAcc += (_rol16(q) * 0xC3EFEA97 + q) & _m32;
    t = _rol16((offsets[index + 1] + y) & _m32);
    q = (t * 0x1881CE3C) & _m32;
    swapLast = (_rol16(q) * 0x35BD1EC9 + q) & _m32;
    swapAcc = (swapAcc + swapLast) & _m32;

    state = (state * keyA + x) & _m32;
    state = (_rol16(state) * 0xCF98B111) & _m32;
    state = (_rol16(state) * 0x87085B9F) & _m32;
    state = (_rol16(state) * 0x12CEB96D) & _m32;
    state = (_rol16(state) * 0x257E1D83) & _m32;
    acc += state;
    t = (state * keyB + y) & _m32;
    t = (_rol16(t) * 0xA27416F5) & _m32;
    t = (_rol16(t) * 0xD38396FF) & _m32;
    state = (_rol16((_rol16(t) * 0x7C932B89) & _m32) * 0xBFA49F69) & _m32;
    acc = (acc + state) & _m32;
  }
  return <int>[swapLast ^ state, swapAcc ^ acc];
}

String _hexUpper(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();

/// 返回 `[CS64 的 16 位 hex, SHA-256 变体的 64 位 hex]`。
List<String> _edgeTokenHash(List<int> data) {
  final digest = _sha256Digest(data);
  final cs = _cs64Digest(data, digest);
  final csBytes = <int>[
    cs[0] & 0xFF,
    (cs[0] >> 8) & 0xFF,
    (cs[0] >> 16) & 0xFF,
    (cs[0] >> 24) & 0xFF,
    cs[1] & 0xFF,
    (cs[1] >> 8) & 0xFF,
    (cs[1] >> 16) & 0xFF,
    (cs[1] >> 24) & 0xFF,
  ];
  return <String>[_hexUpper(csBytes), _hexUpper(digest)];
}
