import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'bridge/native_bridge.dart';
import 'bridge/native_bridge.g.dart';
import 'core/inference_backend.dart';
import 'core/preferences/ui_preferences_repository.dart';
import 'core/session_controller.dart';
import 'core/types.dart';
import 'core/vault/vault_repository.dart';
import 'ui/canvas/redaction_preview_screen.dart';
import 'ui/home_screen.dart';
import 'ui/settings/settings_screen.dart';
import 'ui/theme.dart';
import 'ui/vault/vault_screen.dart';

FrameInferenceBackend _createPlatformInferenceBackend(NativeHostBridge bridge) {
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    return VisionFrameInferenceBackend(api: VisionInferenceHostApi());
  }
  if (defaultTargetPlatform == TargetPlatform.android) {
    return OnnxFrameInferenceBackend(
      api: OnnxInferenceHostApi(),
      resolveModelsDir: () async => (await bridge.getRuntimePaths()).modelsDir,
    );
  }
  return const NoopFrameInferenceBackend();
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (kReleaseMode) {
    debugPrint = (String? message, {int? wrapWidth}) {};
  }
  FlutterError.onError = (FlutterErrorDetails details) {
    if (!kReleaseMode) {
      FlutterError.presentError(details);
    }
  };
  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    return true;
  };
  final PigeonNativeHostBridge bridge = PigeonNativeHostBridge();
  runApp(
    PiiRedactorApp(
      bridge: bridge,
      inferenceBackend: _createPlatformInferenceBackend(bridge),
    ),
  );
}

class PiiRedactorApp extends StatefulWidget {
  const PiiRedactorApp({
    super.key,
    required this.bridge,
    this.inferenceBackend,
  });

  final NativeHostBridge bridge;
  final FrameInferenceBackend? inferenceBackend;

  @override
  State<PiiRedactorApp> createState() => _PiiRedactorAppState();
}

