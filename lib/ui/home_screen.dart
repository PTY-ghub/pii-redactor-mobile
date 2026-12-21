import 'package:material_ui/material_ui.dart';

import '../core/types.dart';
import 'theme.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({
    super.key,
    required this.onPickMedia,
    this.onImportClipboard,
    this.onCapturePaper,
    this.onOpenVault,
    required this.onOpenSettings,
    this.errorCode,
    this.infoMessage,
    this.onDismissError,
    this.isLoading = false,
  });

  final VoidCallback onPickMedia;
  final VoidCallback? onImportClipboard;
  final VoidCallback? onCapturePaper;
  final VoidCallback? onOpenVault;
  final VoidCallback onOpenSettings;
  final ErrorCode? errorCode;
  final String? infoMessage;
  final VoidCallback? onDismissError;
  final bool isLoading;

  @override
  Widget build(BuildContext context) {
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
                child: const Row(
                  children: <Widget>[
                    Icon(
                      Icons.verified_user_outlined,
                      size: 18,
                      color: AppTokens.safeEmerald,
                    ),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '零联网 · 零危险权限 · 原图不落盘',
                        style: TextStyle(
                          color: AppTokens.safeEmerald,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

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
                        label: Text(isLoading ? '正在读取并识别…' : '选取图片 / PDF（可多选）'),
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
                                onPressed: isLoading ? null : onImportClipboard,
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
            ],
          ),
        ),
      ),
    );
  }
}
