import 'dart:collection';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'shot.dart';

abstract final class ImageDimensions {
  static const int _maxCacheEntries = 512;
  static const int _initialReadBytes = 4096;
  static final LinkedHashMap<String, Size?> _cache = LinkedHashMap();
  static final Set<String> _inFlight = {};

  static void clearCache() {
    _cache.clear();
    _inFlight.clear();
  }

  static String _cacheKey(Shot shot) =>
      '${shot.file.path}|${shot.fileSize}|${shot.fileMtimeMs}';

  static void _putCache(String key, Size? size) {
    if (_cache.containsKey(key)) {
      _cache.remove(key);
    } else if (_cache.length >= _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = size;
  }

  static void remember(Shot shot, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    _putCache(_cacheKey(shot), size);
  }

  static Size? readSyncForShot(Shot shot) {
    final key = _cacheKey(shot);
    if (_cache.containsKey(key)) {
      final hit = _cache.remove(key);
      _cache[key] = hit;
      return hit;
    }
    final size = readSync(shot.file);
    if (size != null) {
      _putCache(key, size);
    }
    return size;
  }

  static Future<void> prefetch(Iterable<Shot> shots) async {
    final pending = <({String key, String path})>[];
    for (final shot in shots) {
      final key = _cacheKey(shot);
      if (_cache.containsKey(key) || !_inFlight.add(key)) continue;
      pending.add((key: key, path: shot.file.path));
    }
    if (pending.isEmpty) return;

    final paths = [for (final item in pending) item.path];
    try {
      final decoded = await Isolate.run(() {
        return [
          for (final path in paths) _readRawSync(File(path)),
        ];
      });
      for (var i = 0; i < pending.length && i < decoded.length; i++) {
        final pair = decoded[i];
        if (pair != null) {
          _putCache(pending[i].key, Size(pair.w, pair.h));
        }
      }
    } finally {
      for (final item in pending) {
        _inFlight.remove(item.key);
      }
    }
  }

  static Size? readSync(File file) {
    final raw = _readRawSync(file);
    return raw == null ? null : Size(raw.w, raw.h);
  }

  static ({double w, double h})? _readRawSync(File file) {
    try {
      final raf = file.openSync();
      try {
        final len = raf.lengthSync();
        if (len < 12) return null;
        final head = raf.readSync(len < _initialReadBytes ? len : _initialReadBytes);
        return _parseRaw(head, readMore: (offset, count) {
          if (offset < 0 || offset >= len) return Uint8List(0);
          raf.setPositionSync(offset);
          final toRead = (offset + count > len) ? (len - offset) : count;
          return raf.readSync(toRead);
        });
      } finally {
        raf.closeSync();
      }
    } catch (_) {
      return null;
    }
  }

  static Size? parseBytes(
    Uint8List data, {
    Uint8List Function(int offset, int count)? readMore,
  }) {
    final raw = _parseRaw(data, readMore: readMore);
    return raw == null ? null : Size(raw.w, raw.h);
  }

  static ({double w, double h})? _parseRaw(
    Uint8List data, {
    Uint8List Function(int offset, int count)? readMore,
  }) {
    if (data.length >= 24 &&
        data[0] == 0x89 &&
        data[1] == 0x50 &&
        data[2] == 0x4E &&
        data[3] == 0x47) {
      final bd = ByteData.sublistView(data);
      final w = bd.getUint32(16);
      final h = bd.getUint32(20);
      return (w > 0 && h > 0) ? (w: w.toDouble(), h: h.toDouble()) : null;
    }

    if (data.length >= 25 &&
        data[0] == 0x52 &&
        data[1] == 0x49 &&
        data[2] == 0x46 &&
        data[3] == 0x46 &&
        data[8] == 0x57 &&
        data[9] == 0x45 &&
        data[10] == 0x42 &&
        data[11] == 0x50) {
      return _parseWebpRaw(data);
    }

    if (data.length >= 4 && data[0] == 0xFF && data[1] == 0xD8) {
      return _parseJpegRaw(data, readMore: readMore);
    }

    return null;
  }

  static ({double w, double h})? _parseWebpRaw(Uint8List data) {
    final bd = ByteData.sublistView(data);
    if (data.length < 21) return null;
    final c0 = data[12];
    final c1 = data[13];
    final c2 = data[14];
    final c3 = data[15];

    if (c0 == 0x56 && c1 == 0x50 && c2 == 0x38 && c3 == 0x20) {
      if (data.length < 30) return null;
      final w = bd.getUint16(26, Endian.little) & 0x3FFF;
      final h = bd.getUint16(28, Endian.little) & 0x3FFF;
      return (w > 0 && h > 0) ? (w: w.toDouble(), h: h.toDouble()) : null;
    }

    if (c0 == 0x56 && c1 == 0x50 && c2 == 0x38 && c3 == 0x4C) {
      if (data.length < 25) return null;
      final bits = bd.getUint32(21, Endian.little);
      final w = (bits & 0x3FFF) + 1;
      final h = ((bits >> 14) & 0x3FFF) + 1;
      return (w > 0 && h > 0) ? (w: w.toDouble(), h: h.toDouble()) : null;
    }

    if (c0 == 0x56 && c1 == 0x50 && c2 == 0x38 && c3 == 0x58) {
      if (data.length < 30) return null;
      final w = 1 + (data[24] | (data[25] << 8) | (data[26] << 16));
      final h = 1 + (data[27] | (data[28] << 8) | (data[29] << 16));
      return (w > 0 && h > 0) ? (w: w.toDouble(), h: h.toDouble()) : null;
    }

    return null;
  }

  static ({double w, double h})? _parseJpegRaw(
    Uint8List head, {
    Uint8List Function(int offset, int count)? readMore,
  }) {
    var pos = 2;
    var swapped = false;
    int? width;
    int? height;

    Uint8List sliceAt(int offset, int count) {
      if (offset + count <= head.length) {
        return Uint8List.sublistView(head, offset, offset + count);
      }
      return readMore != null ? readMore(offset, count) : Uint8List(0);
    }

    while (pos < 10485760) {
      final header = sliceAt(pos, 2);
      if (header.length < 2) break;
      var b0 = header[0];
      var b1 = header[1];
      if (b0 != 0xFF) break;
      while (b1 == 0xFF) {
        pos++;
        final next = sliceAt(pos, 2);
        if (next.length < 2) return null;
        b0 = next[0];
        b1 = next[1];
      }
      final marker = b1;
      pos += 2;

      if (marker == 0xD9 || marker == 0xDA) break;
      if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8)) {
        continue;
      }

      final lenBytes = sliceAt(pos, 2);
      if (lenBytes.length < 2) break;
      final segLen = (lenBytes[0] << 8) | lenBytes[1];
      if (segLen < 2) break;

      if (marker == 0xE1 && segLen >= 16) {
        final app1 = sliceAt(pos + 2, segLen - 2);
        if (app1.length >= 14 &&
            app1[0] == 0x45 &&
            app1[1] == 0x78 &&
            app1[2] == 0x69 &&
            app1[3] == 0x66 &&
            app1[4] == 0x00 &&
            app1[5] == 0x00) {
          final orient = _readExifOrientation(Uint8List.sublistView(app1, 6));
          if (orient != null && orient >= 5 && orient <= 8) {
            swapped = true;
          }
        }
      } else if (_isSofMarker(marker) && segLen >= 7) {
        final sof = sliceAt(pos + 2, 5);
        if (sof.length >= 5) {
          height = (sof[1] << 8) | sof[2];
          width = (sof[3] << 8) | sof[4];
          break;
        }
      }

      pos += segLen;
    }