class _PiiRedactorAppState extends State<PiiRedactorApp>
    implements NativeIntakeFlutterApi {
  late final VaultRepository _vaultRepo;
  late final UiPreferencesRepository _uiPrefsRepo;
  late final RedactionSessionController _sessionController;
  late final AppLifecycleListener _lifecycleListener;
  final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();
  GlassThemeMode _themeMode = GlassThemeMode.clear;
  ErrorCode? _homeError;
  String? _homeInfo;
  ProvisioningStatusDto? _provisioningStatus;
  bool _isPreviewOpen = false;
  bool _isOverlayRouteOpen = false;

  @override
  void initState() {
    super.initState();
    _vaultRepo = VaultRepository(widget.bridge);
    _uiPrefsRepo = UiPreferencesRepository(widget.bridge);
    _sessionController = RedactionSessionController(
      bridge: widget.bridge,
      vaultRepository: _vaultRepo,
      inferenceBackend: widget.inferenceBackend,
    )..addListener(_onSessionStateChanged);

    unawaited(
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge)
          .catchError((_) {}),
    );
    _loadUiPreferences();

    _lifecycleListener = AppLifecycleListener(
      onResume: () {
        widget.bridge
            .sweepExpiredCache(activeSessionId: _sessionController.sessionUuid)
            .then(_sessionController.recordCacheStats)
            .catchError((_) {});
        _refreshProvisioningStatus();
      },
    );

    // Register typed Pigeon @FlutterApi intake channel before consuming cold handles.
    try {
      NativeIntakeFlutterApi.setUp(this);
    } catch (_) {}

    // Cold-start cache sweep, provisioning status check & pending intake handles.
    widget.bridge
        .sweepExpiredCache()
        .then(_sessionController.recordCacheStats)
        .catchError((_) {});
    _refreshProvisioningStatus();
    _consumeColdIntakeHandles();
  }

  @override
  void dispose() {
    try {
      NativeIntakeFlutterApi.setUp(null);
    } catch (_) {}
    _lifecycleListener.dispose();
    _sessionController.removeListener(_onSessionStateChanged);
    _sessionController.disposeSession(silent: true);
    _sessionController.dispose();
    super.dispose();
  }

  Future<void> _loadUiPreferences() async {
    final GlassThemeMode loaded = await _uiPrefsRepo.load();
    if (mounted && loaded != _themeMode) {
      setState(() => _themeMode = loaded);
    }
  }

  void _onThemeModeChanged(GlassThemeMode next) {
    if (next == _themeMode) return;
    setState(() => _themeMode = next);
    unawaited(_uiPrefsRepo.save(next));
  }

  void _refreshProvisioningStatus() {
    if (defaultTargetPlatform != TargetPlatform.iOS) return;
    widget.bridge
        .getProvisioningStatus()
        .then((ProvisioningStatusDto? status) {
          if (mounted) {
            setState(() => _provisioningStatus = status);
          }
        })
        .catchError((_) {});
  }

  void _onSessionStateChanged() {
    if (!mounted) return;
    if (_sessionController.state == SessionState.failed) {
      setState(() => _homeError = _sessionController.sessionError);
    } else {
      setState(() {});
    }
  }

  @override
  void onIncomingIntakeHandles(List<int> sourceHandles) {
    if (!mounted || sourceHandles.isEmpty) return;
    unawaited(_handleHotIncomingHandles(sourceHandles));
  }

  @override
  void onIntakeError(String errorCode) {
    if (!mounted) return;
    final ErrorCode code = ErrorCode.fromNativeCode(errorCode);
    _sessionController.recordDiagnosticError(code);
    setState(() => _homeError = code);
    final BuildContext? ctx = _navKey.currentContext;
    if (ctx != null && _isPreviewOpen) {
      unawaited(
        showDialog<void>(
          context: ctx,
          builder: (BuildContext dCtx) => AlertDialog(
            title: const Text('导入未完成'),
            content: Text(code.messageZh),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dCtx).pop(),
                child: const Text('知道了'),
              ),
            ],
          ),
        ),
      );
    }
  }

  Future<void> _handleHotIncomingHandles(List<int> handles) async {
    if (_isPreviewOpen && _sessionController.state == SessionState.editing) {
      final BuildContext? ctx = _navKey.currentContext;
      if (ctx != null) {
        final String? choice = await showDialog<String>(
          context: ctx,
          barrierDismissible: false,
          builder: (BuildContext dCtx) => AlertDialog(
            title: const Text('收到新文件'),
            content: const Text('当前画布仍有未导出的编辑内容，请选择如何处理新导入的文件：'),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dCtx).pop('replace'),
                child: const Text('放弃未保存编辑并新建会话'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dCtx).pop('append'),
                child: const Text('追加到当前会话'),
              ),
            ],
          ),
        );
        if (!mounted) return;
        if (choice == 'append') {
          final ErrorCode? err = await _sessionController.appendHandles(
            handles,
            backgroundDetection: true,
          );
          if (err != null && mounted) {
            _sessionController.recordDiagnosticError(err);
            setState(() => _homeError = err);
          }
          return;
        }
      }
    }
    await _startHandles(handles);
  }

  Future<void> _consumeColdIntakeHandles() async {
    try {
      final List<int> handles = await widget.bridge
          .consumePendingIntakeHandles();
      if (handles.isNotEmpty) {
        await _startHandles(handles);
      }
    } catch (_) {}
  }

  Future<void> _pickMedia({MediaPickKind kind = MediaPickKind.any}) async {
    setState(() {
      _homeError = null;
      _homeInfo = null;
    });
    try {
      final List<int> handles = await widget.bridge.pickMediaSources(
        allowMultiple: true,
        kind: kind,
      );
      if (handles.isNotEmpty) {
        await _startHandles(handles);
      }
    } on RedactionException catch (e) {
      _sessionController.recordDiagnosticError(
        e.errorCode,
        nativeOsStatus: e.nativeOsStatus,
      );
      if (mounted) {
        setState(() => _homeError = e.errorCode);
      }
    } catch (_) {
      _sessionController.recordDiagnosticError(ErrorCode.errUnknownNative);
      if (mounted) {
        setState(() => _homeError = ErrorCode.errUnknownNative);
      }
    }
  }

  Future<void> _importFromClipboard() async {
    setState(() {
      _homeError = null;
      _homeInfo = null;
    });
    try {
      final int? handle = await widget.bridge.importImageFromClipboard();
      if (handle == null) {
        if (mounted) {
          setState(() => _homeInfo = '剪贴板暂无图片');
        }
        return;
      }
      await _startHandles(<int>[handle]);
    } on RedactionException catch (e) {
      _sessionController.recordDiagnosticError(
        e.errorCode,
        nativeOsStatus: e.nativeOsStatus,
      );
      if (mounted) {
        setState(() => _homeError = e.errorCode);
      }
    } catch (_) {
      _sessionController.recordDiagnosticError(ErrorCode.errUnknownNative);
      if (mounted) {
        setState(() => _homeError = ErrorCode.errUnknownNative);
      }
    }
  }

  Future<void> _capturePaperDocument() async {
    setState(() {
      _homeError = null;
      _homeInfo = null;
    });
    try {
      final int? handle = await widget.bridge.capturePaperDocumentInMemory();
      if (handle == null) {
        return;
      }
      await _startHandles(<int>[handle]);
    } on RedactionException catch (e) {
      _sessionController.recordDiagnosticError(
        e.errorCode,
        nativeOsStatus: e.nativeOsStatus,
      );
      if (mounted) {
        setState(() => _homeError = e.errorCode);
      }
    } catch (_) {
      _sessionController.recordDiagnosticError(ErrorCode.errUnknownNative);
      if (mounted) {
        setState(() => _homeError = ErrorCode.errUnknownNative);
      }
    }
  }

  Future<void> _startHandles(List<int> handles) async {
    await _sessionController.startSessionFromHandles(
      handles,
      backgroundDetection: true,
    );
    if (!mounted) return;
    if (_sessionController.state == SessionState.editing ||
        _sessionController.state == SessionState.detecting) {
      if (_isPreviewOpen) return;
      setState(() => _isPreviewOpen = true);
      try {
        await _navKey.currentState?.push(
          MaterialPageRoute<void>(
            builder: (_) => RedactionPreviewScreen(
              controller: _sessionController,
              bridge: widget.bridge,
              onAppendMedia: () => _appendMoreMedia(MediaPickKind.any),
              onAppendMediaWithKind: _appendMoreMedia,
              onClose: () async {
                await _sessionController.disposeSession();
                _navKey.currentState?.pop();
              },
            ),
          ),
        );
      } finally {
        if (mounted) {
          setState(() => _isPreviewOpen = false);
        } else {
          _isPreviewOpen = false;
        }
      }
    }
  }

  Future<void> _appendMoreMedia(MediaPickKind kind) async {
    try {
      final List<int> handles = await widget.bridge.pickMediaSources(
        allowMultiple: true,
        kind: kind,
      );
      if (handles.isNotEmpty) {
        await _sessionController.appendHandles(
          handles,
          backgroundDetection: true,
        );
      }
    } catch (_) {}
  }

  Future<void> _openSettings() async {
    setState(() => _isOverlayRouteOpen = true);
    try {
      await _navKey.currentState?.push(
        MaterialPageRoute<void>(
          builder: (_) => SettingsScreen(
            bridge: widget.bridge,
            sessionController: _sessionController,
            provisioningStatus: _provisioningStatus,
            onThemeModeChanged: _onThemeModeChanged,
            onOpenVault: () => _navKey.currentState?.push(
              MaterialPageRoute<void>(
                builder: (_) => VaultScreen(
                  vaultRepository: _vaultRepo,
                  onAuthenticateReveal:
                      widget.bridge.authenticateForVaultReveal,
                  onShareBackup: (String path) =>
                      widget.bridge.shareExportFiles(<String>[
                        path,
                      ], 'application/octet-stream'),
                  onSaveBackup: (String path) async {
                    await widget.bridge.saveToPublicStorage(
                      path,
                      'application/octet-stream',
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isOverlayRouteOpen = false);
      } else {
        _isOverlayRouteOpen = false;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isBusy =
        _sessionController.state == SessionState.ingesting ||
        _sessionController.state == SessionState.detecting;

    final bool disableAnimations = View.of(context)
        .platformDispatcher
        .accessibilityFeatures
        .disableAnimations;

    return MaterialApp(
      navigatorKey: _navKey,
      debugShowCheckedModeBanner: false,
      title: 'PII Redactor',
      theme: AppTokens.buildTheme(_themeMode),
      themeAnimationDuration: disableAnimations
          ? Duration.zero
          : AppTokens.themeDuration,
      home: HomeScreen(
        onPickMedia: () => _pickMedia(kind: MediaPickKind.any),
        onPickPhotos: () => _pickMedia(kind: MediaPickKind.photos),
        onPickDocuments: () => _pickMedia(kind: MediaPickKind.documents),
        onImportClipboard: _importFromClipboard,
        onCapturePaper: _capturePaperDocument,
        onOpenSettings: _openSettings,
        provisioningStatus: _provisioningStatus,
        isPasteControlActive: !_isPreviewOpen && !_isOverlayRouteOpen,
        errorCode: _homeError,
        infoMessage: _homeInfo,
        onDismissError: () => setState(() => _homeError = null),
        isLoading: isBusy,
      ),
    );
  }
}
