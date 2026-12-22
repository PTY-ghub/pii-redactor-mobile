import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../bridge/native_bridge.dart';
import '../core/policy_constants.dart';
import '../core/types.dart';
import 'theme.dart';
import 'widgets/ios_paste_control_view.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({
    super.key,
    required this.onPickMedia,
    this.onPickPhotos,
    this.onPickDocuments,
    this.onImportClipboard,
    this.onCapturePaper,
    this.onOpenVault,
    required this.onOpenSettings,
    this.provisioningStatus,
    this.isPasteControlActive = true,
    this.errorCode,
    this.infoMessage,
    this.onDismissError,
    this.isLoading = false,
  });

  final VoidCallback onPickMedia;
  final VoidCallback? onPickPhotos;
  final VoidCallback? onPickDocuments;
  final VoidCallback? onImportClipboard;
  final VoidCallback? onCapturePaper;
  final VoidCallback? onOpenVault;
  final VoidCallback onOpenSettings;
  final ProvisioningStatusDto? provisioningStatus;
  final bool isPasteControlActive;
  final ErrorCode? errorCode;
  final String? infoMessage;
  final VoidCallback? onDismissError;
  final bool isLoading;

  String? _buildSigningWarnText() {
    final ProvisioningStatusDto? status = provisioningStatus;
    if (status == null || !status.isFreePersonalProfile) return null;
    if (status.remainingDays > PolicyConstants.provisioningWarnDaysThreshold) {
      return null;
    }
    final int remainingMs =
        status.expirationEpochMs - DateTime.now().millisecondsSinceEpoch;
    if (remainingMs < 24 * 3600 * 1000) {
      return '自签证书不足 24 小时（今日到期），请连接 Wi-Fi 打开 SideStore 续签';
    }
    return '自签证书剩余 ${status.remainingDays} 天，建议尽快连接 Wi-Fi 续签';
  }

  @override
  Widget build(BuildContext context) {
    final bool isIos = defaultTargetPlatform == TargetPlatform.iOS;
    final String? signingWarnText = _buildSigningWarnText();

    return Scaffold(
      backgroundColor: AppTokens.shellBg,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // Top header bar
              Row(
                children: <Widget>[
                  const BrandShutterLogo(size: 36),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'PII Redactor',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppTokens.inkPrimary,
                        fontSize: 19,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.4,
                      ),
                    ),
                  ),
                  IconButton(
                    key: const Key('btn_open_settings'),
                    tooltip: '设置',
                    onPressed: onOpenSettings,
                    constraints: const BoxConstraints(
                      minWidth: AppTokens.minTouchHeight,
                      minHeight: AppTokens.minTouchHeight,
                    ),
                    icon: const Icon(
                      Icons.tune_rounded,
                      color: AppTokens.inkPrimary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // Zero-permission offline badge
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: AppTokens.safeEmeraldTint,
                  borderRadius: BorderRadius.circular(AppTokens.radiusCapsule),
                ),
                child: Row(
                  children: <Widget>[
                    const Icon(
                      Icons.verified_user_outlined,
                      size: 18,
                      color: AppTokens.safeEmerald,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        isIos ? '零联网 · 零相机权限 · 零目录残留' : '零联网 · 零危险权限 · 原图不落盘',
                        style: const TextStyle(
                          color: AppTokens.safeEmerald,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              if (signingWarnText != null) ...<Widget>[
                const SizedBox(height: 10),
                Container(
                  key: const Key('banner_signing_expiry_warn'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: AppTokens.riskAmberTint,
                    borderRadius: BorderRadius.circular(AppTokens.radiusCard),
                    border: Border.all(color: AppTokens.riskAmberBorder),
                  ),
                  child: Row(
                    children: <Widget>[
                      const Icon(
                        Icons.schedule_rounded,
                        size: 18,
                        color: AppTokens.riskAmber,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          signingWarnText,
                          style: const TextStyle(
                            color: AppTokens.riskAmber,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              if (errorCode != null) ...<Widget>[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppTokens.dangerRedTint,
                    borderRadius: BorderRadius.circular(AppTokens.radiusCard),
                    border: Border.all(
                      color: AppTokens.dangerRed.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      const Icon(
                        Icons.error_outline_rounded,
                        color: AppTokens.dangerRed,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              errorCode!.messageZh,
                              style: const TextStyle(
                                color: AppTokens.dangerRed,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              errorCode!.code,
                              style: const TextStyle(
                                color: AppTokens.inkMuted,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (onDismissError != null)
                        IconButton(
                          onPressed: onDismissError,
                          icon: const Icon(
                            Icons.close_rounded,
                            size: 18,
                            color: AppTokens.dangerRed,
                          ),
                        ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 20),

              // Main intake card
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    color: AppTokens.cardBg,
                    borderRadius: BorderRadius.circular(AppTokens.radiusCard),
                    border: Border.all(color: AppTokens.borderSubtle),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      const Icon(
                        Icons.document_scanner_outlined,
                        size: 48,
                        color: AppTokens.inkPrimary,
                      ),
                      const SizedBox(height: 16),
                      const Text(
                        '本地离线脱敏',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: AppTokens.inkPrimary,
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.3,
                        ),
                      ),
                      const SizedBox(height: 28),
                      if (isIos) ...<Widget>[
                        FilledButton.icon(
                          key: const Key('btn_pick_photos'),
                          onPressed: isLoading
                              ? null
                              : (onPickPhotos ?? onPickMedia),
                          icon: isLoading
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.photo_library_outlined),
                          label: Text(isLoading ? '正在读取并识别…' : '选取照片（相册）'),
                        ),
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          key: const Key('btn_pick_documents'),
                          onPressed: isLoading
                              ? null
                              : (onPickDocuments ?? onPickMedia),
                          icon: const Icon(Icons.folder_open_outlined),
                          label: const Text('选取文件 / PDF'),
                        ),
                      ] else ...<Widget>[
                        FilledButton.icon(
                          key: const Key('btn_pick_media'),
                          onPressed: isLoading ? null : onPickMedia,
                          icon: isLoading
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.add_photo_alternate_outlined),
                          label: Text(
                            isLoading ? '正在读取并识别…' : '选取图片 / PDF（可多选）',
                          ),
                        ),
                        if (onImportClipboard != null ||
                            onCapturePaper != null) ...<Widget>[
                          const SizedBox(height: 10),
                          Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 8,
                            runSpacing: 8,
                            children: <Widget>[
                              if (onImportClipboard != null)
                                OutlinedButton.icon(
                                  key: const Key('btn_import_clipboard'),
                                  onPressed: isLoading
                                      ? null
                                      : onImportClipboard,
                                  icon: const Icon(
                                    Icons.content_paste_go_rounded,
                                  ),
                                  label: const Text('剪贴板导入'),
                                ),
                              if (onCapturePaper != null)
                                OutlinedButton.icon(
                                  key: const Key('btn_capture_paper'),
                                  onPressed: isLoading ? null : onCapturePaper,
                                  icon: const Icon(
                                    Icons.document_scanner_outlined,
                                  ),
                                  label: const Text('拍照直脱'),
                                ),
                            ],
                          ),
                        ],
                      ],
                      if (infoMessage != null) ...<Widget>[
                        const SizedBox(height: 12),
                        Text(
                          infoMessage!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: AppTokens.inkSecondary,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),

              // Fixed non-scrolling iOS UIPasteControl area (zero clip, zero shadow, conditional unmount).
              if (isIos) ...<Widget>[
                const SizedBox(height: 14),
                IosPasteControlView(
                  isActive: isPasteControlActive && !isLoading,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
