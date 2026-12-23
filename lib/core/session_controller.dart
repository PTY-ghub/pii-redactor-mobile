import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../bridge/native_bridge.dart';
import 'box_normalizer.dart';
import 'export/pdf_image_writer.dart';
import 'export/streaming_png_encoder.dart';
import 'filename_generator.dart';
import 'inference_backend.dart';
import 'pipeline_isolate.dart';
import 'policy_constants.dart';
import 'runtime_paths.dart';
import 'stats/redaction_stats_repository.dart';
import 'types.dart';
import 'vault/vault_repository.dart';

class _PageSnapshot {
  const _PageSnapshot({
    required this.masks,
    required this.removedAutoKeys,
    required this.mode,
  });

  final List<MaskRegion> masks;
  final Set<String> removedAutoKeys;
  final RedactionMode mode;
}

/// Pure in-memory zero-plaintext runtime diagnostics (never persisted or logged).
class SessionDiagnosticSnapshot {
  const SessionDiagnosticSnapshot({
    this.inferenceMs = 0,
    this.tileCount = 0,
    this.fastFallbackCount = 0,
    this.maskCountsBySource = const <MaskSource, int>{},
    this.inboxRemainingCount = 0,
    this.lastErrorCode,
    this.lastNativeOsStatus,
  });

  final int inferenceMs;
  final int tileCount;
  final int fastFallbackCount;
  final Map<MaskSource, int> maskCountsBySource;
  final int inboxRemainingCount;
  final ErrorCode? lastErrorCode;
  final int? lastNativeOsStatus;
}

/// Session controller detached from Flutter Widget tree.
/// Implements the exact v0.1 state machine:
/// IDLE -> INGESTING -> DETECTING -> EDITING <-> COMMITTING -> EXPORTED -> DISPOSED
class RedactionSessionController extends ChangeNotifier {
  RedactionSessionController({
    required NativeHostBridge bridge,
    required VaultRepository vaultRepository,
    FrameInferenceBackend? inferenceBackend,
    DetectionPipeline? pipeline,
    RedactionStatsRepository? statsRepository,
  }) : _bridge = bridge,
       _vaultRepo = vaultRepository,
       _inferenceBackend = inferenceBackend ?? pipeline?.inferenceBackend,
       _pipeline =
           pipeline ??
           DetectionPipeline(
             bridge: bridge,
             inferenceBackend: inferenceBackend,
           ),
       _statsRepo = statsRepository ?? RedactionStatsRepository(bridge);

  final NativeHostBridge _bridge;
  final VaultRepository _vaultRepo;
  final FrameInferenceBackend? _inferenceBackend;
  final DetectionPipeline _pipeline;
  final RedactionStatsRepository _statsRepo;

  SessionState _state = SessionState.idle;
  ErrorCode? _sessionError;
  String _sessionUuid = '';
  List<DocumentEntry> _documents = <DocumentEntry>[];
  int _activeDocIndex = 0;
  int _activePageIndex = 0;
  int _detectCompletedPages = 0;
  int _detectTotalPages = 0;
  bool _cancelled = false;
  int _sessionGeneration = 0;
  bool _detectionRunning = false;
  VaultData _vault = VaultData.empty;
  int _manualSeq = 0;
  final Set<MaskSource> _disabledSources = <MaskSource>{};
  List<DocumentEntry> _lastExportedDocs = <DocumentEntry>[];

  int _diagInferenceMs = 0;
  int _diagTileCount = 0;
  int _diagFastFallbackCount = 0;
  int _diagInboxRemainingCount = 0;
  ErrorCode? _diagLastErrorCode;
  int? _diagLastNativeOsStatus;

  final Map<String, List<_PageSnapshot>> _undoStacks =
      <String, List<_PageSnapshot>>{};
  final Map<String, List<_PageSnapshot>> _redoStacks =
      <String, List<_PageSnapshot>>{};

  SessionState get state => _state;
  ErrorCode? get sessionError => _sessionError;
  String get sessionUuid => _sessionUuid;

  SessionDiagnosticSnapshot get diagnosticSnapshot {
    final Map<MaskSource, int> maskCounts = <MaskSource, int>{};
    for (final DocumentEntry doc in validDocuments) {
      for (final PageEntry page in doc.pages) {
        for (final MaskRegion m in activeMasksForPage(page)) {
          maskCounts[m.source] = (maskCounts[m.source] ?? 0) + 1;
        }
      }
    }
    return SessionDiagnosticSnapshot(
      inferenceMs: _diagInferenceMs,
      tileCount: _diagTileCount,
      fastFallbackCount: _diagFastFallbackCount,
      maskCountsBySource: Map<MaskSource, int>.unmodifiable(maskCounts),
      inboxRemainingCount: _diagInboxRemainingCount,
      lastErrorCode: _diagLastErrorCode,
      lastNativeOsStatus: _diagLastNativeOsStatus,
    );
  }

