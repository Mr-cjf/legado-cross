import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// ZIP 格式或安全校验失败（由调用方包装为
/// `AgentRuntimeException(runtimeVerificationFailed, ...)`）。
final class ZipFormatException implements Exception {
  ZipFormatException(this.message);

  final String message;

  @override
  String toString() => 'ZipFormatException: $message';
}

const int _eocdSignature = 0x06054b50;
const int _centralSignature = 0x02014b50;
const int _localSignature = 0x04034b50;
const int _zip64LocatorSignature = 0x07064b50;

final RegExp _windowsDrivePattern = RegExp(r'^[A-Za-z]:');
final Set<String> _windowsReservedDeviceNames = <String>{
  'CON',
  'PRN',
  'AUX',
  'NUL',
  for (var i = 1; i <= 9; i++) 'COM$i',
  for (var i = 1; i <= 9; i++) 'LPT$i',
};
const int _utf8NameFlag = 0x800;
const int _encryptedFlag = 0x1;
const int _unixSymlinkMode = 0xA000;

/// 纯 Dart ZIP 解包（`dart:io` 的 `ZLibDecoder(raw: true)`）。
///
/// 仅提取 [include] 返回 `true` 的条目；条目名必须是安全的相对 POSIX 路径
/// （无 `..`、无前导 `/`、无盘符、无反斜杠、无空段），否则整个归档被拒绝。
/// 额外拒绝：zip64、加密条目、symlink 条目、未知压缩方法、local/central
/// 文件名不一致、数据越界、实际解压大小与声明不符，以及累计解压字节超过
/// [maxTotalUncompressedBytes]（默认：所有非目录条目声明总量 × 2）。
/// 不校验 CRC（调用方以 SHA-256 校验整个 payload）。
///
/// 格式/安全失败抛 [ZipFormatException]；文件写入的 IO 失败原样抛
/// [FileSystemException]。
void extractZipBytes(
  Uint8List zipBytes,
  String destinationDirectory, {
  required bool Function(String entryName) include,
  void Function(String entryName, Uint8List data)? onEntry,
  int? maxTotalUncompressedBytes,
}) {
  if (maxTotalUncompressedBytes != null && maxTotalUncompressedBytes < 0) {
    throw ZipFormatException('invalid uncompressed size limit');
  }
  final data = ByteData.sublistView(zipBytes);
  final eocdOffset = _findEocd(zipBytes, data);

  final diskNumber = data.getUint16(eocdOffset + 4, Endian.little);
  final cdStartDisk = data.getUint16(eocdOffset + 6, Endian.little);
  final entriesOnDisk = data.getUint16(eocdOffset + 8, Endian.little);
  final totalEntries = data.getUint16(eocdOffset + 10, Endian.little);
  final cdSize = data.getUint32(eocdOffset + 12, Endian.little);
  final cdOffset = data.getUint32(eocdOffset + 16, Endian.little);

  if (diskNumber != 0 || cdStartDisk != 0 || entriesOnDisk != totalEntries) {
    throw ZipFormatException('multi-disk zip archives are not supported');
  }
  if (totalEntries == 0xFFFF ||
      cdSize == 0xFFFFFFFF ||
      cdOffset == 0xFFFFFFFF) {
    throw ZipFormatException('zip64 archives are not supported');
  }
  if (eocdOffset >= 20 &&
      data.getUint32(eocdOffset - 20, Endian.little) ==
          _zip64LocatorSignature) {
    throw ZipFormatException('zip64 archives are not supported');
  }
  if (cdOffset + cdSize > zipBytes.length) {
    throw ZipFormatException('central directory is out of bounds');
  }

  final entries = <_CentralEntry>[];
  var cursor = cdOffset;
  for (var i = 0; i < totalEntries; i++) {
    if (cursor + 46 > zipBytes.length ||
        data.getUint32(cursor, Endian.little) != _centralSignature) {
      throw ZipFormatException('invalid central directory entry #$i');
    }
    final flags = data.getUint16(cursor + 8, Endian.little);
    final method = data.getUint16(cursor + 10, Endian.little);
    final compressedSize = data.getUint32(cursor + 20, Endian.little);
    final uncompressedSize = data.getUint32(cursor + 24, Endian.little);
    final nameLength = data.getUint16(cursor + 28, Endian.little);
    final extraLength = data.getUint16(cursor + 30, Endian.little);
    final commentLength = data.getUint16(cursor + 32, Endian.little);
    final externalAttributes = data.getUint32(cursor + 38, Endian.little);
    final localOffset = data.getUint32(cursor + 42, Endian.little);
    if (compressedSize == 0xFFFFFFFF ||
        uncompressedSize == 0xFFFFFFFF ||
        localOffset == 0xFFFFFFFF) {
      throw ZipFormatException('zip64 archives are not supported');
    }
    final nameStart = cursor + 46;
    final nameEnd = nameStart + nameLength;
    if (nameEnd + extraLength + commentLength > zipBytes.length) {
      throw ZipFormatException('central directory entry #$i is out of bounds');
    }
    final nameBytes = Uint8List.sublistView(zipBytes, nameStart, nameEnd);
    final String name;
    if ((flags & _utf8NameFlag) != 0) {
      try {
        name = utf8.decode(nameBytes);
      } on FormatException catch (error) {
        throw ZipFormatException('invalid UTF-8 entry name: ${error.message}');
      }
    } else {
      // 无 UTF-8 标记时按 latin1 近似（ASCII 安全）。
      name = latin1.decode(nameBytes);
    }
    entries.add(
      _CentralEntry(
        name: name,
        nameBytes: nameBytes,
        flags: flags,
        method: method,
        compressedSize: compressedSize,
        uncompressedSize: uncompressedSize,
        externalAttributes: externalAttributes,
        localOffset: localOffset,
      ),
    );
    cursor = nameEnd + extraLength + commentLength;
  }
  if (cursor != cdOffset + cdSize) {
    throw ZipFormatException('central directory size mismatch');
  }

  // 先校验全部条目（含不在 include 内的条目），再解压。
  final extractable = <_CentralEntry>[];
  final seenNames = <String>{};
  var declaredTotal = 0;
  for (final entry in entries) {
    _validateEntry(zipBytes, data, entry, cdOffset);
    if (entry.isDirectory) continue;
    if (!seenNames.add(entry.name)) {
      throw ZipFormatException('duplicate entry name: ${entry.name}');
    }
    declaredTotal += entry.uncompressedSize;
    extractable.add(entry);
  }

  final defaultCap = declaredTotal <= 0 ? 1 : declaredTotal * 2;
  final cap = maxTotalUncompressedBytes ?? defaultCap;
  var extractedTotal = 0;

  for (final entry in extractable) {
    if (!include(entry.name)) continue;
    if (entry.uncompressedSize > cap - extractedTotal) {
      throw ZipFormatException(
        'uncompressed size limit exceeded at entry ${entry.name}',
      );
    }
    final Uint8List bytes;
    if (entry.method == 0) {
      if (entry.compressedSize != entry.uncompressedSize) {
        throw ZipFormatException('stored entry size mismatch: ${entry.name}');
      }
      bytes = Uint8List.fromList(
        Uint8List.sublistView(
          zipBytes,
          entry.dataStart,
          entry.dataStart + entry.compressedSize,
        ),
      );
    } else {
      bytes = _inflateRaw(
        zipBytes,
        entry.dataStart,
        entry.compressedSize,
        entry.uncompressedSize,
      );
    }
    extractedTotal += bytes.length;
    if (extractedTotal > cap) {
      throw ZipFormatException('uncompressed size limit exceeded');
    }
    _writeEntry(destinationDirectory, entry.name, bytes);
    onEntry?.call(entry.name, bytes);
  }
}

