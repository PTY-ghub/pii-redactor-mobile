import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const Phase0ProbeApp());
}

class Phase0ProbeApp extends StatelessWidget {
  const Phase0ProbeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PII Redactor Phase 0 Probe',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFFF6F4EF),
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF232629),
          surface: const Color(0xFFF6F4EF),
        ),
      ),
      home: const Phase0ProbeScreen(),
    );
  }
}

class Phase0ProbeScreen extends StatefulWidget {
  const Phase0ProbeScreen({super.key});

  @override
  State<Phase0ProbeScreen> createState() => _Phase0ProbeScreenState();
}

class _Phase0ProbeScreenState extends State<Phase0ProbeScreen> {
  static const MethodChannel _channel = MethodChannel(
    'io.piiredactor.mobile/phase0_probe',
  );

  Map<String, dynamic>? _status;
  final List<Map<String, dynamic>> _visionRuns = <Map<String, dynamic>>[];
  Map<String, dynamic>? _stressResult;
  Map<String, dynamic>? _lockVerifyResult;
  bool _busy = false;
  String? _lastError;

  @override
  void initState() {
    super.initState();
    _channel.setMethodCallHandler(_onNativeCallback);
    _refreshStatus();
  }

  Future<dynamic> _onNativeCallback(MethodCall call) async {
    if (!mounted) return;
    if (call.method == 'onPasteProbeResult' && call.arguments is Map) {
      final Map<String, dynamic> map = Map<String, dynamic>.from(
        call.arguments as Map<dynamic, dynamic>,
      );
      setState(() {
        _visionRuns.insert(0, map);
        _lastError = null;
      });
    } else if (call.method == 'onPasteProbeError' && call.arguments is Map) {
      final Map<String, dynamic> map = Map<String, dynamic>.from(
        call.arguments as Map<dynamic, dynamic>,
      );
      setState(() {
        _lastError = 'Paste error: ${map['errorCode']}';
      });
    }
  }

  Future<void> _refreshStatus() async {
    try {
      final dynamic res = await _channel.invokeMethod('getProbeStatus');
      if (mounted && res is Map) {
        setState(() {
          _status = Map<String, dynamic>.from(res);
          _lastError = null;
        });
      }
    } on PlatformException catch (e) {
      if (mounted) setState(() => _lastError = '${e.code}: ${e.message}');
    }
  }

  Future<void> _pickPhotoAndRunVision() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _lastError = null;
    });
    try {
      final dynamic res = await _channel.invokeMethod('pickPhotoAndRunVision');
      if (mounted && res is Map) {
        final Map<String, dynamic> map = Map<String, dynamic>.from(res);
        if (map['cancelled'] != true) {
          setState(() => _visionRuns.insert(0, map));
        }
      }
    } on PlatformException catch (e) {
      if (mounted) setState(() => _lastError = '${e.code}: ${e.message}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runLongStress() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _lastError = null;
    });
    try {
      final dynamic res = await _channel.invokeMethod(
        'runSyntheticLongImageStress',
      );
      if (mounted && res is Map) {
        setState(() => _stressResult = Map<String, dynamic>.from(res));
      }
    } on PlatformException catch (e) {
      if (mounted) setState(() => _lastError = '${e.code}: ${e.message}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verifyLockMapping() async {
    try {
      final dynamic res = await _channel.invokeMethod(
        'verifyMappedRasterAfterLock',
      );
      if (mounted && res is Map) {
        setState(() => _lockVerifyResult = Map<String, dynamic>.from(res));
      }
    } on PlatformException catch (e) {
      if (mounted) setState(() => _lastError = '${e.code}: ${e.message}');
    }
  }

  Future<void> _copyReport() async {
    final Map<String, dynamic> report = <String, dynamic>{
      'status': _status,
      'visionRuns': _visionRuns.take(5).toList(),
      'syntheticLongImageStress': _stressResult,
      'lockMappingVerify': _lockVerifyResult,
    };
    const JsonEncoder encoder = JsonEncoder.withIndent('  ');
    await Clipboard.setData(ClipboardData(text: encoder.convert(report)));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('已复制零明文探针报告（纯数值 JSON）')));
  }

  @override
  Widget build(BuildContext context) {
    final bool isIos = defaultTargetPlatform == TargetPlatform.iOS;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Phase 0 iOS 探针'),
        backgroundColor: const Color(0xFFF6F4EF),
        actions: <Widget>[
          IconButton(
            onPressed: _refreshStatus,
            icon: const Icon(Icons.refresh),
            tooltip: '刷新状态',
          ),
          IconButton(
            onPressed: _copyReport,
            icon: const Icon(Icons.copy),
            tooltip: '复制报告',
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: <Widget>[
            // Fixed, non-scrolling, unclipped, unshadowed UIPasteControl host (Probe 1)
            if (isIos)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: const <Widget>[
                    Text(
                      '探针 1：UIPasteControl（点击应无系统粘贴弹窗）',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    SizedBox(height: 8),
                    SizedBox(
                      height: 48,
                      child: UiKitView(
                        viewType: 'io.piiredactor.mobile/paste_control',
                      ),
                    ),
                  ],
                ),
              ),
            if (_busy) const LinearProgressIndicator(),
            if (_lastError != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                child: Text(
                  _lastError!,
                  style: const TextStyle(color: Colors.red),
                ),
              ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: <Widget>[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      ElevatedButton(
                        onPressed: _busy ? null : _pickPhotoAndRunVision,
                        child: const Text('相册选图跑 Vision'),
                      ),
                      ElevatedButton(
                        onPressed: _busy ? null : _runLongStress,
                        child: const Text('1290×32000 压测'),
                      ),
                      OutlinedButton(
                        onPressed: _busy ? null : _verifyLockMapping,
                        child: const Text('锁屏30s后校验映射'),
                      ),
                      OutlinedButton(
                        onPressed: _copyReport,
                        child: const Text('复制报告 JSON'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  _buildJsonCard('探针 3：系统 / 证书 / Keychain 状态', _status),
                  const SizedBox(height: 12),
                  _buildJsonCard('探针 2：1290×32000 长图压测', _stressResult),
                  const SizedBox(height: 12),
                  _buildJsonCard('探针 3：锁屏后映射校验', _lockVerifyResult),
                  const SizedBox(height: 12),
                  Text(
                    '探针 1 & 2：Vision 实测记录（共 ${_visionRuns.length} 条，零明文）',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  for (int i = 0; i < _visionRuns.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _buildJsonCard('运行 #${i + 1}', _visionRuns[i]),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildJsonCard(String title, Map<String, dynamic>? data) {
    const JsonEncoder encoder = JsonEncoder.withIndent('  ');
    return Card(
      color: Colors.white,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: const BorderSide(color: Color(0xFFE2DDD2)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            SelectableText(
              data == null ? '（尚未运行）' : encoder.convert(data),
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}