  void recordCacheStats(CacheStats stats) {
    _diagInboxRemainingCount = stats.inboxRemainingCount;
    notifyListeners();
  }

  void recordDiagnosticError(ErrorCode code, {int? nativeOsStatus}) {
    _diagLastErrorCode = code;
    _diagLastNativeOsStatus = nativeOsStatus;
    notifyListeners();
  }

  List<DocumentEntry> get documents =>
      List<DocumentEntry>.unmodifiable(_documents);
  int get activeDocIndex => _activeDocIndex;
  int get activePageIndex => _activePageIndex;
  int get detectCompletedPages => _detectCompletedPages;
  int get detectTotalPages => _detectTotalPages;
  bool get isDetecting =>
      _detectTotalPages > 0 &&
      _detectCompletedPages < _detectTotalPages &&
      (_state == SessionState.detecting || _state == SessionState.editing);
  Set<MaskSource> get disabledSources =>
      Set<MaskSource>.unmodifiable(_disabledSources);

  bool isSourceEnabled(MaskSource source) =>
      source == MaskSource.manual || !_disabledSources.contains(source);

  void toggleSourceEnabled(MaskSource source) {
    if (source == MaskSource.manual) return;
    if (_disabledSources.contains(source)) {
      _disabledSources.remove(source);
    } else {
      _disabledSources.add(source);
    }
    notifyListeners();
  }

  List<MaskRegion> activeMasksForPage(PageEntry page) =>
      page.activeMasksFiltered(_disabledSources);

  /// Counts non-removed automatic masks by source on [page] for category toggles.
  Map<MaskSource, int> autoSourceCountsForPage(PageEntry page) {
    final Map<MaskSource, int> counts = <MaskSource, int>{};
    for (final MaskRegion m in page.masks) {
      if (m.removed || m.source == MaskSource.manual) continue;
      counts[m.source] = (counts[m.source] ?? 0) + 1;
    }
    return counts;
  }

  void togglePageExcluded(int docIndex, int pageIndex) {
    if (docIndex < 0 || docIndex >= _documents.length) return;
    final DocumentEntry doc = _documents[docIndex];
    if (doc.hasFailed || pageIndex < 0 || pageIndex >= doc.pages.length) return;
    doc.pages[pageIndex].excludedFromExport =
        !doc.pages[pageIndex].excludedFromExport;
    notifyListeners();
  }

  int get totalPageCount {
    int count = 0;
    for (final DocumentEntry doc in validDocuments) {
      count += doc.pages.length;
    }
    return count;
  }

  int get excludedPageCount {
    int count = 0;
    for (final DocumentEntry doc in validDocuments) {
      for (final PageEntry page in doc.pages) {
        if (page.excludedFromExport) count++;
      }
    }
    return count;
  }

  int get includedPageCount {
    int count = 0;
    for (final DocumentEntry doc in validDocuments) {
      for (final PageEntry page in doc.pages) {
        if (!page.excludedFromExport) count++;
      }
    }
    return count;
  }

  /// Returns whether [page] of [doc] has unreviewed suspects that should block
  /// export before explicit user confirmation, preserving the camera-photo
  /// exemption for `headerOrPageLowOcrConf`.
  bool hasBlockingSuspectsForPage(DocumentEntry doc, PageEntry page) {
    final bool isCameraPhoto = doc.header?.hasCameraExif ?? false;
    return page.unreviewedSuspects.any(
      (SuspectRegion s) =>
          !(isCameraPhoto && s.reason == ReviewReason.headerOrPageLowOcrConf),
    );
  }

  /// Scans all valid documents' included pages (not just `activePage`) for
  /// blocking unreviewed suspects.
  bool get hasAnyUnreviewedIncludedSuspects {
    for (final DocumentEntry doc in validDocuments) {
      for (final PageEntry page in doc.pages) {
        if (page.excludedFromExport) continue;
        if (hasBlockingSuspectsForPage(doc, page)) return true;
      }
    }
    return false;
  }

  int get totalActiveMaskCount {
    int count = 0;
    for (final DocumentEntry doc in validDocuments) {
      for (final PageEntry page in doc.pages) {
        if (!page.excludedFromExport) {
          count += activeMasksForPage(page).length;
        }
      }
    }
    return count;
  }

  DocumentEntry? get activeDocument =>
      (_activeDocIndex >= 0 && _activeDocIndex < _documents.length)
      ? _documents[_activeDocIndex]
      : null;

