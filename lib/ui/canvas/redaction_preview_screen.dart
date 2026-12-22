import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../bridge/native_bridge.dart';
import '../../core/policy_constants.dart';
import '../../core/session_controller.dart';
import '../../core/types.dart';
import '../theme.dart';
import 'virtualized_mask_canvas.dart';

class RedactionPreviewScreen extends StatefulWidget {
  const RedactionPreviewScreen({
    super.key,
    required this.controller,
    required this.bridge,
    required this.onClose,
    this.onAppendMedia,
    this.onAppendMediaWithKind,
  });

  final RedactionSessionController controller;
  final NativeHostBridge bridge;
  final VoidCallback onClose;
  final Future<void> Function()? onAppendMedia;
  final Future<void> Function(MediaPickKind kind)? onAppendMediaWithKind;

  @override
  State<RedactionPreviewScreen> createState() => _RedactionPreviewScreenState();
}

class _RedactionPreviewScreenState extends State<RedactionPreviewScreen> {
  CanvasTool _tool = CanvasTool.browse;
  String? _selectedMaskId;
  SuspectRegion? _selectedSuspect;
  bool _hideForCompare = false;
  bool _confirmingRiskExport = false;
  String? _pendingExportAction;
  String? _statusToast;
  final TransformationController _transformController =
      TransformationController();

  final Map<String, Uint8List> _previewCache = <String, Uint8List>{};
  final Set<String> _previewLoading = <String>{};
  final Map<String, Uint8List> _thumbCache = <String, Uint8List>{};
  final Set<String> _thumbLoading = <String>{};
  bool _queueExpanded = false;
  String? _lastActivePageKey;

  @override
  void initState() {
    super.initState();
    _queueExpanded = widget.controller.totalPageCount > 1;
    widget.controller.addListener(_onControllerChanged);
    _loadCurrentPreview();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _transformController.dispose();
    _previewCache.clear();
    _thumbCache.clear();
    PaintingBinding.instance.imageCache.clear();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final DocumentEntry? doc = widget.controller.activeDocument;
    final PageEntry? page = widget.controller.activePage;
    final String? curKey = (doc != null && page != null)
        ? '${doc.id}:${page.pageIndex}'
        : null;
    if (curKey != _lastActivePageKey) {
      _lastActivePageKey = curKey;
      _transformController.value = Matrix4.identity();
      _selectedMaskId = null;
      _selectedSuspect = null;
      _confirmingRiskExport = false;
    }
    _loadCurrentPreview();
    setState(() {});
  }

  Future<void> _loadCurrentPreview() async {
    final DocumentEntry? doc = widget.controller.activeDocument;
    final PageEntry? page = widget.controller.activePage;
    if (doc == null || page == null || doc.sourceHandle < 0) return;
    final String key = '${doc.id}:${page.pageIndex}';
    if (_previewCache.containsKey(key) || _previewLoading.contains(key)) return;
    _previewLoading.add(key);
    try {
      final Uint8List bytes = await widget.bridge.decodePreviewTile(
        doc.sourceHandle,
        pageIndex: page.pageIndex,
        maxLongEdge: PolicyConstants.previewMaxLongEdge,
      );
      if (mounted) {
        setState(() {
          if (_previewCache.length >= 6) {
            _previewCache.remove(_previewCache.keys.first);
          }
          _previewCache[key] = bytes;
        });
      }
    } catch (_) {
    } finally {
      _previewLoading.remove(key);
    }
  }

  Future<void> _ensureThumbLoaded(DocumentEntry doc, PageEntry page) async {
    if (doc.sourceHandle < 0) return;
    final String key = '${doc.id}:${page.pageIndex}';
    if (_thumbCache.containsKey(key) || _thumbLoading.contains(key)) return;
    _thumbLoading.add(key);
    try {
      final Uint8List bytes = await widget.bridge.decodePreviewTile(
        doc.sourceHandle,
        pageIndex: page.pageIndex,
        maxLongEdge: 180,
      );
      if (mounted) {
        setState(() {
          if (_thumbCache.length >= 30) {
            _thumbCache.remove(_thumbCache.keys.first);
          }
          _thumbCache[key] = bytes;
        });
      }
    } catch (_) {
    } finally {
      _thumbLoading.remove(key);
    }
  }

