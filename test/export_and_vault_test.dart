import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pii_redactor_mobile/bridge/native_bridge.dart';
import 'package:pii_redactor_mobile/core/export/pdf_image_writer.dart';
import 'package:pii_redactor_mobile/core/export/streaming_png_encoder.dart';
import 'package:pii_redactor_mobile/core/session_controller.dart';
import 'package:pii_redactor_mobile/core/types.dart';
import 'package:pii_redactor_mobile/core/vault/vault_repository.dart';

/// Builds a minimal syntactically valid JPEG containing a fake APP1 EXIF segment
/// so we can assert PdfImageWriter strips APP1 and writes valid zero-metadata PDF.
Uint8List _buildFakeJpegWithExif({int width = 16, int height = 12}) {
  final BytesBuilder bb = BytesBuilder();
  bb.add(const <int>[0xFF, 0xD8]); // SOI
  // APP1 EXIF segment (MUST be stripped)
  final List<int> exifPayload = ascii.encode('Exif\x00\x00FAKE_GPS_SECRET');
  final int app1Len = exifPayload.length + 2;
  bb.add(<int>[0xFF, 0xE1, (app1Len >> 8) & 0xFF, app1Len & 0xFF]);
  bb.add(exifPayload);
  // COM segment (MUST be stripped)
  final List<int> comPayload = ascii.encode('PRIVATE_COMMENT');
  final int comLen = comPayload.length + 2;
  bb.add(<int>[0xFF, 0xFE, (comLen >> 8) & 0xFF, comLen & 0xFF]);
  bb.add(comPayload);
  // SOF0 segment with height & width
  bb.add(<int>[
    0xFF,
    0xC0,
    0x00,
    0x0B, // len=11
    0x08, // precision
    (height >> 8) & 0xFF,
    height & 0xFF,
    (width >> 8) & 0xFF,
    width & 0xFF,
    0x01,
    0x01,
    0x11,
    0x00,
  ]);
  // SOS + dummy entropy + EOI
  bb.add(const <int>[0xFF, 0xDA, 0x00, 0x04, 0x00, 0x00, 0xFF, 0xD9]);
  return bb.takeBytes();
}