  PageEntry? get activePage {
    final DocumentEntry? doc = activeDocument;
    if (doc == null ||
        _activePageIndex < 0 ||
        _activePageIndex >= doc.pages.length) {
      return null;
    }
    return doc.pages[_activePageIndex];
  }

  List<DocumentEntry> get validDocuments =>
      _documents.where((d) => !d.hasFailed).toList(growable: false);

  bool get isSingleImageSession =>
      validDocuments.length == 1 && !validDocuments.first.isPdf;

  bool get isActiveDocumentImage {
    final DocumentEntry? doc = activeDocument;
    return doc != null && !doc.hasFailed && !doc.isPdf;
  }

  bool get canUndo {
    final String? key = _currentPageKey();
    return key != null && (_undoStacks[key]?.isNotEmpty ?? false);
  }

  bool get canRedo {
    final String? key = _currentPageKey();
    return key != null && (_redoStacks[key]?.isNotEmpty ?? false);
  }

  String? _currentPageKey() {
    final DocumentEntry? doc = activeDocument;
    if (doc == null) return null;
    return '${doc.id}:$_activePageIndex';
  }

  /// Validates quota rules for a probed MediaHeader (Fail-Closed).
  static ErrorCode? validateHeaderQuotas(MediaHeader h) {
    if (h.errorCode != null) return h.errorCode;
    if (h.fileBytes > PolicyConstants.maxFileBytes) {
      return ErrorCode.errFileTooLarge;
    }
    if (h.isAnimated) return ErrorCode.errAnimatedUnsupported;
    if (h.isPdf) {
      if (h.pageCount <= 0) return ErrorCode.errMediaCorrupt;
      if (h.pageCount > PolicyConstants.maxPdfPages) {
        return ErrorCode.errPdfPageLimit;
      }
    } else {
      if (h.width <= 0 || h.height <= 0) return ErrorCode.errMediaCorrupt;
      if (h.width * h.height > PolicyConstants.maxImagePixels ||
          math.max(h.width, h.height) > PolicyConstants.maxLongEdgePx) {
        return ErrorCode.errImageTooLarge;
      }
    }
    return null;
  }

  Future<void> startSessionFromHandles(
    List<int> handles, {
    bool backgroundDetection = false,
  }) async {
    _sessionGeneration++;
    await disposeSession(silent: true);
    _inferenceBackend?.resetSession();
    _diagInferenceMs = 0;
    _diagTileCount = 0;
    _diagFastFallbackCount = 0;
    final int gen = ++_sessionGeneration;

    if (handles.isEmpty) {
      _state = SessionState.idle;
      notifyListeners();
      return;
    }

    if (handles.length > PolicyConstants.maxBatchFiles) {
      for (final int h in handles) {
        await _bridge.disposeSourceHandle(h);
      }
      _state = SessionState.failed;
      _sessionError = ErrorCode.errBatchLimit;
      notifyListeners();
      return;
    }

    _state = SessionState.ingesting;
    _sessionError = null;
    _cancelled = false;
    _sessionUuid =
        '${DateTime.now().millisecondsSinceEpoch}_${math.Random().nextInt(99999)}';
    notifyListeners();

    // Fail-Closed vault load before any automatic detection.
    try {
      _vault = await _vaultRepo.load();
    } on RedactionException catch (e) {
      for (final int h in handles) {
        await _bridge.disposeSourceHandle(h);
      }
      _state = SessionState.failed;
      _sessionError = e.errorCode;
      notifyListeners();
      return;
    }

    final List<DocumentEntry> docs = <DocumentEntry>[];
    int totalPages = 0;

    for (int i = 0; i < handles.length; i++) {
      final int handle = handles[i];
      try {
        final MediaHeader header = await _bridge.probeMediaHeader(handle);
        final ErrorCode? quotaErr = validateHeaderQuotas(header);
        if (quotaErr != null) {
          await _bridge.disposeSourceHandle(handle);
          docs.add(
            DocumentEntry(
              id: 'doc_$i',
              sourceHandle: -1,
              header: header,
              pages: <PageEntry>[],
              errorCode: quotaErr,
            ),
          );
          continue;
        }

        final int count = header.isPdf ? header.pageCount : 1;
        totalPages += count;
        final List<PageEntry> pages = List<PageEntry>.generate(
          count,
          (pIdx) => PageEntry(
            pageIndex: pIdx,
            width: header.width,
            height: header.height,
          ),
        );
        docs.add(
          DocumentEntry(
            id: 'doc_$i',
            sourceHandle: handle,
            header: header,
            pages: pages,
          ),
        );
      } on RedactionException catch (e) {
        await _bridge.disposeSourceHandle(handle);
        docs.add(
          DocumentEntry(
            id: 'doc_$i',
            sourceHandle: -1,
            header: null,
            pages: <PageEntry>[],
            errorCode: e.errorCode,
          ),
        );
      }
    }

    _documents = docs;
    _detectTotalPages = totalPages;
    _detectCompletedPages = 0;

    final int firstValid = docs.indexWhere((d) => !d.hasFailed);
    if (firstValid < 0) {
      _state = SessionState.failed;
      _sessionError = docs.first.errorCode ?? ErrorCode.errMediaCorrupt;
      notifyListeners();
      return;
    }

    _activeDocIndex = firstValid;
    _activePageIndex = 0;
    _state = SessionState.detecting;
    notifyListeners();

    // Progressive detection: Page 1 of first valid document enters EDITING immediately.
    if (backgroundDetection) {
      unawaited(_runProgressiveDetection(gen));
    } else {
      await _runProgressiveDetection(gen);
    }
  }

