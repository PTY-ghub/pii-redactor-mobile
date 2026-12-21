import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

class _PdfPageMeta {
  const _PdfPageMeta({required this.pageObjId});

  final int pageObjId;
}

/// Pure-Dart O(1)-RAM streaming JPEG-in-PDF 1.4 writer.
/// - Strips all JPEG metadata segments via strict whitelist (drops APP1..APP15, COM)
/// - Writes Image XObject (/DCTDecode /DeviceRGB), Contents stream, and Page object
///   directly to disk as each page arrives
/// - Uses original [pageWidthPt] / [pageHeightPt] for MediaBox
/// - Emits zero /Info, zero /Metadata, zero text layer, and 20-byte fixed xref
/// - Commits via atomic .tmp -> renameTo(targetFile)
class PdfImageWriter {
  PdfImageWriter._(this._tmpFile, this._raf);

  final File _tmpFile;
  final RandomAccessFile _raf;
  final Map<int, int> _objOffsets = <int, int>{};
  final List<_PdfPageMeta> _pages = <_PdfPageMeta>[];
  int _nextObjId = 3; // Reserve 1 = Catalog, 2 = Pages
  int _offset = 0;
  bool _closed = false;

  static Future<PdfImageWriter> open(File targetFile) async {
    await targetFile.parent.create(recursive: true);
    final File tmp = File('${targetFile.path}.tmp');
    final RandomAccessFile raf = await tmp.open(mode: FileMode.write);
    final PdfImageWriter writer = PdfImageWriter._(tmp, raf);
    // PDF 1.4 header + binary comment bytes (>128)
    await writer._writeBytes(
      Uint8List.fromList(<int>[
        ...ascii.encode('%PDF-1.4\n%'),
        0xE2,
        0xE3,
        0xCF,
        0xD3,
        0x0A,
      ]),
    );
    return writer;
  }

  Future<void> addJpegPage({
    required Uint8List jpegBytes,
    required double pageWidthPt,
    required double pageHeightPt,
  }) async {
    if (_closed) {
      throw StateError('PdfImageWriter is already closed');
    }
    final Uint8List cleanJpeg = stripJpegMetadataWhitelist(jpegBytes);
    final ({int width, int height}) dims = _parseJpegDimensions(cleanJpeg);

    final int imgObjId = _nextObjId++;
    final int contentsObjId = _nextObjId++;
    final int pageObjId = _nextObjId++;

    // 1. Image XObject
    _objOffsets[imgObjId] = _offset;
    await _writeAscii(
      '$imgObjId 0 obj\n'
      '<< /Type /XObject /Subtype /Image '
      '/Width ${dims.width} /Height ${dims.height} '
      '/ColorSpace /DeviceRGB /BitsPerComponent 8 '
      '/Filter /DCTDecode /Length ${cleanJpeg.length} >>\n'
      'stream\n',
    );
    await _writeBytes(cleanJpeg);
    await _writeAscii('\nendstream\nendobj\n');

    // 2. Page Contents stream
    final String wStr = pageWidthPt.toStringAsFixed(2);
    final String hStr = pageHeightPt.toStringAsFixed(2);
    final Uint8List contentBytes = Uint8List.fromList(
      ascii.encode('q $wStr 0 0 $hStr 0 0 cm /Im0 Do Q\n'),
    );
    _objOffsets[contentsObjId] = _offset;
    await _writeAscii(
      '$contentsObjId 0 obj\n'
      '<< /Length ${contentBytes.length} >>\n'
      'stream\n',
    );
    await _writeBytes(contentBytes);
    await _writeAscii('endstream\nendobj\n');

    // 3. Page object (Parent = 2 0 R)
    _objOffsets[pageObjId] = _offset;
    await _writeAscii(
      '$pageObjId 0 obj\n'
      '<< /Type /Page /Parent 2 0 R '
      '/MediaBox [0 0 $wStr $hStr] '
      '/Resources << /XObject << /Im0 $imgObjId 0 R >> >> '
      '/Contents $contentsObjId 0 R >>\n'
      'endobj\n',
    );

    _pages.add(_PdfPageMeta(pageObjId: pageObjId));
  }