int _findEocd(Uint8List zipBytes, ByteData data) {
  if (zipBytes.length < 22) {
    throw ZipFormatException('archive is too small to be a zip file');
  }
  final minPosition = zipBytes.length - 22 - 65535;
  final start = minPosition < 0 ? 0 : minPosition;
  for (var i = zipBytes.length - 22; i >= start; i--) {
    if (data.getUint32(i, Endian.little) != _eocdSignature) continue;
    final commentLength = data.getUint16(i + 20, Endian.little);
    if (i + 22 + commentLength == zipBytes.length) return i;
  }
  throw ZipFormatException(
    'end of central directory not found (truncated or not a zip file)',
  );
}

void _validateEntry(
  Uint8List zipBytes,
  ByteData data,
  _CentralEntry entry,
  int centralDirectoryOffset,
) {
  final name = entry.name;
  if (name.isEmpty) throw ZipFormatException('empty entry name');
  if (name.contains('\\')) {
    throw ZipFormatException('entry name contains backslash: $name');
  }
  if (name.contains('\u0000')) {
    throw ZipFormatException('entry name contains NUL: $name');
  }
  if (name.startsWith('/')) {
    throw ZipFormatException('absolute entry name: $name');
  }
  if (_windowsDrivePattern.hasMatch(name)) {
    throw ZipFormatException('absolute entry name: $name');
  }
  final isDirectory = name.endsWith('/');
  final relative = isDirectory ? name.substring(0, name.length - 1) : name;
  if (relative.isEmpty) throw ZipFormatException('empty entry name');
  for (final segment in relative.split('/')) {
    if (segment.isEmpty || segment == '.' || segment == '..') {
      throw ZipFormatException('unsafe entry name: $name');
    }
    // Windows 会静默去掉尾随点/空格，可能绕过路径与设备名校验。
    if (segment.endsWith('.') || segment.endsWith(' ')) {
      throw ZipFormatException('unsafe entry name (trailing dot/space): $name');
    }
    if (segment.contains(':')) {
      throw ZipFormatException('unsafe entry name (colon): $name');
    }
    final stem = segment.split('.').first.trim().toUpperCase();
    if (_windowsReservedDeviceNames.contains(stem)) {
      throw ZipFormatException('reserved Windows device name in entry: $name');
    }
  }
  if ((entry.flags & _encryptedFlag) != 0) {
    throw ZipFormatException('encrypted entry is not supported: $name');
  }
  if (((entry.externalAttributes >> 16) & 0xF000) == _unixSymlinkMode) {
    throw ZipFormatException('symlink entry is not supported: $name');
  }
  if (entry.method != 0 && entry.method != 8) {
    throw ZipFormatException(
      'unsupported compression method ${entry.method}: $name',
    );
  }
  if (isDirectory &&
      (entry.compressedSize != 0 || entry.uncompressedSize != 0)) {
    throw ZipFormatException('directory entry must be empty: $name');
  }
  final localOffset = entry.localOffset;
  if (localOffset + 30 > zipBytes.length ||
      data.getUint32(localOffset, Endian.little) != _localSignature) {
    throw ZipFormatException('invalid local file header: $name');
  }
  final localNameLength = data.getUint16(localOffset + 26, Endian.little);
  final localExtraLength = data.getUint16(localOffset + 28, Endian.little);
  final localNameStart = localOffset + 30;
  final localNameEnd = localNameStart + localNameLength;
  if (localNameEnd + localExtraLength > zipBytes.length) {
    throw ZipFormatException('local file header is out of bounds: $name');
  }
  final localNameBytes =
      Uint8List.sublistView(zipBytes, localNameStart, localNameEnd);
  if (!_bytesEqual(localNameBytes, entry.nameBytes)) {
    throw ZipFormatException('local file name mismatch: $name');
  }
  final dataStart = localNameEnd + localExtraLength;
  if (dataStart > centralDirectoryOffset ||
      entry.compressedSize > centralDirectoryOffset - dataStart) {
    throw ZipFormatException('entry data is out of bounds: $name');
  }
  entry.dataStart = dataStart;
  entry.isDirectory = isDirectory;
}