  /// Appends additional image/PDF handles to the current active session (up to 9 files total).
  Future<ErrorCode?> appendHandles(
    List<int> handles, {
    bool backgroundDetection = false,
  }) async {
    if (handles.isEmpty) return null;
    if (_documents.length + handles.length > PolicyConstants.maxBatchFiles) {
      for (final int h in handles) {
        await _bridge.disposeSourceHandle(h);
      }
      return ErrorCode.errBatchLimit;
    }

    final int startIdx = _documents.length;
    final List<DocumentEntry> appended = <DocumentEntry>[];
    int addedPages = 0;

    for (int i = 0; i < handles.length; i++) {
      final int handle = handles[i];
      try {
        final MediaHeader header = await _bridge.probeMediaHeader(handle);
        final ErrorCode? quotaErr = validateHeaderQuotas(header);
        if (quotaErr != null) {
          await _bridge.disposeSourceHandle(handle);
          appended.add(
            DocumentEntry(
              id: 'doc_${startIdx + i}',
              sourceHandle: -1,
              header: header,
              pages: <PageEntry>[],
              errorCode: quotaErr,
            ),
          );
          continue;
        }
        final int count = header.isPdf ? header.pageCount : 1;
        addedPages += count;
        final List<PageEntry> pages = List<PageEntry>.generate(
          count,
          (pIdx) => PageEntry(
            pageIndex: pIdx,
            width: header.width,
            height: header.height,
          ),
        );
        appended.add(
          DocumentEntry(
            id: 'doc_${startIdx + i}',
            sourceHandle: handle,
            header: header,
            pages: pages,
          ),
        );
      } on RedactionException catch (e) {
        await _bridge.disposeSourceHandle(handle);
        appended.add(
          DocumentEntry(
            id: 'doc_${startIdx + i}',
            sourceHandle: -1,
            header: null,
            pages: <PageEntry>[],
            errorCode: e.errorCode,
          ),
        );
      }
    }

    _documents = <DocumentEntry>[..._documents, ...appended];
    _detectTotalPages += addedPages;
    final int firstNewValid = _documents.indexWhere(
      (d) => !d.hasFailed && _documents.indexOf(d) >= startIdx,
    );
    if (firstNewValid >= 0) {
      _activeDocIndex = firstNewValid;
      _activePageIndex = 0;
    }
    notifyListeners();

    final int gen = _sessionGeneration;
    if (backgroundDetection) {
      if (!_detectionRunning) {
        unawaited(_runProgressiveDetection(gen));
      }
    } else {
      await _runProgressiveDetection(gen);
    }
    return null;
  }

