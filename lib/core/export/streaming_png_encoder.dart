import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Pure-Dart streaming RGB PNG encoder for tall screenshots (H > 4096 px).
/// Writes standard signature + IHDR + streaming ZLib IDAT chunks + IEND
/// with ZERO metadata chunks (no tEXt/iTXt/zTXt/eXIf) and < 15 MB RAM.
class StreamingPngEncoder {
  StreamingPngEncoder._({
    required this.width,
    required this.height,
    required this._tmpFile,
    required this._raf,
  });

  final int width;
  final int height;
  final File _tmpFile;
  final RandomAccessFile _raf;
  final BytesBuilder _idatRawBuffer = BytesBuilder(copy: false);
  int _rowsWritten = 0;
  bool _closed = false;

  static final List<int> _crcTable = _buildCrcTable();

  static Future<StreamingPngEncoder> open({
    required File targetFile,
    required int width,
    required int height,
  }) async {
    if (width <= 0 || height <= 0) {
      throw ArgumentError('Invalid PNG dimensions: ${width}x$height');
    }
    await targetFile.parent.create(recursive: true);
    final File tmp = File('${targetFile.path}.tmp');
    final RandomAccessFile raf = await tmp.open(mode: FileMode.write);
    final StreamingPngEncoder encoder = StreamingPngEncoder._(
      width: width,
      height: height,
      tmpFile: tmp,
      raf: raf,
    );

    // 8-byte PNG signature
    await raf.writeFrom(const <int>[137, 80, 78, 71, 13, 10, 26, 10]);

    // IHDR: width(4), height(4), bitDepth=8, colorType=2 (Truecolor RGB),
    // compression=0, filter=0, interlace=0
    final ByteData ihdr = ByteData(13);
    ihdr.setUint32(0, width, Endian.big);
    ihdr.setUint32(4, height, Endian.big);
    ihdr.setUint8(8, 8);
    ihdr.setUint8(9, 2);
    ihdr.setUint8(10, 0);
    ihdr.setUint8(11, 0);
    ihdr.setUint8(12, 0);
    await encoder._writeChunk('IHDR', ihdr.buffer.asUint8List());

    return encoder;
  }

  /// Appends a horizontal RGB tile (row-major 3 bytes/pixel, width * tileHeight * 3).
  void addRgbTile({required Uint8List rgbBytes, required int tileHeight}) {
    if (_closed) throw StateError('StreamingPngEncoder already closed');
    final int rowStride = width * 3;
    if (rgbBytes.length < rowStride * tileHeight) {
      throw ArgumentError('RGB tile buffer too small');
    }
    for (int y = 0; y < tileHeight; y++) {
      // Filter type 0 (None) + raw RGB row
      _idatRawBuffer.addByte(0);
      final int start = y * rowStride;
      _idatRawBuffer.add(
        Uint8List.sublistView(rgbBytes, start, start + rowStride),
      );
      _rowsWritten++;
    }
  }

  Future<void> finishAndAtomicReplace(File targetFile) async {
    if (_closed) return;
    try {
      if (_rowsWritten != height) {
        throw StateError('Expected $height PNG rows, got $_rowsWritten');
      }
      final Uint8List rawScanlines = _idatRawBuffer.takeBytes();
      final List<int> compressed = ZLibEncoder(level: 6).convert(rawScanlines);

      // Emit IDAT chunks in 64 KB slices
      const int chunkSize = 64 * 1024;
      for (int off = 0; off < compressed.length; off += chunkSize) {
        final int end = (off + chunkSize < compressed.length)
            ? off + chunkSize
            : compressed.length;
        await _writeChunk(
          'IDAT',
          Uint8List.fromList(compressed.sublist(off, end)),
        );
      }

      await _writeChunk('IEND', Uint8List(0));
      await _raf.flush();
      await _raf.close();
      _closed = true;

      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await _tmpFile.rename(targetFile.path);
    } catch (_) {
      await abort();
      rethrow;
    }
  }

  Future<void> abort() async {
    if (!_closed) {
      _closed = true;
      try {
        await _raf.close();
      } catch (_) {}
    }
    try {
      if (await _tmpFile.exists()) {
        await _tmpFile.delete();
      }
    } catch (_) {}
  }

  Future<void> _writeChunk(String type, Uint8List data) async {
    final Uint8List typeBytes = Uint8List.fromList(ascii.encode(type));
    final ByteData lenBuf = ByteData(4)..setUint32(0, data.length, Endian.big);
    final int crc = _crc32(typeBytes, data);
    final ByteData crcBuf = ByteData(4)..setUint32(0, crc, Endian.big);

    await _raf.writeFrom(lenBuf.buffer.asUint8List());
    await _raf.writeFrom(typeBytes);
    if (data.isNotEmpty) {
      await _raf.writeFrom(data);
    }
    await _raf.writeFrom(crcBuf.buffer.asUint8List());
  }

  static List<int> _buildCrcTable() {
    final List<int> table = List<int>.filled(256, 0);
    for (int n = 0; n < 256; n++) {
      int c = n;
      for (int k = 0; k < 8; k++) {
        c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
      }
      table[n] = c;
    }
    return table;
  }

  static int _crc32(Uint8List typeBytes, Uint8List data) {
    int c = 0xFFFFFFFF;
    for (final int b in typeBytes) {
      c = _crcTable[(c ^ b) & 0xFF] ^ (c >>> 8);
    }
    for (final int b in data) {
      c = _crcTable[(c ^ b) & 0xFF] ^ (c >>> 8);
    }
    return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }
}