bool _bytesEqual(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

Uint8List _inflateRaw(
  Uint8List zipBytes,
  int start,
  int length,
  int expectedSize,
) {
  final builder = BytesBuilder(copy: false);
  var total = 0;
  final collector = _CallbackSink((chunk) {
    total += chunk.length;
    if (total > expectedSize) {
      throw ZipFormatException(
        'inflated entry exceeds declared size $expectedSize',
      );
    }
    builder.add(chunk);
  });
  final conversion = ZLibDecoder(raw: true).startChunkedConversion(collector);
  try {
    conversion.add(Uint8List.sublistView(zipBytes, start, start + length));
    conversion.close();
  } on ZipFormatException {
    rethrow;
  } catch (error) {
    throw ZipFormatException('invalid deflate stream: $error');
  }
  final out = builder.takeBytes();
  if (out.length != expectedSize) {
    throw ZipFormatException(
      'inflated size mismatch: expected $expectedSize, got ${out.length}',
    );
  }
  return out;
}

void _writeEntry(String destinationDirectory, String name, Uint8List bytes) {
  final file = File(_joinPath(destinationDirectory, name));
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes);
}

String _joinPath(String directory, String relativeName) {
  if (directory.endsWith('/') || directory.endsWith('\\')) {
    return '$directory$relativeName';
  }
  return '$directory/$relativeName';
}

final class _CentralEntry {
  _CentralEntry({
    required this.name,
    required this.nameBytes,
    required this.flags,
    required this.method,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.externalAttributes,
    required this.localOffset,
  });

  final String name;
  final Uint8List nameBytes;
  final int flags;
  final int method;
  final int compressedSize;
  final int uncompressedSize;
  final int externalAttributes;
  final int localOffset;
  int dataStart = 0;
  bool isDirectory = false;
}

final class _CallbackSink implements Sink<List<int>> {
  _CallbackSink(this._onChunk);

  final void Function(List<int> chunk) _onChunk;

  @override
  void add(List<int> data) => _onChunk(data);

  @override
  void close() {}
}