  Future<void> _runProgressiveDetection(int gen) async {
    if (_detectionRunning) return;
    _detectionRunning = true;
    bool enteredEditing = _state == SessionState.editing;

    try {
      // Loop until all currently pending pages (including newly appended ones) are ready.
      while (true) {
        if (_cancelled || gen != _sessionGeneration) {
          if (_cancelled && gen == _sessionGeneration) {
            await disposeSession();
          }
          return;
        }

        int nextDoc = -1;
        int nextPage = -1;
        for (int dIdx = 0; dIdx < _documents.length; dIdx++) {
          final DocumentEntry doc = _documents[dIdx];
          if (doc.hasFailed || doc.header == null) continue;
          for (int pIdx = 0; pIdx < doc.pages.length; pIdx++) {
            if (!doc.pages[pIdx].isReady) {
              nextDoc = dIdx;
              nextPage = pIdx;
              break;
            }
          }
          if (nextDoc >= 0) break;
        }
        if (nextDoc < 0) break;

        final DocumentEntry doc = _documents[nextDoc];
        final PageEntry page = doc.pages[nextPage];

        final PageAnalysisOutput out;
        try {
          out = await _pipeline.analyzePage(
            header: doc.header!,
            pageIndex: nextPage,
            vault: _vault,
            requestedMode: doc.mode,
            isCancelled: () => _cancelled || gen != _sessionGeneration,
          );
        } on RedactionException catch (e) {
          if (gen != _sessionGeneration) return;
          _state = SessionState.failed;
          _sessionError = e.errorCode;
          _diagLastErrorCode = e.errorCode;
          _diagLastNativeOsStatus = e.nativeOsStatus;
          notifyListeners();
          return;
        } catch (_) {
          if (gen != _sessionGeneration) return;
          _state = SessionState.failed;
          _sessionError = ErrorCode.errUnknownNative;
          _diagLastErrorCode = ErrorCode.errUnknownNative;
          _diagLastNativeOsStatus = null;
          notifyListeners();
          return;
        }

        if (_cancelled || gen != _sessionGeneration) {
          if (_cancelled && gen == _sessionGeneration) {
            await disposeSession();
          }
          return;
        }

        _diagInferenceMs += out.inferenceMs;
        _diagTileCount += out.tileCount;
        _diagFastFallbackCount += out.fastFallbackCount;

        page.width = out.frameWidth > 0 ? out.frameWidth : page.width;
        page.height = out.frameHeight > 0 ? out.frameHeight : page.height;
        page.tokens = out.tokens;
        page.faceBoxes = out.faceBoxes;
        page.barcodeBoxes = out.barcodeBoxes;
        page.masks = out.masks;
        page.suspects = out.suspects;
        page.effectiveMode = out.effectiveMode;
        page.autoActivatedChat = out.autoActivatedChat;
        page.chatProxyRgb = out.chatProxyRgb;
        page.isReady = true;

        _detectCompletedPages++;
        if (!enteredEditing && nextDoc == _activeDocIndex && nextPage == 0) {
          enteredEditing = true;
          _state = SessionState.editing;
        }
        notifyListeners();
      }

      if (gen == _sessionGeneration && _state == SessionState.detecting) {
        _state = SessionState.editing;
        notifyListeners();
      }
    } finally {
      _detectionRunning = false;
    }
  }

  void cancelDetection() {
    _cancelled = true;
  }

  void selectDocumentAndPage(int docIndex, int pageIndex) {
    if (docIndex < 0 || docIndex >= _documents.length) return;
    final DocumentEntry doc = _documents[docIndex];
    if (doc.hasFailed) return;
    if (pageIndex < 0 || pageIndex >= doc.pages.length) return;
    _activeDocIndex = docIndex;
    _activePageIndex = pageIndex;
    notifyListeners();
  }

  void _pushUndo() {
    final String? key = _currentPageKey();
    final DocumentEntry? doc = activeDocument;
    final PageEntry? page = activePage;
    if (key == null || doc == null || page == null) return;
    final List<_PageSnapshot> stack = _undoStacks.putIfAbsent(
      key,
      () => <_PageSnapshot>[],
    );
    stack.add(
      _PageSnapshot(
        masks: List<MaskRegion>.from(page.masks),
        removedAutoKeys: Set<String>.from(page.removedAutoKeys),
        mode: doc.mode,
      ),
    );
    _redoStacks[key]?.clear();
  }

  void addManualMask(NormalizedRect rect) {
    final PageEntry? page = activePage;
    if (page == null) return;
    final NormalizedRect clamped = rect.clampUnit();
    if (clamped.width < 0.005 || clamped.height < 0.005) return;
    _pushUndo();
    page.masks = <MaskRegion>[
      ...page.masks,
      MaskRegion(
        id: 'manual_${_manualSeq++}',
        rect: clamped,
        source: MaskSource.manual,
        category: 'manual',
      ),
    ];
    if (_state == SessionState.exported) {
      _state = SessionState.editing;
    }
    notifyListeners();
  }

  void removeMask(String maskId) {
    final PageEntry? page = activePage;
    if (page == null) return;
    final int idx = page.masks.indexWhere((m) => m.id == maskId);
    if (idx < 0) return;
    _pushUndo();
    final MaskRegion target = page.masks[idx];
    final Set<String> updatedRemoved = Set<String>.from(page.removedAutoKeys);
    if (target.source != MaskSource.manual) {
      updatedRemoved.add(BoxNormalizer.stableKey(target.source, target.rect));
    }
    page.removedAutoKeys = updatedRemoved;
    page.masks = page.masks
        .map((m) => m.id == maskId ? m.copyWith(removed: true) : m)
        .toList(growable: false);
    if (_state == SessionState.exported) {
      _state = SessionState.editing;
    }
    notifyListeners();
  }