  Future<void> finishAndAtomicReplace(File targetFile) async {
    if (_closed) return;
    try {
      // Write 2 0 obj (Pages)
      final String kids = _pages.map((p) => '${p.pageObjId} 0 R').join(' ');
      _objOffsets[2] = _offset;
      await _writeAscii(
        '2 0 obj\n'
        '<< /Type /Pages /Kids [$kids] /Count ${_pages.length} >>\n'
        'endobj\n',
      );

      // Write 1 0 obj (Catalog) — strictly no /Metadata, no /Outlines
      _objOffsets[1] = _offset;
      await _writeAscii(
        '1 0 obj\n'
        '<< /Type /Catalog /Pages 2 0 R >>\n'
        'endobj\n',
      );

      // Write 20-byte fixed-width xref table
      final int xrefOffset = _offset;
      final int totalObjects = _nextObjId;
      await _writeAscii('xref\n0 $totalObjects\n');
      await _writeAscii('0000000000 65535 f \n');
      for (int id = 1; id < totalObjects; id++) {
        final int off = _objOffsets[id] ?? 0;
        await _writeAscii('${off.toString().padLeft(10, '0')} 00000 n \n');
      }

      // Trailer — strictly no /Info
      await _writeAscii(
        'trailer\n'
        '<< /Size $totalObjects /Root 1 0 R >>\n'
        'startxref\n'
        '$xrefOffset\n'
        '%%EOF\n',
      );

      await _raf.flush();
      await _raf.close();
      _closed = true;

      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await _tmpFile.rename(targetFile.path);
    } catch (e) {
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

  Future<void> _writeAscii(String s) async {
    final Uint8List bytes = Uint8List.fromList(ascii.encode(s));
    await _writeBytes(bytes);
  }

  Future<void> _writeBytes(Uint8List bytes) async {
    await _raf.writeFrom(bytes);
    _offset += bytes.length;
  }

  /// Strict JPEG whitelist metadata scrubber:
  /// Validates 0xFFD8 SOI, keeps only decoding-essential segments:
  /// SOI (D8), APP0 (E0), DQT (DB), DHT (C4), DRI (DD), SOF0 (C0), SOF2 (C2),
  /// SOS (DA) + entropy-coded data + EOI (D9).
  /// Drops all APP1..APP15 (EXIF/XMP/ICC/IPTC) and COM (FE).
  static Uint8List stripJpegMetadataWhitelist(Uint8List input) {
    if (input.length < 4 || input[0] != 0xFF || input[1] != 0xD8) {
      throw const FormatException('Invalid JPEG: missing SOI 0xFFD8');
    }

    final BytesBuilder out = BytesBuilder(copy: false);
    out.add(const <int>[0xFF, 0xD8]);

    int pos = 2;
    while (pos < input.length) {
      // Find next marker 0xFF
      if (input[pos] != 0xFF) {
        pos++;
        continue;
      }
      while (pos < input.length && input[pos] == 0xFF) {
        pos++;
      }
      if (pos >= input.length) break;
      final int marker = input[pos++];

      if (marker == 0xD9) {
        // EOI
        out.add(const <int>[0xFF, 0xD9]);
        break;
      }

      if (marker == 0x00 || (marker >= 0xD0 && marker <= 0xD7)) {
        continue;
      }

      if (marker == 0xDA) {
        // SOS: copy SOS header + entire entropy stream through EOI.
        if (pos + 2 > input.length) break;
        out.add(<int>[0xFF, 0xDA]);
        out.add(input.sublist(pos));
        break;
      }

      if (pos + 2 > input.length) break;
      final int segLen = (input[pos] << 8) | input[pos + 1];
      if (segLen < 2 || pos + segLen > input.length) break;

      final bool allowed =
          marker == 0xE0 || // APP0 (JFIF)
          marker == 0xDB || // DQT
          marker == 0xC4 || // DHT
          marker == 0xDD || // DRI
          marker == 0xC0 || // SOF0
          marker == 0xC2; // SOF2

      if (allowed) {
        out.add(<int>[0xFF, marker]);
        out.add(input.sublist(pos, pos + segLen));
      }
      pos += segLen;
    }

    return out.takeBytes();
  }

  static ({int width, int height}) _parseJpegDimensions(Uint8List data) {
    int pos = 2;
    while (pos + 4 < data.length) {
      if (data[pos] != 0xFF) {
        pos++;
        continue;
      }
      while (pos < data.length && data[pos] == 0xFF) {
        pos++;
      }
      if (pos >= data.length) break;
      final int marker = data[pos++];
      if (marker == 0xD9 || marker == 0xDA) break;
      if (pos + 2 > data.length) break;
      final int segLen = (data[pos] << 8) | data[pos + 1];
      if ((marker == 0xC0 || marker == 0xC2) && pos + 7 <= data.length) {
        final int height = (data[pos + 3] << 8) | data[pos + 4];
        final int width = (data[pos + 5] << 8) | data[pos + 6];
        return (width: width, height: height);
      }
      pos += segLen;
    }
    throw const FormatException('Invalid JPEG: missing SOF0/SOF2 dimensions');
  }
}
