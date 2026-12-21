import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'bridge/native_bridge.dart';
import 'core/session_controller.dart';
import 'core/types.dart';
import 'core/vault/vault_repository.dart';
import 'ui/canvas/redaction_preview_screen.dart';
import 'ui/home_screen.dart';
import 'ui/settings/settings_screen.dart';
import 'ui/theme.dart';
import 'ui/vault/vault_screen.dart';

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
  runApp(PiiRedactorApp(bridge: PigeonNativeHostBridge()));
}

class PiiRedactorApp extends StatefulWidget {
  const PiiRedactorApp({super.key, required this.bridge});

  final NativeHostBridge bridge;

  @override
  State<PiiRedactorApp> createState() => _PiiRedactorAppState();
}

class _PiiRedactorAppState extends State<PiiRedactorApp> {
  static const EventChannel _shareChannel = EventChannel(
    'io.piiredactor.mobile/share_events',
  );

  late final VaultRepository _vaultRepo;
  late final RedactionSessionController _sessionController;
  late final AppLifecycleListener _lifecycleListener;
  final ValueNotifier<bool> _hideVaultPlaintext = ValueNotifier<bool>(false);
  final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();
  StreamSubscription<dynamic>? _shareSub;
  ErrorCode? _homeError;
  String? _homeInfo;

  @override
  void initState() {
    super.initState();
    _vaultRepo = VaultRepository(widget.bridge);
    _sessionController = RedactionSessionController(
      bridge: widget.bridge,
      vaultRepository: _vaultRepo,
    )..addListener(_onSessionStateChanged);

    _lifecycleListener = AppLifecycleListener(
      onInactive: () => _hideVaultPlaintext.value = true,
      onPause: () => _hideVaultPlaintext.value = true,
      onResume: () {
        _hideVaultPlaintext.value = false;
        widget.bridge
            .sweepExpiredCache(activeSessionId: _sessionController.sessionUuid)
            .ignore();
      },
    );

    // Cold-start cache sweep & pending share intake
    widget.bridge.sweepExpiredCache().ignore();
    _consumeColdShares();
    _listenHotShares();
  }

  @override
  void dispose() {
    _shareSub?.cancel();
    _lifecycleListener.dispose();
    _sessionController.removeListener(_onSessionStateChanged);
    _sessionController.disposeSession(silent: true);
    _sessionController.dispose();
    _hideVaultPlaintext.dispose();
    super.dispose();
  }

  void _onSessionStateChanged() {
    if (!mounted) return;
    if (_sessionController.state == SessionState.failed) {
      setState(() => _homeError = _sessionController.sessionError);
    } else {
      setState(() {});
    }
  }

  Future<void> _consumeColdShares() async {
    try {
      final List<int> handles = await widget.bridge
          .consumePendingShareHandles();
      if (handles.isNotEmpty) {
        await _startHandles(handles);
      }
    } catch (_) {}
  }

  void _listenHotShares() {
    try {
      _shareSub = _shareChannel.receiveBroadcastStream().listen((
        dynamic event,
      ) {
        if (event is List) {
          final List<int> handles = event
              .map((dynamic e) => (e as num).toInt())
              .toList();
          if (handles.isNotEmpty) {
            _startHandles(handles);
          }
        }
      }, onError: (_) {});
    } catch (_) {}
  }

  Future<void> _pickMedia() async {
    setState(() {
      _homeError = null;
      _homeInfo = null;
    });
    try {
      final List<int> handles = await widget.bridge.pickMediaSources(
        allowMultiple: true,
      );
      if (handles.isNotEmpty) {
        await _startHandles(handles);
      }
    } on RedactionException catch (e) {
      if (mounted) {
        setState(() => _homeError = e.errorCode);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _homeError = ErrorCode.errMediaCorrupt);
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
      if (mounted) {
        setState(() => _homeError = e.errorCode);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _homeError = ErrorCode.errMediaCorrupt);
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
      if (mounted) {
        setState(() => _homeError = e.errorCode);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _homeError = ErrorCode.errMediaCorrupt);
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
      await _navKey.currentState?.push(
        MaterialPageRoute<void>(
          builder: (_) => RedactionPreviewScreen(
            controller: _sessionController,
            bridge: widget.bridge,
            onAppendMedia: _appendMoreMedia,
            onClose: () async {
              await _sessionController.disposeSession();
              _navKey.currentState?.pop();
            },
          ),
        ),
      );
    }
  }

  Future<void> _appendMoreMedia() async {
    try {
      final List<int> handles = await widget.bridge.pickMediaSources(
        allowMultiple: true,
      );
      if (handles.isNotEmpty) {
        await _sessionController.appendHandles(
          handles,
          backgroundDetection: true,
        );
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final bool isBusy =
        _sessionController.state == SessionState.ingesting ||
        _sessionController.state == SessionState.detecting;

    return MaterialApp(
      navigatorKey: _navKey,
      debugShowCheckedModeBanner: false,
      title: 'PII Redactor',
      theme: AppTokens.buildTheme(),
      home: HomeScreen(
        onPickMedia: _pickMedia,
        onImportClipboard: _importFromClipboard,
        onCapturePaper: _capturePaperDocument,
        onOpenSettings: () => _navKey.currentState?.push(
          MaterialPageRoute<void>(
            builder: (_) => SettingsScreen(
              bridge: widget.bridge,
              onOpenVault: () => _navKey.currentState?.push(
                MaterialPageRoute<void>(
                  builder: (_) => VaultScreen(
                    vaultRepository: _vaultRepo,
                    hidePlaintextNotifier: _hideVaultPlaintext,
                    onAuthenticateReveal:
                        widget.bridge.authenticateForVaultReveal,
                  ),
                ),
              ),
            ),
          ),
        ),
        errorCode: _homeError,
        infoMessage: _homeInfo,
        onDismissError: () => setState(() => _homeError = null),
        isLoading: isBusy,
      ),
    );
  }
}