  Future<void> addMaskTextToAllowlist(String maskId) async {
    final PageEntry? page = activePage;
    if (page == null) return;
    final MaskRegion? target = page.masks
        .where((m) => m.id == maskId)
        .firstOrNull;
    if (target == null || !target.source.isTextBased) return;
    final String? txt = target.matchedText?.trim();
    if (txt == null || txt.isEmpty) return;

    _vault = await _vaultRepo.addAllowlistBatch(txt);
    removeMask(maskId);
    _recomputeActivePageRules(pushUndo: false);
  }

  void switchMode(RedactionMode newMode) {
    final DocumentEntry? doc = activeDocument;
    if (doc == null || doc.mode == newMode) return;
    _pushUndo();
    doc.mode = newMode;
    _recomputeActivePageRules(pushUndo: false);
    if (_state == SessionState.exported) {
      _state = SessionState.editing;
    }
    notifyListeners();
  }

  void _recomputeActivePageRules({bool pushUndo = false}) {
    final DocumentEntry? doc = activeDocument;
    final PageEntry? page = activePage;
    if (doc == null || page == null || doc.header == null) return;
    if (pushUndo) _pushUndo();

    final List<MaskRegion> manualMasks = page.masks
        .where((m) => m.source == MaskSource.manual && !m.removed)
        .toList(growable: false);

    final PageAnalysisOutput recomputed = _pipeline.applyRules(
      tokens: page.tokens,
      faceBoxes: page.faceBoxes,
      barcodeBoxes: page.barcodeBoxes,
      imageWidth: page.width.toDouble(),
      imageHeight: page.height.toDouble(),
      hasCameraExif: doc.header!.hasCameraExif,
      requestedMode: doc.mode,
      vault: _vault,
      removedAutoKeys: page.removedAutoKeys,
      preservedManualMasks: manualMasks,
      isBlankPage: page.isBlank,
      chatProxyRgb: page.chatProxyRgb,
      sourcePixelWidth: doc.header!.width,
    );

    page.masks = recomputed.masks;
    page.suspects = recomputed.suspects;
    page.effectiveMode = recomputed.effectiveMode;
    page.autoActivatedChat = recomputed.autoActivatedChat;
  }

  void markSuspectReviewed(String suspectId) {
    final PageEntry? page = activePage;
    if (page == null) return;
    page.suspects = page.suspects
        .map((s) => s.id == suspectId ? s.copyWith(reviewed: true) : s)
        .toList(growable: false);
    notifyListeners();
  }

  /// Converts a highlighted low-confidence suspect box into a black manual mask (P1-2).
  void convertSuspectToMask(SuspectRegion suspect) {
    if (suspect.rect != null) {
      addManualMask(suspect.rect!);
    }
    markSuspectReviewed(suspect.id);
  }

  bool get hasPdfDocument => validDocuments.any((d) => d.isPdf);

  void undo() {
    final String? key = _currentPageKey();
    final DocumentEntry? doc = activeDocument;
    final PageEntry? page = activePage;
    if (key == null || doc == null || page == null) return;
    final List<_PageSnapshot>? undoStack = _undoStacks[key];
    if (undoStack == null || undoStack.isEmpty) return;

    final List<_PageSnapshot> redoStack = _redoStacks.putIfAbsent(
      key,
      () => <_PageSnapshot>[],
    );
    redoStack.add(
      _PageSnapshot(
        masks: List<MaskRegion>.from(page.masks),
        removedAutoKeys: Set<String>.from(page.removedAutoKeys),
        mode: doc.mode,
      ),
    );
    final _PageSnapshot prev = undoStack.removeLast();
    page.masks = prev.masks;
    page.removedAutoKeys = prev.removedAutoKeys;
    doc.mode = prev.mode;
    notifyListeners();
  }

  void redo() {
    final String? key = _currentPageKey();
    final DocumentEntry? doc = activeDocument;
    final PageEntry? page = activePage;
    if (key == null || doc == null || page == null) return;
    final List<_PageSnapshot>? redoStack = _redoStacks[key];
    if (redoStack == null || redoStack.isEmpty) return;

    final List<_PageSnapshot> undoStack = _undoStacks.putIfAbsent(
      key,
      () => <_PageSnapshot>[],
    );
    undoStack.add(
      _PageSnapshot(
        masks: List<MaskRegion>.from(page.masks),
        removedAutoKeys: Set<String>.from(page.removedAutoKeys),
        mode: doc.mode,
      ),
    );
    final _PageSnapshot next = redoStack.removeLast();
    page.masks = next.masks;
    page.removedAutoKeys = next.removedAutoKeys;
    doc.mode = next.mode;
    notifyListeners();
  }