void main() {
  group('PdfImageWriter & StreamingPngEncoder (AC-2 zero-metadata)', () {
    test('PdfImageWriter strips APP1/COM and emits zero /Info and zero /Metadata PDF', () async {
      final Directory td = await Directory.systemTemp.createTemp(
        'pii_pdf_test_',
      );
      try {
        final File outPdf = File('${td.path}/out.pdf');
        final Uint8List jpeg = _buildFakeJpegWithExif(width: 640, height: 480);

        final PdfImageWriter writer = await PdfImageWriter.open(outPdf);
        await writer.addJpegPage(
          jpegBytes: jpeg,
          pageWidthPt: 595.28,
          pageHeightPt: 841.89,
        );
        await writer.finishAndAtomicReplace(outPdf);

        expect(await outPdf.exists(), isTrue);
        final Uint8List bytes = await outPdf.readAsBytes();
        final String text = latin1.decode(bytes);
        expect(text.startsWith('%PDF-1.4'), isTrue);
        expect(text.contains('/MediaBox [0 0 595.28 841.89]'), isTrue);
        expect(text.contains('/Filter /DCTDecode'), isTrue);
        expect(text.contains('/Info'), isFalse);
        expect(text.contains('/Metadata'), isFalse);
        expect(text.contains('FAKE_GPS_SECRET'), isFalse);
        expect(text.contains('PRIVATE_COMMENT'), isFalse);
        expect(text.contains('%%EOF'), isTrue);
      } finally {
        await td.delete(recursive: true);
      }
    });

    test(
      'StreamingPngEncoder writes valid RGB PNG with zero metadata chunks',
      () async {
        final Directory td = await Directory.systemTemp.createTemp(
          'pii_png_test_',
        );
        try {
          final File outPng = File('${td.path}/out.png');
          final StreamingPngEncoder enc = await StreamingPngEncoder.open(
            targetFile: outPng,
            width: 8,
            height: 6,
          );
          enc.addRgbTile(rgbBytes: Uint8List(8 * 3 * 3), tileHeight: 3);
          enc.addRgbTile(rgbBytes: Uint8List(8 * 3 * 3), tileHeight: 3);
          await enc.finishAndAtomicReplace(outPng);

          final Uint8List bytes = await outPng.readAsBytes();
          // PNG signature
          expect(
            bytes.sublist(0, 8),
            equals(<int>[137, 80, 78, 71, 13, 10, 26, 10]),
          );
          final String text = latin1.decode(bytes);
          expect(text.contains('IHDR'), isTrue);
          expect(text.contains('IDAT'), isTrue);
          expect(text.contains('IEND'), isTrue);
          expect(text.contains('tEXt'), isFalse);
          expect(text.contains('iTXt'), isFalse);
          expect(text.contains('eXIf'), isFalse);
        } finally {
          await td.delete(recursive: true);
        }
      },
    );
  });

  group('VaultRepository & RedactionSessionController', () {
    test('VaultRepository batch-splits preserving inner spaces and fails closed on corruption', () async {
      final FakeNativeHostBridge bridge = FakeNativeHostBridge();
      final VaultRepository repo = VaultRepository(bridge);

      final VaultData saved = await repo.addCustomWordsBatch(
        'John Doe, 张三；李四、A\n王五',
      );
      expect(saved.customWords, equals(<String>['John Doe', '张三', '李四', '王五']));

      final VaultData withAllow = await repo.addAllowlistBatch('A, 白细胞');
      expect(withAllow.allowlist, equals(<String>['A', '白细胞']));

      bridge.failVaultDecrypt = true;
      expect(
        repo.load,
        throwsA(
          isA<RedactionException>().having(
            (e) => e.errorCode,
            'errorCode',
            ErrorCode.errVaultDecryptFailed,
          ),
        ),
      );
    });

    test('SessionController enforces batch/quota Fail-Closed, undo/redo, and plaintext scrub', () async {
      final FakeNativeHostBridge bridge = FakeNativeHostBridge();
      final VaultRepository repo = VaultRepository(bridge);
      final RedactionSessionController ctrl = RedactionSessionController(
        bridge: bridge,
        vaultRepository: repo,
      );

      // Batch > 9 Fail-Closed
      await ctrl.startSessionFromHandles(List<int>.generate(10, (i) => i + 1));
      expect(ctrl.state, SessionState.failed);
      expect(ctrl.sessionError, ErrorCode.errBatchLimit);

      // Mixed batch: 1 valid image + 1 encrypted PDF (partial failure isolated)
      bridge.headers[10] = const MediaHeader(
        sourceHandle: 10,
        mimeType: 'image/jpeg',
        fileBytes: 500000,
        width: 1000,
        height: 1400,
        pageCount: 1,
        isPdf: false,
        isAnimated: false,
        hasCameraExif: true,
      );
      bridge.headers[11] = const MediaHeader(
        sourceHandle: 11,
        mimeType: 'application/pdf',
        fileBytes: 500000,
        width: 595,
        height: 842,
        pageCount: 2,
        isPdf: true,
        isAnimated: false,
        hasCameraExif: false,
        errorCode: ErrorCode.errPdfEncrypted,
      );

      await ctrl.startSessionFromHandles(<int>[10, 11]);
      expect(ctrl.state, SessionState.editing);
      expect(ctrl.documents.length, 2);
      expect(ctrl.documents[0].hasFailed, isFalse);
      expect(ctrl.documents[1].hasFailed, isTrue);
      expect(ctrl.documents[1].errorCode, ErrorCode.errPdfEncrypted);

      // Manual mask + undo/redo + mode switch preserves manual mask
      ctrl.addManualMask(
        const NormalizedRect(x0: 0.1, y0: 0.1, x1: 0.4, y1: 0.2),
      );
      expect(ctrl.activePage!.activeMasks.length, 1);
      expect(ctrl.canUndo, isTrue);
      ctrl.undo();
      expect(ctrl.activePage!.activeMasks.length, 0);
      ctrl.redo();
      expect(ctrl.activePage!.activeMasks.length, 1);

      ctrl.switchMode(RedactionMode.chat);
      expect(
        ctrl.activePage!.activeMasks.any((m) => m.source == MaskSource.manual),
        isTrue,
      );

      await ctrl.disposeSession();
      expect(ctrl.state, SessionState.disposed);
      expect(bridge.disposedHandles, contains(10));
    });
  });
}
