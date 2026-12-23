import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 测试用 ZIP 构造器（stored/deflate、UTF-8/latin1 名、可注入加密/symlink/
/// zip64 标记等异常特征），避免依赖真实 90MB wheel。
final class TestZipEntry {
  const TestZipEntry(
    this.name,
    this.data, {
    this.method = 8,
    this.utf8Flag = true,
    this.encrypted = false,
    this.symlink = false,
    this.zip64Marker = false,
    this.declaredSizeDelta = 0,
  });

  final String name;
  final List<int> data;
  final int method;
  final bool utf8Flag;
  final bool encrypted;
  final bool symlink;
  final bool zip64Marker;
  final int declaredSizeDelta;
}

int testCrc32(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? ((crc >>> 1) ^ 0xEDB88320) : (crc >>> 1);
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

Uint8List buildTestZip(List<TestZipEntry> entries) {
  final out = BytesBuilder(copy: false);
  final central = BytesBuilder(copy: false);
  const dosTime = 0;
  const dosDate = 0x0021; // 1980-01-01
  for (final entry in entries) {
    final nameBytes = entry.utf8Flag
        ? utf8.encode(entry.name)
        : latin1.encode(entry.name);
    final raw = Uint8List.fromList(entry.data);
    final crc = testCrc32(raw);
    final Uint8List payload;
    if (entry.method == 0) {
      payload = raw;
    } else if (entry.method == 8) {
      payload = Uint8List.fromList(
        ZLibEncoder(raw: true, level: 6).convert(raw),
      );
    } else {
      throw ArgumentError('unsupported test method: ${entry.method}');
    }
    final flags = (entry.utf8Flag ? 0x0800 : 0) |
        (entry.encrypted ? 0x0001 : 0);
    final versionNeeded = entry.zip64Marker ? 45 : 20;
    final localOffset = out.length;

    final localHeader = ByteData(30)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(4, versionNeeded, Endian.little)
      ..setUint16(6, flags, Endian.little)
      ..setUint16(8, entry.method, Endian.little)
      ..setUint16(10, dosTime, Endian.little)
      ..setUint16(12, dosDate, Endian.little)
      ..setUint32(14, crc, Endian.little)
      ..setUint32(
        18,
        entry.zip64Marker ? 0xFFFFFFFF : payload.length,
        Endian.little,
      )
      ..setUint32(
        22,
        entry.zip64Marker ? 0xFFFFFFFF : raw.length + entry.declaredSizeDelta,
        Endian.little,
      )
      ..setUint16(26, nameBytes.length, Endian.little)
      ..setUint16(28, 0, Endian.little);
    out.add(localHeader.buffer.asUint8List());
    out.add(nameBytes);
    out.add(payload);

    final centralHeader = ByteData(46)
      ..setUint32(0, 0x02014b50, Endian.little)
      ..setUint16(4, 0x031E, Endian.little) // made by: unix, v3.0
      ..setUint16(6, versionNeeded, Endian.little)
      ..setUint16(8, flags, Endian.little)
      ..setUint16(10, entry.method, Endian.little)
      ..setUint16(12, dosTime, Endian.little)
      ..setUint16(14, dosDate, Endian.little)
      ..setUint32(16, crc, Endian.little)
      ..setUint32(
        20,
        entry.zip64Marker ? 0xFFFFFFFF : payload.length,
        Endian.little,
      )
      ..setUint32(
        24,
        entry.zip64Marker ? 0xFFFFFFFF : raw.length + entry.declaredSizeDelta,
        Endian.little,
      )
      ..setUint16(28, nameBytes.length, Endian.little)
      ..setUint16(30, 0, Endian.little)
      ..setUint16(32, 0, Endian.little)
      ..setUint16(34, 0, Endian.little)
      ..setUint16(36, 0, Endian.little)
      ..setUint32(38, entry.symlink ? 0xA1FF0000 : 0, Endian.little)
      ..setUint32(
        42,
        entry.zip64Marker ? 0xFFFFFFFF : localOffset,
        Endian.little,
      );
    central.add(centralHeader.buffer.asUint8List());
    central.add(nameBytes);
  }
  final centralOffset = out.length;
  final centralBytes = central.toBytes();
  out.add(centralBytes);
  final eocd = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(4, 0, Endian.little)
    ..setUint16(6, 0, Endian.little)
    ..setUint16(8, entries.length, Endian.little)
    ..setUint16(10, entries.length, Endian.little)
    ..setUint32(12, centralBytes.length, Endian.little)
    ..setUint32(16, centralOffset, Endian.little)
    ..setUint16(20, 0, Endian.little);
  out.add(eocd.buffer.asUint8List());
  return out.toBytes();
}