  /// Commits all valid documents to `cacheDir/exports/<session_uuid>/` with
  /// irreversible pixel burn-in and zero-plaintext filenames.
  Future<List<String>> commitAllExports({
    DateTime? now,
    int? pdfMaxDpi,
    int? pdfJpegQuality,
  }) async {
    final List<DocumentEntry> valid = validDocuments;
    if (valid.isEmpty) {
      throw const RedactionException(ErrorCode.errExportWriteFailed);
    }

    final int effectivePdfDpi = pdfMaxDpi ?? PolicyConstants.pdfRasterDpi;
    final int effectivePdfQuality =
        pdfJpegQuality ?? PolicyConstants.pdfJpegQuality;

    _state = SessionState.committing;
    notifyListeners();

    try {
      final CacheStats sweepStats = await _bridge.sweepExpiredCache(
        activeSessionId: _sessionUuid,
        forceAll: false,
      );
      _diagInboxRemainingCount = sweepStats.inboxRemainingCount;
      final RuntimePaths paths = await _bridge.getRuntimePaths();
      final Directory exportDir = Directory(
        '${paths.cacheDir}/exports/$_sessionUuid',
      );
      await exportDir.create(recursive: true);

      final DateTime ts = now ?? DateTime.now();
      final List<String> outPaths = <String>[];
      final List<DocumentEntry> exportedDocs = <DocumentEntry>[];
      int exportedPageCount = 0;
      final Map<MaskSource, int> maskCounts = <MaskSource, int>{};

      for (int i = 0; i < valid.length; i++) {
        final DocumentEntry doc = valid[i];
        final MediaHeader header = doc.header!;
        final List<PageEntry> includedPages = doc.pages
            .where((p) => !p.excludedFromExport)
            .toList(growable: false);
        if (includedPages.isEmpty) {
          doc.exportedPath = null;
          continue;
        }

        final String ext = FilenameGenerator.outputExtension(
          isPdf: header.isPdf,
          sourceMimeType: header.mimeType,
          imageHeight: header.height,
        );
        final String filename = FilenameGenerator.generate(
          timestamp: ts,
          extension: ext,
          batchIndex: valid.length > 1 ? i + 1 : null,
        );
        final File outFile = File('${exportDir.path}/$filename');

        if (header.isPdf) {
          final PdfImageWriter writer = await PdfImageWriter.open(outFile);
          try {
            for (final PageEntry page in includedPages) {
              final List<MaskRegion> pageMasks = activeMasksForPage(page);
              for (final MaskRegion m in pageMasks) {
                maskCounts[m.source] = (maskCounts[m.source] ?? 0) + 1;
              }
              final PageJpegResult rendered = await _bridge
                  .renderPdfPageJpegWithMasks(
                    sourceHandle: doc.sourceHandle,
                    pageIndex: page.pageIndex,
                    masks: pageMasks.map((m) => m.rect).toList(growable: false),
                    polygons: pageMasks
                        .map((m) => m.polygon)
                        .toList(growable: false),
                    maxDpi: effectivePdfDpi,
                    jpegQuality: effectivePdfQuality,
                  );
              await writer.addJpegPage(
                jpegBytes: rendered.jpegBytes,
                pageWidthPt: rendered.pageWidthPt,
                pageHeightPt: rendered.pageHeightPt,
              );
              exportedPageCount++;
            }
            await writer.finishAndAtomicReplace(outFile);
          } catch (_) {
            await writer.abort();
            rethrow;
          }
        } else if (header.height > PolicyConstants.exportMaxLongEdge) {
          // Streaming PNG export for tall screenshots (> 4096 px) to prevent OOM.
          final PageEntry page = includedPages.first;
          final List<MaskRegion> pageMasks = activeMasksForPage(page);
          for (final MaskRegion m in pageMasks) {
            maskCounts[m.source] = (maskCounts[m.source] ?? 0) + 1;
          }
          final List<NormalizedRect> rects = pageMasks
              .map((m) => m.rect)
              .toList(growable: false);
          final List<List<NormalizedPoint>?> polys = pageMasks
              .map((m) => m.polygon)
              .toList(growable: false);
          final StreamingPngEncoder png = await StreamingPngEncoder.open(
            targetFile: outFile,
            width: header.width,
            height: header.height,
          );
          try {
            const int sliceH = PolicyConstants.tileMaxHeight;
            for (int top = 0; top < header.height; top += sliceH) {
              final int curH = math.min(sliceH, header.height - top);
              final Uint8List rgb = await _bridge.renderBurnedTileRgb(
                sourceHandle: doc.sourceHandle,
                cropTop: top,
                cropHeight: curH,
                masks: rects,
                polygons: polys,
              );
              png.addRgbTile(rgbBytes: rgb, tileHeight: curH);
            }
            await png.finishAndAtomicReplace(outFile);
            exportedPageCount++;
          } catch (_) {
            await png.abort();
            rethrow;
          }
        } else {
          final PageEntry page = includedPages.first;
          final List<MaskRegion> pageMasks = activeMasksForPage(page);
          for (final MaskRegion m in pageMasks) {
            maskCounts[m.source] = (maskCounts[m.source] ?? 0) + 1;
          }
          await _bridge.commitImageBurnIn(
            sourceHandle: doc.sourceHandle,
            masks: pageMasks.map((m) => m.rect).toList(growable: false),
            polygons: pageMasks.map((m) => m.polygon).toList(growable: false),
            outPath: outFile.path,
            maxLongEdge: PolicyConstants.exportMaxLongEdge,
            jpegQuality: PolicyConstants.jpegExportQuality,
            asPng: ext == 'png',
          );
          exportedPageCount++;
        }

        doc.exportedPath = outFile.path;
        outPaths.add(outFile.path);
        exportedDocs.add(doc);
      }

      if (outPaths.isEmpty) {
        throw const RedactionException(ErrorCode.errExportWriteFailed);
      }
      _lastExportedDocs = exportedDocs;

      // Record strictly zero-plaintext aggregate counters (P1-4).
      await _statsRepo.recordExport(
        docsCount: exportedDocs.length,
        pagesCount: exportedPageCount,
        maskCountsBySource: maskCounts,
      );

      // Stay alive in EXPORTED so user can immediately fallback to Copy/Save or Re-edit.
      _state = SessionState.exported;
      notifyListeners();
      return outPaths;
    } on RedactionException {
      _state = SessionState.editing;
      notifyListeners();
      rethrow;
    } catch (_) {
      _state = SessionState.editing;
      notifyListeners();
      throw const RedactionException(ErrorCode.errExportWriteFailed);
    }
  }

