import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pii_redactor_mobile/bridge/native_bridge.dart';
import 'package:pii_redactor_mobile/bridge/native_bridge.g.dart';
import 'package:pii_redactor_mobile/core/box_normalizer.dart';
import 'package:pii_redactor_mobile/core/inference_backend.dart';
import 'package:pii_redactor_mobile/core/pipeline_isolate.dart';
import 'package:pii_redactor_mobile/core/runtime_paths.dart';
import 'package:pii_redactor_mobile/core/session_controller.dart';
import 'package:pii_redactor_mobile/core/tiler_merger.dart';
import 'package:pii_redactor_mobile/core/types.dart';
import 'package:pii_redactor_mobile/core/vault/vault_repository.dart';

class _FakeOnnxInferenceHostApi extends OnnxInferenceHostApi {
  @override
  Future<DetProbMapDto> runOcrDet(int frameHandle) async {
    const int w = 64;
    const int h = 64;
    final Uint8List prob = Uint8List(w * h);
    for (int y = 20; y < 32; y++) {
      for (int x = 10; x < 50; x++) {
        prob[y * w + x] = 240;
      }
    }
    return DetProbMapDto(
      width: w,
      height: h,
      srcWidth: 1000,
      srcHeight: 1400,
      resizedWidth: w,
      resizedHeight: h,
      probMap: prob,
    );
  }

  @override
  Future<List<RecTokenRawDto>> cropAndRunOcrClsRec(
    int frameHandle,
    List<QuadDto> quads,
  ) async {
    return List<RecTokenRawDto>.generate(
      quads.length,
      (int i) => RecTokenRawDto(
        quadIndex: i,
        tokenIds: Int32List.fromList(<int>[1, 2, 3, 4]),
        maxProbs: Float64List.fromList(<double>[0.95, 0.96, 0.94, 0.92]),
        timeSteps: 4,
      ),
    );
  }

  @override
  Future<YunetRawOutputDto> runYunetFace(int frameHandle) async {
    final Float32List cls8 = Float32List(64);
    final Float32List obj8 = Float32List(64);
    final Float32List bbox8 = Float32List(64 * 4);
    cls8[36] = 0.96;
    obj8[36] = 0.92;
    bbox8[36 * 4 + 2] = 0.6;
    bbox8[36 * 4 + 3] = 0.6;

    final List<Float32List> tensors = <Float32List>[
      cls8,
      Float32List(16),
      Float32List(4),
      obj8,
      Float32List(16),
      Float32List(4),
      bbox8,
      Float32List(16 * 4),
      Float32List(4 * 4),
      Float32List(64 * 10),
      Float32List(16 * 10),
      Float32List(4 * 10),
    ];

    return YunetRawOutputDto(
      inputWidth: 64,
      inputHeight: 64,
      srcWidth: 1000,
      srcHeight: 1400,
      tensorsBytes: tensors
          .map(
            (t) => Uint8List.view(t.buffer, t.offsetInBytes, t.lengthInBytes),
          )
          .toList(),
    );
  }

  @override
  Future<List<NormalizedBoxDto>> scanBarcodes(int frameHandle) async =>
      <NormalizedBoxDto>[NormalizedBoxDto(x0: 0.7, y0: 0.7, x1: 0.9, y1: 0.9)];
}

class _RichFakeBridge extends FakeNativeHostBridge {
  _RichFakeBridge({required super.runtimePaths});

  @override
  Future<Uint8List> renderBurnedTileRgb({
    required int sourceHandle,
    required int cropTop,
    required int cropHeight,
    required List<NormalizedRect> masks,
    List<List<NormalizedPoint>?>? polygons,
  }) async {
    final MediaHeader h = headers[sourceHandle]!;
    return Uint8List(h.width * cropHeight * 3);
  }

