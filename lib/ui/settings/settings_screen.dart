import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../bridge/native_bridge.dart';
import '../../core/policy_constants.dart';
import '../../core/session_controller.dart';
import '../../core/stats/redaction_stats_repository.dart';
import '../../core/types.dart';
import '../theme.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.bridge,
    this.onOpenVault,
    this.sessionController,
    this.provisioningStatus,
  });

  final NativeHostBridge bridge;
  final VoidCallback? onOpenVault;
  final RedactionSessionController? sessionController;
  final ProvisioningStatusDto? provisioningStatus;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final RedactionStatsRepository _statsRepo;
  CacheStats _cacheStats = const CacheStats(fileCount: 0, totalBytes: 0);
  RedactionStats _stats = RedactionStats.empty;
  bool _clearing = false;

  @override
  void initState() {
    super.initState();
    _statsRepo = RedactionStatsRepository(widget.bridge);
    _refreshStats();
  }

  Future<void> _refreshStats() async {
    try {
      final CacheStats stats = await widget.bridge.sweepExpiredCache();
      widget.sessionController?.recordCacheStats(stats);
      final RedactionStats redactionStats = await _statsRepo.load();
      if (mounted) {
        setState(() {
          _cacheStats = stats;
          _stats = redactionStats;
        });
      }
    } catch (_) {}
  }

  Future<void> _resetRedactionStats() async {
    final RedactionStats cleared = await _statsRepo.reset();
    if (mounted) {
      setState(() => _stats = cleared);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已清零本地脱敏统计计数')));
    }
  }

  Future<void> _clearAllCache() async {
    setState(() => _clearing = true);
    try {
      final CacheStats stats = await widget.bridge.sweepExpiredCache(
        forceAll: true,
      );
      widget.sessionController?.recordCacheStats(stats);
      if (mounted) {
        setState(() {
          _cacheStats = stats;
          _clearing = false;
        });
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已清空全部临时导出缓存与关联剪贴板')));
      }
    } catch (_) {
      if (mounted) setState(() => _clearing = false);
    }
  }

  String _formatRemainingSigning(ProvisioningStatusDto status) {
    final int remainingMs =
        status.expirationEpochMs - DateTime.now().millisecondsSinceEpoch;
    if (remainingMs < 24 * 3600 * 1000) {
      return '不足 24 小时（今日到期）';
    }
    return '剩余 ${status.remainingDays} 天';
  }

  @override
  Widget build(BuildContext context) {
    final bool isIos = defaultTargetPlatform == TargetPlatform.iOS;
    final String mbText = (_cacheStats.totalBytes / (1024 * 1024))
        .toStringAsFixed(2);
    final ProvisioningStatusDto? prov = widget.provisioningStatus;
    final SessionDiagnosticSnapshot? diag =
        widget.sessionController?.diagnosticSnapshot;

    return Scaffold(
      backgroundColor: AppTokens.shellBg,
      appBar: AppBar(title: const Text('设置')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: <Widget>[
            // Unified entry to Encrypted Vault
            if (widget.onOpenVault != null) ...<Widget>[
              Material(
                color: AppTokens.cardBg,
                borderRadius: BorderRadius.circular(AppTokens.radiusCard),
                child: InkWell(
                  key: const Key('btn_open_vault'),
                  onTap: widget.onOpenVault,
                  borderRadius: BorderRadius.circular(AppTokens.radiusCard),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 16,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppTokens.radiusCard),
                      border: Border.all(color: AppTokens.borderSubtle),
                    ),
                    child: const Row(
                      children: <Widget>[
                        Icon(
                          Icons.lock_outline_rounded,
                          size: 20,
                          color: AppTokens.inkPrimary,
                        ),
                        SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            '加密词库',
                            style: TextStyle(
                              color: AppTokens.inkPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          color: AppTokens.inkMuted,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
            ],
            // 0. Zero-plaintext local protection counters (P1-4)
            _SectionCard(
              title: '本地保护概览',
              trailing: TextButton(
                key: const Key('btn_reset_stats'),
                onPressed: _stats.redactedDocs == 0 && _stats.totalMasks == 0
                    ? null
                    : _resetRedactionStats,
                child: const Text('清零'),
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: _StatMetric(
                      value: '${_stats.redactedDocs}',
                      label: '文档',
                    ),
                  ),
                  Expanded(
                    child: _StatMetric(
                      value: '${_stats.redactedPages}',
                      label: '页数',
                    ),
                  ),
                  Expanded(
                    child: _StatMetric(
                      value: '${_stats.totalMasks}',
                      label: '涂黑项',
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),

            // 1. Temporary cache cleanup
            _SectionCard(
              title: '临时导出缓存',
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '${_cacheStats.fileCount} 份 · $mbText MB',
                      style: const TextStyle(
                        color: AppTokens.inkPrimary,
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    key: const Key('btn_clear_cache'),
                    onPressed: _clearing ? null : _clearAllCache,
                    icon: const Icon(
                      Icons.cleaning_services_outlined,
                      size: 18,
                    ),
                    label: Text(_clearing ? '清理中…' : '清空'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),

            // 2. Zero-network permission verification summary
            _SectionCard(
              title: '零权限验真',
              child: Column(
                children: <Widget>[
                  const _KeyValueRow(label: '网络权限', value: '已移除', ok: true),
                  const SizedBox(height: 8),
                  const _KeyValueRow(label: '存储权限', value: '无', ok: true),
                  const SizedBox(height: 8),
                  _KeyValueRow(
                    label: '相机权限',
                    value: isIos ? '无（已移除）' : '仅拍照按需',
                    ok: true,
                  ),
                  const SizedBox(height: 8),
                  const _KeyValueRow(label: '生物识别', value: '本机词库锁', ok: true),
                ],
              ),
            ),

            // 3. iOS 7-day free self-signing countdown & Shortcuts guide
            if (prov != null) ...<Widget>[
              const SizedBox(height: 14),
              _SectionCard(
                title: '自签证书续航与快捷指令',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    _KeyValueRow(
                      label: '签名剩余有效期',
                      value: _formatRemainingSigning(prov),
                      ok:
                          prov.remainingDays >
                          PolicyConstants.provisioningWarnDaysThreshold,
                    ),
                    const SizedBox(height: 6),
                    _KeyValueRow(
                      label: '证书类型',
                      value: prov.isFreePersonalProfile
                          ? '免费个人自签（7 天周期）'
                          : '开发者/长期签名',
                      ok: !prov.isFreePersonalProfile,
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      '续签指引：连接 Wi-Fi 并开启 StosVPN 后，在「快捷指令」自动化中每日触发 SideStore「Refresh All Apps」即可静默续签。\n'
                      '剪贴板快捷送审（2 步）：① 新建快捷指令，勾选「在共享表单中显示」（仅图片），动作依次为「拷贝至剪贴板」→「打开 URL：piiredactor://paste」；② 在系统「设置 → PII Redactor → 从其他 App 粘贴」设为「允许」。',
                      style: TextStyle(
                        color: AppTokens.inkSecondary,
                        fontSize: 12,
                        height: 1.45,
                      ),
                    ),
                  ],
                ),
              ),
            ],

            // 4. Zero-plaintext in-memory runtime diagnostics
            if (diag != null) ...<Widget>[
              const SizedBox(height: 14),
              Material(
                color: AppTokens.cardBg,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppTokens.radiusCard),
                  side: const BorderSide(color: AppTokens.borderSubtle),
                ),
                clipBehavior: Clip.antiAlias,
                child: ExpansionTile(
                  key: const Key('panel_offline_diagnostics'),
                  title: const Text(
                    '离线运行诊断（纯内存 · 零明文）',
                    style: TextStyle(
                      color: AppTokens.inkPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                  children: <Widget>[
                    _KeyValueRow(
                      label: '推理总耗时',
                      value: '${diag.inferenceMs} ms',
                    ),
                    const SizedBox(height: 6),
                    _KeyValueRow(label: '切片数', value: '${diag.tileCount}'),
                    const SizedBox(height: 6),
                    _KeyValueRow(
                      label: '.fast 降级次数',
                      value: '${diag.fastFallbackCount}',
                    ),
                    const SizedBox(height: 6),
                    _KeyValueRow(
                      label: 'Inbox 残留文件数',
                      value: '${diag.inboxRemainingCount}',
                      ok: diag.inboxRemainingCount == 0,
                    ),
                    const SizedBox(height: 6),
                    _KeyValueRow(
                      label: '最后错误码',
                      value: diag.lastErrorCode?.code ?? 'NONE',
                      ok: diag.lastErrorCode == null,
                    ),
                    if (diag.lastNativeOsStatus != null) ...<Widget>[
                      const SizedBox(height: 6),
                      _KeyValueRow(
                        label: '原生 OSStatus',
                        value: '${diag.lastNativeOsStatus}',
                      ),
                    ],
                    if (diag.maskCountsBySource.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 8),
                      ...diag.maskCountsBySource.entries.map(
                        (MapEntry<MaskSource, int> e) => Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: _KeyValueRow(
                            label: '遮罩分类 · ${e.key.labelZh}',
                            value: '${e.value}',
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],

            const SizedBox(height: 20),
            const Center(
              child: Text(
                'io.piiredactor.mobile · v0.3.7 (10)',
                style: TextStyle(color: AppTokens.inkMuted, fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.title, required this.child, this.trailing});

  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTokens.cardBg,
        borderRadius: BorderRadius.circular(AppTokens.radiusCard),
        border: Border.all(color: AppTokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    color: AppTokens.inkPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}

class _StatMetric extends StatelessWidget {
  const _StatMetric({required this.value, required this.label});

  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      margin: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: AppTokens.shellBg,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        children: <Widget>[
          Text(
            value,
            style: const TextStyle(
              color: AppTokens.inkPrimary,
              fontSize: 22,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: const TextStyle(
              color: AppTokens.inkMuted,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _KeyValueRow extends StatelessWidget {
  const _KeyValueRow({
    required this.label,
    required this.value,
    this.ok = false,
  });

  final String label;
  final String value;
  final bool ok;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Text(
          label,
          style: const TextStyle(color: AppTokens.inkSecondary, fontSize: 13),
        ),
        const Spacer(),
        Text(
          value,
          style: TextStyle(
            color: ok ? AppTokens.safeEmerald : AppTokens.inkPrimary,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }
}