  Future<void> shareExports({int? pdfMaxDpi, int? pdfJpegQuality}) async {
    final List<String> paths = await commitAllExports(
      pdfMaxDpi: pdfMaxDpi,
      pdfJpegQuality: pdfJpegQuality,
    );
    final List<DocumentEntry> exported = _lastExportedDocs;
    final bool allPdf = exported.every((d) => d.isPdf);
    final bool allImage = exported.every((d) => !d.isPdf);
    final String mime = allPdf
        ? 'application/pdf'
        : (allImage ? 'image/*' : '*/*');
    await _bridge.shareExportFiles(paths, mime);
  }

  Future<void> copySingleImageExport() async {
    if (!isActiveDocumentImage) return;
    final DocumentEntry? targetDoc = activeDocument;
    final List<String> paths = await commitAllExports();
    if (paths.isEmpty) return;
    final String targetPath = targetDoc?.exportedPath ?? paths.first;
    await _bridge.copyImageSensitive(targetPath);
  }

  Future<List<String>> saveExportsToLocal({
    int? pdfMaxDpi,
    int? pdfJpegQuality,
  }) async {
    final List<String> paths = await commitAllExports(
      pdfMaxDpi: pdfMaxDpi,
      pdfJpegQuality: pdfJpegQuality,
    );
    final List<DocumentEntry> exported = _lastExportedDocs;
    final List<String> saved = <String>[];
    for (int i = 0; i < paths.length; i++) {
      final String p = paths[i];
      final String mime = exported[i].isPdf
          ? 'application/pdf'
          : (p.endsWith('.png') ? 'image/png' : 'image/jpeg');
      saved.add(await _bridge.saveToPublicStorage(p, mime));
    }
    return saved;
  }

  Future<void> disposeSession({bool silent = false}) async {
    _cancelled = true;
    _inferenceBackend?.resetSession();
    for (final DocumentEntry doc in _documents) {
      for (final PageEntry page in doc.pages) {
        page.scrubPlaintext();
      }
      if (doc.sourceHandle >= 0) {
        try {
          await _bridge.disposeSourceHandle(doc.sourceHandle);
        } catch (_) {}
      }
    }
    _documents = <DocumentEntry>[];
    _lastExportedDocs = <DocumentEntry>[];
    _disabledSources.clear();
    _undoStacks.clear();
    _redoStacks.clear();
    _activeDocIndex = 0;
    _activePageIndex = 0;
    _detectCompletedPages = 0;
    _detectTotalPages = 0;
    _sessionUuid = '';
    _state = SessionState.disposed;
    if (!silent) {
      notifyListeners();
    }
  }
}