  void _showToast(String msg) {
    setState(() => _statusToast = msg);
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted && _statusToast == msg) {
        setState(() => _statusToast = null);
      }
    });
  }

  void _focusSuspect(SuspectRegion suspect) {
    setState(() {
      _selectedMaskId = null;
      _selectedSuspect = suspect;
    });
    if (suspect.rect == null) return;
    // Center zoom (2.2x) around suspect region.
    final Matrix4 m = Matrix4.identity()..scaleByDouble(2.2, 2.2, 1.0, 1.0);
    _transformController.value = m;
  }

  Future<({int dpi, int quality})?> _pickPdfExportPreset() async {
    int selectedPreset = 0; // 0 = 150 DPI light, 1 = 220 DPI HD
    return showModalBottomSheet<({int dpi, int quality})>(
      context: context,
      backgroundColor: AppTokens.cardBg,
      builder: (BuildContext ctx) => StatefulBuilder(
        builder: (BuildContext ctx, StateSetter setSheetState) {
          final DocumentEntry? pdfDoc = widget.controller.validDocuments
              .where((d) => d.isPdf)
              .firstOrNull;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  const Text(
                    'PDF 导出选项（纯光栅化 · 零底层文本残留）',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 12),
                  SegmentedButton<int>(
                    segments: const <ButtonSegment<int>>[
                      ButtonSegment<int>(value: 0, label: Text('轻享 150 DPI')),
                      ButtonSegment<int>(value: 1, label: Text('高清 220 DPI')),
                    ],
                    selected: <int>{selectedPreset},
                    onSelectionChanged: (Set<int> s) =>
                        setSheetState(() => selectedPreset = s.first),
                  ),
                  if (pdfDoc != null && pdfDoc.pages.length > 1) ...<Widget>[
                    const SizedBox(height: 12),
                    const Text(
                      '勾选要导出的页面：',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppTokens.inkSecondary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: List<Widget>.generate(pdfDoc.pages.length, (
                        int pIdx,
                      ) {
                        final int docIdx = widget.controller.documents.indexOf(
                          pdfDoc,
                        );
                        final bool included =
                            !pdfDoc.pages[pIdx].excludedFromExport;
                        return FilterChip(
                          label: Text('第 ${pIdx + 1} 页'),
                          selected: included,
                          onSelected: (_) {
                            widget.controller.togglePageExcluded(docIdx, pIdx);
                            setSheetState(() {});
                          },
                        );
                      }),
                    ),
                  ],
                  const SizedBox(height: 16),
                  FilledButton(
                    key: const Key('btn_confirm_pdf_export'),
                    onPressed: () => Navigator.of(ctx).pop(
                      selectedPreset == 0
                          ? (dpi: 150, quality: 78)
                          : (dpi: 220, quality: 86),
                    ),
                    child: const Text('开始烧录并导出'),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _triggerExport(String action) async {
    final DocumentEntry? doc = widget.controller.activeDocument;
    final PageEntry? page = widget.controller.activePage;
    final bool isCameraPhoto = doc?.header?.hasCameraExif ?? false;
    final bool hasBlockingRisk =
        page != null &&
        page.unreviewedSuspects.any(
          (SuspectRegion s) =>
              !(isCameraPhoto &&
                  s.reason == ReviewReason.headerOrPageLowOcrConf),
        );
    if (hasBlockingRisk && !_confirmingRiskExport) {
      setState(() {
        _confirmingRiskExport = true;
        _pendingExportAction = action;
      });
      return;
    }
    setState(() {
      _confirmingRiskExport = false;
      _pendingExportAction = null;
    });

    int? pdfDpi;
    int? pdfQuality;
    if (action != 'copy' && widget.controller.hasPdfDocument) {
      final ({int dpi, int quality})? preset = await _pickPdfExportPreset();
      if (preset == null) return;
      pdfDpi = preset.dpi;
      pdfQuality = preset.quality;
    }

    try {
      if (action == 'share') {
        await widget.controller.shareExports(
          pdfMaxDpi: pdfDpi,
          pdfJpegQuality: pdfQuality,
        );
        _showToast('已生成无元数据脱敏文件并调起分享');
      } else if (action == 'copy') {
        await widget.controller.copySingleImageExport();
        _showToast('已复制脱敏图片（已标敏感内容）');
      } else if (action == 'save') {
        final List<String> saved = await widget.controller.saveExportsToLocal(
          pdfMaxDpi: pdfDpi,
          pdfJpegQuality: pdfQuality,
        );
        final int skipped = widget.controller.excludedPageCount;
        final String summary = skipped > 0
            ? '已保存 ${saved.length} 份（已跳过 $skipped 页 · 零元数据）'
            : '已保存 ${saved.length} 份至本地相册/文档目录';
        _showToast(summary);
      }
    } on RedactionException catch (e) {
      _showToast(e.errorCode.messageZh);
    }
  }

  Future<void> _handleAppendMedia() async {
    if (defaultTargetPlatform == TargetPlatform.iOS &&
        widget.onAppendMediaWithKind != null) {
      final MediaPickKind? kind = await showModalBottomSheet<MediaPickKind>(
        context: context,
        backgroundColor: AppTokens.cardBg,
        builder: (BuildContext ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ListTile(
                key: const Key('sheet_append_photos'),
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('选取照片（相册）'),
                onTap: () => Navigator.of(ctx).pop(MediaPickKind.photos),
              ),
              ListTile(
                key: const Key('sheet_append_documents'),
                leading: const Icon(Icons.folder_open_outlined),
                title: const Text('选取文件 / PDF'),
                onTap: () => Navigator.of(ctx).pop(MediaPickKind.documents),
              ),
            ],
          ),
        ),
      );
      if (kind != null) {
        await widget.onAppendMediaWithKind!(kind);
      }
    } else if (widget.onAppendMedia != null) {
      await widget.onAppendMedia!();
    }
    if (mounted && widget.controller.totalPageCount > 1) {
      setState(() => _queueExpanded = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final RedactionSessionController ctrl = widget.controller;
    final DocumentEntry? doc = ctrl.activeDocument;
    final PageEntry? page = ctrl.activePage;
    final List<MaskRegion> activeMasks = page == null
        ? const <MaskRegion>[]
        : ctrl.activeMasksForPage(page);
    final Map<MaskSource, int> autoSourceCounts = page == null
        ? const <MaskSource, int>{}
        : ctrl.autoSourceCountsForPage(page);
    final MaskRegion? selectedMask = (_selectedMaskId == null || page == null)
        ? null
        : page.masks
              .where((m) => m.id == _selectedMaskId && !m.removed)
              .firstOrNull;
    final List<SuspectRegion> unreviewed =
        page?.unreviewedSuspects ?? const <SuspectRegion>[];
    final String? previewKey = (doc != null && page != null)
        ? '${doc.id}:${page.pageIndex}'
        : null;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (!didPop) {
          widget.onClose();
        }
      },
      child: Scaffold(
        backgroundColor: AppTokens.shellBg,
        body: SafeArea(
          child: Column(
            children: <Widget>[
              // Top bar: Back, Mode Chips, Undo/Redo
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                color: AppTokens.shellBg,
                child: Row(
                  children: <Widget>[
                    IconButton(
                      key: const Key('btn_close_canvas'),
                      tooltip: '返回',
                      onPressed: widget.onClose,
                      icon: const Icon(Icons.arrow_back_rounded),
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: RedactionMode.values.map((RedactionMode m) {
                            final bool selected = doc?.mode == m;
                            return Padding(
                              padding: const EdgeInsets.only(right: 4),
                              child: ChoiceChip(
                                key: Key('chip_mode_${m.name}'),
                                showCheckmark: false,
                                visualDensity: VisualDensity.compact,
                                labelPadding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                ),
                                label: Text(m.labelZh),
                                selected: selected,
                                selectedColor: AppTokens.inkPrimary,
                                labelStyle: TextStyle(
                                  color: selected
                                      ? Colors.white
                                      : AppTokens.inkSecondary,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                                backgroundColor: AppTokens.recessedBg,
                                side: BorderSide.none,
                                onSelected: (_) => ctrl.switchMode(m),
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                    ),
                    if (widget.onAppendMedia != null ||
                        widget.onAppendMediaWithKind != null)
                      IconButton(
                        key: const Key('btn_append_media'),
                        tooltip: '追加图片/PDF',
                        onPressed:
                            ctrl.documents.length >=
                                PolicyConstants.maxBatchFiles
                            ? null
                            : _handleAppendMedia,
                        icon: const Icon(Icons.add_photo_alternate_outlined),
                      ),
                    IconButton(
                      key: const Key('btn_undo'),
                      tooltip: '撤销',
                      onPressed: ctrl.canUndo ? ctrl.undo : null,
                      icon: const Icon(Icons.undo_rounded),
                    ),
                    IconButton(
                      key: const Key('btn_redo'),
                      tooltip: '重做',
                      onPressed: ctrl.canRedo ? ctrl.redo : null,
                      icon: const Icon(Icons.redo_rounded),
                    ),
                  ],
                ),
              ),

              // Auto-chat undo bar
              if (page != null && page.autoActivatedChat)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  color: AppTokens.safeEmeraldTint,
                  child: Row(
                    children: <Widget>[
                      const Icon(
                        Icons.chat_bubble_outline_rounded,
                        size: 16,
                        color: AppTokens.safeEmerald,
                      ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          '已自动启用聊天模式',
                          style: TextStyle(
                            color: AppTokens.safeEmerald,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      TextButton(
                        key: const Key('btn_undo_auto_chat'),
                        onPressed: () =>
                            ctrl.switchMode(RedactionMode.document),
                        child: const Text('切回文档'),
                      ),
                    ],
                  ),
                ),

              // High-risk amber banner
              if (unreviewed.isNotEmpty)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: const BoxDecoration(
                    color: AppTokens.riskAmberTint,
                    border: Border(
                      bottom: BorderSide(color: AppTokens.riskAmberBorder),
                    ),
                  ),
                  child: Row(
                    children: <Widget>[
                      const Icon(
                        Icons.warning_amber_rounded,
                        size: 18,
                        color: AppTokens.riskAmber,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          unreviewed.first.reason.titleZh,
                          style: const TextStyle(
                            color: AppTokens.riskAmber,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (unreviewed.first.reason ==
                          ReviewReason.chatUiSuspectedUnrouted)
                        TextButton(
                          onPressed: () => ctrl.switchMode(RedactionMode.chat),
                          child: const Text('一键开启聊天模式'),
                        )
                      else if (unreviewed.first.rect != null)
                        TextButton(
                          key: const Key('btn_jump_suspect'),
                          onPressed: () => _focusSuspect(unreviewed.first),
                          child: const Text('跳转核对'),
                        ),
                    ],
                  ),
                ),

              // 0-hit gentle status bar
              if (page != null &&
                  page.isReady &&
                  activeMasks.isEmpty &&
                  unreviewed.isEmpty)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  color: AppTokens.recessedBg,
                  child: const Text(
                    '未检测到自动敏感项 · 可直接导出或切换「涂黑画笔」手动补涂',
                    style: TextStyle(
                      color: AppTokens.inkSecondary,
                      fontSize: 12,
                    ),
                  ),
                ),

              // Tool selector bar: Browse/Zoom vs Blackout Brush + Hold-to-Compare
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                color: AppTokens.shellBg,
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: SegmentedButton<CanvasTool>(
                        key: const Key('seg_canvas_tool'),
                        segments: const <ButtonSegment<CanvasTool>>[
                          ButtonSegment<CanvasTool>(
                            value: CanvasTool.browse,
                            icon: Icon(Icons.pan_tool_alt_outlined, size: 16),
                            label: Text('浏览/缩放'),
                          ),
                          ButtonSegment<CanvasTool>(
                            value: CanvasTool.brush,
                            icon: Icon(Icons.brush_outlined, size: 16),
                            label: Text('涂黑画笔'),
                          ),
                        ],
                        selected: <CanvasTool>{_tool},
                        onSelectionChanged: (Set<CanvasTool> next) {
                          setState(() {
                            _tool = next.first;
                            if (_tool == CanvasTool.brush) {
                              _selectedMaskId = null;
                            }
                          });
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTapDown: (_) => setState(() => _hideForCompare = true),
                      onTapUp: (_) => setState(() => _hideForCompare = false),
                      onTapCancel: () =>
                          setState(() => _hideForCompare = false),
                      child: Container(
                        constraints: const BoxConstraints(
                          minHeight: 40,
                          minWidth: 80,
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          color: _hideForCompare
                              ? AppTokens.inkPrimary
                              : AppTokens.recessedBg,
                          borderRadius: BorderRadius.circular(
                            AppTokens.radiusCapsule,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          '按住对比',
                          style: TextStyle(
                            color: _hideForCompare
                                ? Colors.white
                                : AppTokens.inkPrimary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // Category quick-toggle bar (P0-2)
              if (autoSourceCounts.isNotEmpty)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                  color: AppTokens.shellBg,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: autoSourceCounts.entries.map((
                        MapEntry<MaskSource, int> entry,
                      ) {
                        final bool enabled = ctrl.isSourceEnabled(entry.key);
                        return Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: FilterChip(
                            key: Key('chip_cat_${entry.key.name}'),
                            selected: enabled,
                            showCheckmark: false,
                            visualDensity: VisualDensity.compact,
                            selectedColor: AppTokens.inkPrimary,
                            backgroundColor: AppTokens.recessedBg,
                            side: BorderSide.none,
                            label: Text(
                              '${entry.key.labelZh} ${entry.value}',
                              style: TextStyle(
                                color: enabled
                                    ? Colors.white
                                    : AppTokens.inkMuted,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                decoration: enabled
                                    ? TextDecoration.none
                                    : TextDecoration.lineThrough,
                              ),
                            ),
                            onSelected: (_) {
                              setState(() => _selectedMaskId = null);
                              ctrl.toggleSourceEnabled(entry.key);
                            },
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ),

              // Main virtualized canvas + floating popover
              Expanded(
                child: Stack(
                  children: <Widget>[
                    VirtualizedMaskCanvas(
                      pageWidth: page?.width ?? 1000,
                      pageHeight: page?.height ?? 1400,
                      masks: activeMasks,
                      suspects: page?.suspects ?? const <SuspectRegion>[],
                      tool: _tool,
                      selectedMaskId: _selectedMaskId,
                      hideMasksForCompare: _hideForCompare,
                      previewImageBytes: previewKey != null
                          ? _previewCache[previewKey]
                          : null,
                      transformationController: _transformController,
                      onSelectMask: (String? id) => setState(() {
                        _selectedMaskId = id;
                        if (id != null) _selectedSuspect = null;
                      }),
                      onSelectSuspect: (SuspectRegion? s) =>
                          setState(() => _selectedSuspect = s),
                      onAddManualMask: ctrl.addManualMask,
                    ),

                    // Progressive detection indicator for single & multi-file/multi-page sessions
                    if (ctrl.isDetecting)
                      Positioned(
                        top: 10,
                        left: 12,
                        right: 12,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: AppTokens.inkPrimary.withValues(alpha: 0.92),
                            borderRadius: BorderRadius.circular(
                              AppTokens.radiusCard,
                            ),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Row(
                                children: <Widget>[
                                  const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      ctrl.detectTotalPages > 1
                                          ? '正在识别 ${ctrl.detectCompletedPages} / ${ctrl.detectTotalPages} 页…'
                                          : '正在本地识别敏感项…',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: ctrl.cancelDetection,
                                    child: const Text(
                                      '取消',
                                      style: TextStyle(color: Colors.white),
                                    ),
                                  ),
                                ],
                              ),
                              if (ctrl.detectTotalPages > 1) ...<Widget>[
                                const SizedBox(height: 6),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(2),
                                  child: LinearProgressIndicator(
                                    minHeight: 3,
                                    value:
                                        ctrl.detectCompletedPages /
                                        ctrl.detectTotalPages,
                                    backgroundColor: Colors.white24,
                                    valueColor:
                                        const AlwaysStoppedAnimation<Color>(
                                          Colors.white,
                                        ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),

                    // Selected suspect action popover (P1-2)
                    if (_selectedSuspect != null && !_selectedSuspect!.reviewed)
                      Positioned(
                        bottom: 14,
                        left: 16,
                        right: 16,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: AppTokens.riskAmberTint,
                            borderRadius: BorderRadius.circular(
                              AppTokens.radiusCard,
                            ),
                            border: Border.all(
                              color: AppTokens.riskAmberBorder,
                            ),
                          ),
                          child: Row(
                            children: <Widget>[
                              const Icon(
                                Icons.warning_amber_rounded,
                                color: AppTokens.riskAmber,
                                size: 18,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  _selectedSuspect!.reason.titleZh,
                                  style: const TextStyle(
                                    color: AppTokens.riskAmber,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              TextButton(
                                key: const Key('btn_ignore_suspect'),
                                onPressed: () {
                                  final String id = _selectedSuspect!.id;
                                  setState(() => _selectedSuspect = null);
                                  ctrl.markSuspectReviewed(id);
                                },
                                child: const Text('忽略'),
                              ),
                              FilledButton(
                                key: const Key('btn_mask_suspect'),
                                style: FilledButton.styleFrom(
                                  backgroundColor: AppTokens.inkPrimary,
                                ),
                                onPressed: () {
                                  final SuspectRegion s = _selectedSuspect!;
                                  setState(() => _selectedSuspect = null);
                                  ctrl.convertSuspectToMask(s);
                                },
                                child: const Text('一键涂黑'),
                              ),
                            ],
                          ),
                        ),
                      ),

                    // Selected mask secondary-confirmation popover
                    if (selectedMask != null)
                      Positioned(
                        bottom: 14,
                        left: 16,
                        right: 16,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: AppTokens.cardBg,
                            borderRadius: BorderRadius.circular(
                              AppTokens.radiusCard,
                            ),
                            border: Border.all(color: AppTokens.borderSubtle),
                            boxShadow: const <BoxShadow>[
                              BoxShadow(
                                color: Color(0x1F000000),
                                blurRadius: 12,
                                offset: Offset(0, 4),
                              ),
                            ],
                          ),
                          child: Row(
                            children: <Widget>[
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: AppTokens.recessedBg,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  selectedMask.source.labelZh,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              const Spacer(),
                              if (selectedMask.source.isTextBased &&
                                  (selectedMask.matchedText?.isNotEmpty ??
                                      false))
                                TextButton(
                                  key: const Key('btn_add_allowlist'),
                                  onPressed: () async {
                                    final String id = selectedMask.id;
                                    setState(() => _selectedMaskId = null);
                                    await ctrl.addMaskTextToAllowlist(id);
                                    _showToast('已加入白名单并刷新遮罩');
                                  },
                                  child: const Text('加入白名单'),
                                ),
                              FilledButton(
                                key: const Key('btn_remove_mask'),
                                style: FilledButton.styleFrom(
                                  backgroundColor: AppTokens.inkPrimary,
                                ),
                                onPressed: () {
                                  final String id = selectedMask.id;
                                  setState(() => _selectedMaskId = null);
                                  ctrl.removeMask(id);
                                },
                                child: const Text('移除遮罩'),
                              ),
                            ],
                          ),
                        ),
                      ),

                    if (_statusToast != null)
                      Positioned(
                        top: 12,
                        left: 20,
                        right: 20,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: AppTokens.inkPrimary,
                            borderRadius: BorderRadius.circular(
                              AppTokens.radiusCapsule,
                            ),
                          ),
                          child: Text(
                            _statusToast!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),

              // Pre-export unreviewed risk confirmation strip
              if (_confirmingRiskExport)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  color: AppTokens.riskAmberTint,
                  child: Row(
                    children: <Widget>[
                      const Expanded(
                        child: Text(
                          '当前页仍有未核对的高风险区域，确认继续导出？',
                          style: TextStyle(
                            color: AppTokens.riskAmber,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () =>
                            setState(() => _confirmingRiskExport = false),
                        child: const Text('返回核对'),
                      ),
                      FilledButton(
                        key: const Key('btn_confirm_risk_export'),
                        onPressed: () =>
                            _triggerExport(_pendingExportAction ?? 'share'),
                        child: const Text('继续导出'),
                      ),
                    ],
                  ),
                ),

              // Multi-page / Multi-document batch queue panel (P0-4)
              if (ctrl.documents.length > 1 ||
                  (doc != null && doc.pages.length > 1))
                Container(
                  decoration: const BoxDecoration(
                    color: AppTokens.cardBg,
                    border: Border(
                      top: BorderSide(color: AppTokens.borderSubtle),
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      InkWell(
                        key: const Key('btn_toggle_queue_panel'),
                        onTap: () =>
                            setState(() => _queueExpanded = !_queueExpanded),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 5,
                          ),
                          child: Row(
                            children: <Widget>[
                              const Icon(
                                Icons.view_carousel_outlined,
                                size: 16,
                                color: AppTokens.inkSecondary,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  ctrl.excludedPageCount > 0
                                      ? '批量队列 · 共 ${ctrl.totalPageCount} 页 · 涂黑 ${ctrl.totalActiveMaskCount} 处 · 已跳过 ${ctrl.excludedPageCount} 页'
                                      : '批量队列 · 共 ${ctrl.totalPageCount} 页 · 涂黑 ${ctrl.totalActiveMaskCount} 处',
                                  style: const TextStyle(
                                    color: AppTokens.inkSecondary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              Icon(
                                _queueExpanded
                                    ? Icons.expand_more_rounded
                                    : Icons.expand_less_rounded,
                                size: 18,
                                color: AppTokens.inkMuted,
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (_queueExpanded)
                        SizedBox(
                          height: 86,
                          child: ListView(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                            children: _buildThumbnailQueueCards(ctrl),
                          ),
                        )
                      else
                        SizedBox(
                          height: 44,
                          child: ListView(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                            children: _buildFilmstripChips(ctrl),
                          ),
                        ),
                    ],
                  ),
                ),

              // 3-way export action bar
              Container(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                decoration: const BoxDecoration(
                  color: AppTokens.shellBg,
                  border: Border(
                    top: BorderSide(color: AppTokens.borderSubtle),
                  ),
                ),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      flex: 2,
                      child: FilledButton.icon(
                        key: const Key('btn_export_share'),
                        onPressed: ctrl.state == SessionState.committing
                            ? null
                            : () => _triggerExport('share'),
                        icon: const Icon(Icons.ios_share_rounded, size: 18),
                        label: Text(
                          ctrl.validDocuments.length > 1
                              ? '分享 (${ctrl.validDocuments.length})'
                              : '分享',
                        ),
                      ),
                    ),
                    if (ctrl.isActiveDocumentImage) ...<Widget>[
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton(
                          key: const Key('btn_export_copy'),
                          onPressed: ctrl.state == SessionState.committing
                              ? null
                              : () => _triggerExport('copy'),
                          child: const Text('复制', maxLines: 1),
                        ),
                      ),
                    ],
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton(
                        key: const Key('btn_export_save'),
                        onPressed: ctrl.state == SessionState.committing
                            ? null
                            : () => _triggerExport('save'),
                        child: const Text('保存'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildThumbnailQueueCards(RedactionSessionController ctrl) {
    final List<Widget> cards = <Widget>[];
    for (int d = 0; d < ctrl.documents.length; d++) {
      final DocumentEntry doc = ctrl.documents[d];
      if (doc.hasFailed) {
        cards.add(
          Container(
            width: 82,
            margin: const EdgeInsets.only(right: 8),
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: AppTokens.dangerRedTint,
              borderRadius: BorderRadius.circular(10),
            ),
            alignment: Alignment.center,
            child: Text(
              '文件${d + 1}\n已拦截',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: AppTokens.dangerRed,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        );
        continue;
      }
      for (int p = 0; p < doc.pages.length; p++) {
        final PageEntry page = doc.pages[p];
        final bool active =
            d == ctrl.activeDocIndex && p == ctrl.activePageIndex;
        final bool excluded = page.excludedFromExport;
        final bool hasRisk = page.unreviewedSuspects.isNotEmpty;
        final int hits = ctrl.activeMasksForPage(page).length;
        final String key = '${doc.id}:${page.pageIndex}';
        final Uint8List? thumb = _thumbCache[key];
        if (thumb == null) {
          _ensureThumbLoaded(doc, page);
        }
        final String label = ctrl.documents.length > 1
            ? (doc.pages.length > 1 ? '件${d + 1}·P${p + 1}' : '图${d + 1}')
            : 'P${p + 1}';

        cards.add(
          GestureDetector(
            key: Key('queue_card_${d}_$p'),
            onTap: () => ctrl.selectDocumentAndPage(d, p),
            child: Opacity(
              opacity: excluded ? 0.45 : 1.0,
              child: Container(
                width: 76,
                margin: const EdgeInsets.only(right: 8),
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: AppTokens.shellBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: active
                        ? AppTokens.inkPrimary
                        : (hasRisk
                              ? AppTokens.riskAmber
                              : AppTokens.borderSubtle),
                    width: active ? 2 : 1,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Expanded(
                      child: Stack(
                        fit: StackFit.expand,
                        children: <Widget>[
                          ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: thumb != null
                                ? Image.memory(thumb, fit: BoxFit.cover)
                                : Container(
                                    color: AppTokens.recessedBg,
                                    alignment: Alignment.center,
                                    child: Text(
                                      label,
                                      style: const TextStyle(
                                        fontSize: 10,
                                        color: AppTokens.inkMuted,
                                      ),
                                    ),
                                  ),
                          ),
                          Positioned(
                            top: 2,
                            right: 2,
                            child: GestureDetector(
                              key: Key('btn_exclude_${d}_$p'),
                              onTap: () => ctrl.togglePageExcluded(d, p),
                              child: Container(
                                padding: const EdgeInsets.all(2),
                                decoration: BoxDecoration(
                                  color: excluded
                                      ? AppTokens.inkPrimary
                                      : Colors.black54,
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  excluded
                                      ? Icons.add_rounded
                                      : Icons.close_rounded,
                                  size: 12,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      excluded
                          ? '$label·跳过'
                          : (hasRisk ? '$label·!' : '$label·$hits处'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: hasRisk
                            ? AppTokens.riskAmber
                            : AppTokens.inkPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      }
    }
    return cards;
  }

  List<Widget> _buildFilmstripChips(RedactionSessionController ctrl) {
    final List<Widget> chips = <Widget>[];
    for (int d = 0; d < ctrl.documents.length; d++) {
      final DocumentEntry doc = ctrl.documents[d];
      if (doc.hasFailed) {
        chips.add(
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: Chip(
              backgroundColor: AppTokens.dangerRedTint,
              label: Text(
                '文件${d + 1} 已拦截',
                style: const TextStyle(
                  color: AppTokens.dangerRed,
                  fontSize: 11,
                ),
              ),
            ),
          ),
        );
        continue;
      }
      for (int p = 0; p < doc.pages.length; p++) {
        final PageEntry page = doc.pages[p];
        final bool active =
            d == ctrl.activeDocIndex && p == ctrl.activePageIndex;
        final bool hasRisk = page.unreviewedSuspects.isNotEmpty;
        final String label = ctrl.documents.length > 1
            ? '件${d + 1}-P${p + 1}'
            : '第 ${p + 1} 页';
        chips.add(
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: ChoiceChip(
              selected: active,
              selectedColor: AppTokens.inkPrimary,
              backgroundColor: hasRisk
                  ? AppTokens.riskAmberTint
                  : AppTokens.cardBg,
              label: Text(
                hasRisk ? '$label · 核对' : label,
                style: TextStyle(
                  color: active
                      ? Colors.white
                      : (hasRisk ? AppTokens.riskAmber : AppTokens.inkPrimary),
                  fontSize: 12,
                ),
              ),
              onSelected: (_) => ctrl.selectDocumentAndPage(d, p),
            ),
          ),
        );
      }
    }
    return chips;
  }
}