  @override
  Future<PageJpegResult> renderPdfPageJpegWithMasks({
    required int sourceHandle,
    required int pageIndex,
    required List<NormalizedRect> masks,
    List<List<NormalizedPoint>?>? polygons,
    required int maxDpi,
    required int jpegQuality,
  }) async {
    final BytesBuilder bb = BytesBuilder();
    bb.add(const <int>[0xFF, 0xD8]);
    bb.add(const <int>[
      0xFF,
      0xC0,
      0x00,
      0x0B,
      0x08,
      0x00,
      0x10,
      0x00,
      0x10,
      0x01,
      0x01,
      0x11,
      0x00,
    ]);
    bb.add(const <int>[0xFF, 0xDA, 0x00, 0x04, 0x00, 0x00, 0xFF, 0xD9]);
    return PageJpegResult(
      jpegBytes: bb.takeBytes(),
      pageWidthPt: 595.0,
      pageHeightPt: 842.0,
    );
  }
}

void main() {
  test('TilerMerger evaluates all 4 high-risk ReviewReason signals', () {
    const TilerMerger merger = TilerMerger();

    // 1. Header low OCR conf
    final List<SuspectRegion> lowHeader = merger.evaluateRisks(
      tokens: const <OcrTextToken>[
        OcrTextToken(
          text: '模糊表头',
          confidence: 0.50,
          x0: 100,
          y0: 50,
          x1: 400,
          y1: 90,
        ),
        OcrTextToken(
          text: '正文清晰',
          confidence: 0.96,
          x0: 100,
          y0: 600,
          x1: 400,
          y1: 640,
        ),
      ],
      activeMasks: const <MaskRegion>[],
      unredactedStrongAnchors: const <RawDetectionBox>[],
      suspectedWeakChat: false,
      isBlankPage: false,
      imageWidth: 1000,
      imageHeight: 1400,
    );
    expect(
      lowHeader.map((s) => s.reason),
      contains(ReviewReason.headerOrPageLowOcrConf),
    );

    // 2. Page low OCR ratio > 20% + unredacted strong anchor + weak chat suspected
    final List<SuspectRegion> multiRisk = merger.evaluateRisks(
      tokens: const <OcrTextToken>[
        OcrTextToken(
          text: '清晰表头',
          confidence: 0.95,
          x0: 100,
          y0: 50,
          x1: 400,
          y1: 90,
        ),
        OcrTextToken(
          text: '低清1',
          confidence: 0.40,
          x0: 100,
          y0: 500,
          x1: 300,
          y1: 540,
        ),
        OcrTextToken(
          text: '低清2',
          confidence: 0.45,
          x0: 100,
          y0: 600,
          x1: 300,
          y1: 640,
        ),
      ],
      activeMasks: const <MaskRegion>[],
      unredactedStrongAnchors: const <RawDetectionBox>[
        RawDetectionBox(
          x0: 200,
          y0: 200,
          x1: 400,
          y1: 240,
          source: MaskSource.formAnchor,
        ),
      ],
      suspectedWeakChat: true,
      isBlankPage: false,
      imageWidth: 1000,
      imageHeight: 1400,
    );
    final Set<ReviewReason> reasons = multiRisk.map((s) => s.reason).toSet();
    expect(reasons, contains(ReviewReason.headerOrPageLowOcrConf));
    expect(reasons, contains(ReviewReason.anchorWithoutRedaction));
    expect(reasons, contains(ReviewReason.chatUiSuspectedUnrouted));
  });

  test('BoxNormalizer handles faces, barcodes, and removedAutoKeys', () {
    const BoxNormalizer norm = BoxNormalizer();
    final List<MaskRegion> first = norm.normalize(
      rawBoxes: const <RawDetectionBox>[],
      faceBoxes: const <NormalizedRect>[
        NormalizedRect(x0: 0.2, y0: 0.2, x1: 0.4, y1: 0.4),
      ],
      barcodeBoxes: const <NormalizedRect>[
        NormalizedRect(x0: 0.6, y0: 0.6, x1: 0.8, y1: 0.8),
      ],
      imageWidth: 1000,
      imageHeight: 1000,
    );
    expect(first.length, 2);
    expect(first[0].source, MaskSource.face);
    expect(first[1].source, MaskSource.barcode);

    // Ensure removed key stays removed on re-normalization
    final String key = BoxNormalizer.stableKey(first[0].source, first[0].rect);
    final List<MaskRegion> second = norm.normalize(
      rawBoxes: const <RawDetectionBox>[],
      faceBoxes: const <NormalizedRect>[
        NormalizedRect(x0: 0.2, y0: 0.2, x1: 0.4, y1: 0.4),
      ],
      barcodeBoxes: const <NormalizedRect>[],
      imageWidth: 1000,
      imageHeight: 1000,
      removedAutoKeys: <String>{key},
    );
    expect(second.single.removed, isTrue);
  });

  test(
    'DetectionPipeline runs standard & tiled long-image inference end-to-end',
    () async {
      final Directory td = await Directory.systemTemp.createTemp(
        'pii_pipe_test_',
      );
      try {
        final File keys = File('${td.path}/ppocr_keys_v1.txt');
        await keys.writeAsString('张\n三\n1\n3\n', encoding: utf8);

        final _RichFakeBridge bridge = _RichFakeBridge(
          runtimePaths: RuntimePaths(
            modelsDir: td.path,
            dataDir: td.path,
            cacheDir: td.path,
          ),
        );
        final DetectionPipeline pipeline = DetectionPipeline(
          bridge: bridge,
          inferenceBackend: OnnxFrameInferenceBackend(
            api: _FakeOnnxInferenceHostApi(),
            resolveModelsDir: () async => td.path,
          ),
        );

        // Standard image
        final PageAnalysisOutput stdOut = await pipeline.analyzePage(
          header: const MediaHeader(
            sourceHandle: 1,
            mimeType: 'image/jpeg',
            fileBytes: 100000,
            width: 1000,
            height: 1400,
            pageCount: 1,
            isPdf: false,
            isAnimated: false,
            hasCameraExif: true,
          ),
          pageIndex: 0,
          vault: const VaultData(
            customWords: <String>['张三'],
            allowlist: <String>[],
          ),
          requestedMode: RedactionMode.auto,
        );
        expect(stdOut.tokens.isNotEmpty, isTrue);
        expect(stdOut.faceBoxes.length, 1);
        expect(stdOut.barcodeBoxes.length, 1);
        expect(stdOut.masks.isNotEmpty, isTrue);

        // Tall screenshot (H/W > 2.5 -> tiled path)
        final PageAnalysisOutput longOut = await pipeline.analyzePage(
          header: const MediaHeader(
            sourceHandle: 2,
            mimeType: 'image/png',
            fileBytes: 300000,
            width: 1080,
            height: 4500,
            pageCount: 1,
            isPdf: false,
            isAnimated: false,
            hasCameraExif: false,
          ),
          pageIndex: 0,
          vault: VaultData.empty,
          requestedMode: RedactionMode.auto,
        );
        expect(longOut.frameHeight, 4500);
        expect(longOut.masks.isNotEmpty, isTrue);
      } finally {
        await td.delete(recursive: true);
      }
    },
  );

  test('SessionController exports standard image, tall PNG, and multi-page PDF + 3-way actions', () async {
    final Directory td = await Directory.systemTemp.createTemp(
      'pii_sess_test_',
    );
    try {
      final _RichFakeBridge bridge = _RichFakeBridge(
        runtimePaths: RuntimePaths(
          modelsDir: td.path,
          dataDir: td.path,
          cacheDir: td.path,
        ),
      );
      final VaultRepository repo = VaultRepository(bridge);
      final RedactionSessionController ctrl = RedactionSessionController(
        bridge: bridge,
        vaultRepository: repo,
      );

      // Quota checks
      expect(
        RedactionSessionController.validateHeaderQuotas(
          const MediaHeader(
            sourceHandle: 99,
            mimeType: 'image/gif',
            fileBytes: 100,
            width: 100,
            height: 100,
            pageCount: 1,
            isPdf: false,
            isAnimated: true,
            hasCameraExif: false,
          ),
        ),
        ErrorCode.errAnimatedUnsupported,
      );
      expect(
        RedactionSessionController.validateHeaderQuotas(
          const MediaHeader(
            sourceHandle: 98,
            mimeType: 'application/pdf',
            fileBytes: 100,
            width: 595,
            height: 842,
            pageCount: 35,
            isPdf: true,
            isAnimated: false,
            hasCameraExif: false,
          ),
        ),
        ErrorCode.errPdfPageLimit,
      );

      // 1. Single standard image -> share, copy, save, allowlist, markSuspectReviewed
      bridge.headers[1] = const MediaHeader(
        sourceHandle: 1,
        mimeType: 'image/jpeg',
        fileBytes: 100000,
        width: 1000,
        height: 1400,
        pageCount: 1,
        isPdf: false,
        isAnimated: false,
        hasCameraExif: true,
      );
      await ctrl.startSessionFromHandles(<int>[1]);
      expect(ctrl.isSingleImageSession, isTrue);

      ctrl.activePage!.masks = const <MaskRegion>[
        MaskRegion(
          id: 'm1',
          rect: NormalizedRect(x0: 0.1, y0: 0.1, x1: 0.3, y1: 0.2),
          source: MaskSource.regex,
          matchedText: '13812345678',
        ),
      ];
      ctrl.activePage!.suspects = const <SuspectRegion>[
        SuspectRegion(
          id: 's1',
          reason: ReviewReason.anchorWithoutRedaction,
          rect: NormalizedRect(x0: 0.5, y0: 0.5, x1: 0.7, y1: 0.6),
        ),
      ];
      ctrl.markSuspectReviewed('s1');
      expect(ctrl.activePage!.unreviewedSuspects, isEmpty);

      await ctrl.addMaskTextToAllowlist('m1');
      final VaultData v = await repo.load();
      expect(v.allowlist, contains('13812345678'));
      await repo.removeAllowlistWord('13812345678');

      await ctrl.shareExports();
      await ctrl.copySingleImageExport();
      await ctrl.saveExportsToLocal();
      expect(bridge.sharedPaths.isNotEmpty, isTrue);
      expect(bridge.copiedPaths.isNotEmpty, isTrue);
      expect(bridge.savedPaths.isNotEmpty, isTrue);

      // 2. Multi-page PDF + Tall PNG batch export
      bridge.headers[2] = const MediaHeader(
        sourceHandle: 2,
        mimeType: 'application/pdf',
        fileBytes: 200000,
        width: 595,
        height: 842,
        pageCount: 2,
        isPdf: true,
        isAnimated: false,
        hasCameraExif: false,
      );
      bridge.headers[3] = const MediaHeader(
        sourceHandle: 3,
        mimeType: 'image/png',
        fileBytes: 200000,
        width: 16,
        height: 4100,
        pageCount: 1,
        isPdf: false,
        isAnimated: false,
        hasCameraExif: false,
      );
      await ctrl.startSessionFromHandles(<int>[2, 3]);
      ctrl.selectDocumentAndPage(0, 1);
      expect(ctrl.activePageIndex, 1);

      final List<String> paths = await ctrl.commitAllExports();
      expect(paths.length, 2);
      expect(paths[0].endsWith('.pdf'), isTrue);
      expect(paths[1].endsWith('.png'), isTrue);
      expect(await File(paths[0]).exists(), isTrue);
      expect(await File(paths[1]).exists(), isTrue);

      await ctrl.disposeSession();
    } finally {
      await td.delete(recursive: true);
    }
  });

  test(
    'ErrorCode & enum labels cover all 10 error codes and 4 review reasons',
    () {
      for (final ErrorCode code in ErrorCode.values) {
        expect(ErrorCode.fromNativeCode(code.code), code);
        expect(code.messageZh.isNotEmpty, isTrue);
      }
      expect(
        ErrorCode.fromNativeCode('UNKNOWN_SOMETHING'),
        ErrorCode.errUnknownNative,
      );
      for (final ReviewReason r in ReviewReason.values) {
        expect(r.titleZh.isNotEmpty, isTrue);
      }
      for (final MaskSource s in MaskSource.values) {
        expect(s.labelZh.isNotEmpty, isTrue);
      }
      for (final RedactionMode m in RedactionMode.values) {
        expect(m.labelZh.isNotEmpty, isTrue);
      }
    },
  );
}