    if (width == null || height == null || width <= 0 || height <= 0) {
      return null;
    }
    return swapped
        ? (w: height.toDouble(), h: width.toDouble())
        : (w: width.toDouble(), h: height.toDouble());
  }

  static bool _isSofMarker(int m) {
    return (m >= 0xC0 && m <= 0xC3) ||
        (m >= 0xC5 && m <= 0xC7) ||
        (m >= 0xC9 && m <= 0xCB) ||
        (m >= 0xCD && m <= 0xCF);
  }

  static int? _readExifOrientation(Uint8List tiff) {
    if (tiff.length < 8) return null;
    final Endian endian;
    if (tiff[0] == 0x49 && tiff[1] == 0x49) {
      endian = Endian.little;
    } else if (tiff[0] == 0x4D && tiff[1] == 0x4D) {
      endian = Endian.big;
    } else {
      return null;
    }
    final bd = ByteData.sublistView(tiff);
    if (bd.getUint16(2, endian) != 0x002A) return null;
    final ifd0 = bd.getUint32(4, endian);
    if (ifd0 < 8 || ifd0 + 2 > tiff.length) return null;
    final count = bd.getUint16(ifd0, endian);
    for (var i = 0; i < count; i++) {
      final entry = ifd0 + 2 + i * 12;
      if (entry + 12 > tiff.length) break;
      final tag = bd.getUint16(entry, endian);
      if (tag == 0x0112) {
        return bd.getUint16(entry + 8, endian);
      }
    }
    return null;
  }
}
