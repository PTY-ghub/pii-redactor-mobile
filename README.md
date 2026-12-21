# PII Redactor Mobile (`MPL-2.0`)

纯离线本地隐私脱敏移动端（Android `arm64-v8a` 先行 + Phase 2 iOS 共享底座），与桌面端姊妹仓库物理隔离。

## 核心隐私与离线承诺（v0.1）

- **零联网、零危险权限**：Release 清单物理移除 `INTERNET` 与 `ACCESS_NETWORK_STATE`，不申请相机或存储权限。
- **输入零明文落盘**：经系统「分享菜单」或系统文件选择器只读 FD 读取（不可 `seek` PDF 走 `Os.memfd_create` 纯内存匿名 FD），全局常驻 `FLAG_SECURE`。
- **真脱敏与零元数据输出**：导出时不可逆 `#000000` 像素压平、白名单清零图片元数据、纯 Dart 流式 `PdfImageWriter` 重建无文本层纯图像 PDF，输出固定零明文文件名 `TM_YYYYMMDD_HHMMSS.<ext>`。
- **硬件加密私有词库**：Android Keystore 包装随机 DEK（`allowBackup="false"`、不绑定生物识别变更、禁输入法云学习、校验失败 Fail-Closed 阻断）。

## 系统零权限核验方法

安装 Release APK 后，在手机打开：**系统设置 → 应用管理 → PII Redactor → 权限**，确认未申请任何网络、相机或存储权限；可在完全飞行模式下导入体检单/合同 PDF 验证全链路脱敏。

## 本地构建与全量门禁验证

```bash
python3 scripts/fetch_models.py
flutter pub get
dart run pigeon --input pigeons/native_bridge.dart
dart format --output=none --set-exit-if-changed lib test
flutter analyze --fatal-infos --fatal-warnings
flutter test --coverage
python3 scripts/check_lcov_threshold.py coverage/lcov.info --include lib/core/ --min-line-rate 0.85
flutter build apk --release --target-platform android-arm64
python3 scripts/verify_apk_gates.py build/app/outputs/flutter-apk/app-release.apk
```

## 开源许可

本项目采用 **Mozilla Public License 2.0 (`MPL-2.0`)**，详见 [LICENSE](LICENSE) 与 [THIRD_PARTY_LICENSES.txt](THIRD_PARTY_LICENSES.txt)。
