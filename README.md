# PII Redactor Mobile (`MPL-2.0`)

纯离线本地隐私脱敏移动端（Android `arm64-v8a` + iOS `arm64` 双端共享 Flutter/Dart AOT 核心），与桌面端姊妹仓库物理隔离。

## 核心隐私与离线承诺

- **零联网、最小权限**：
  - Android Release 清单物理移除 `INTERNET` 与 `ACCESS_NETWORK_STATE`，不申请存储权限；v0.3 仅在「拍照直脱」按需申请相机权限。
  - iOS Release 清单零网络、零相机、零麦克风、零定位、零相册读权限（仅保存到相册时按需申请 `.addOnly`），禁用 `LSSupportsOpeningDocumentsInPlace` 与 `UIFileSharingEnabled`。
- **输入零目录残留与本机防线**：
  - Android：只读 FD / `Os.memfd_create` 匿名内存 FD + `FLAG_SECURE` + `allowBackup="false"`。
  - iOS：`Documents/Inbox/` 传入文件入口无条件 `unlink`（`inboxRemainingCount == 0`）；`≤ 25 MB` 走有界内存、`25–50 MB` 与超长图走 `FileProtectionType.completeUnlessOpen` 匿名映射；切后台 `.statusBar + 1` 隐私遮罩窗；剪贴板导出 `localOnly = true` + `300 s` 自动过期；全沙箱目录 `isExcludedFromBackup = true`。
- **真脱敏与零元数据输出**：不可逆 `#000000` 像素压平、零 EXIF/GPS/XMP 输出、纯 Dart 流式 `PdfImageWriter` 重建无文本层纯图像 PDF，输出固定零明文文件名 `TM_YYYYMMDD_HHMMSS.<ext>`。
- **硬件加密私有词库与跨端 `.piivault` v1 备份**：
  - Android Keystore / iOS Keychain（无 `kSecAttrAccessGroup` 防重签丢密钥）本地加密存储，失败 Fail-Closed 阻断。
  - 支持 `.piivault` v1 口令加密备份与跨端恢复（`PBKDF2-HMAC-SHA256` 600,000 次迭代 + `AES-256-GCM` + `AAD = "piivault:v1"`）。

## iOS 免费 Apple ID 自签闭环（Windows + SideStore）

1. **首次配对（电脑端一次性）**：
   - 使用 Windows 非商店版 iTunes + AltServer 将 `SideStore.ipa` 安装到 iPhone，并在电脑运行 `jitterbugpair.exe` 生成 `.mobiledevicepairing` 配对文件导入 SideStore。
   - 从 GitHub Actions 产物下载无签名 `pii-redactor-ios-arm64-unsigned.ipa`，经 SideStore 自签安装（iPhone 需开启 StosVPN 并连接 Wi-Fi）。
2. **每日 Wi-Fi 自动静默续签（防 7 天断签）**：
   - 在 iPhone「快捷指令 → 自动化」新建每日定时自动化，触发条件为连接 Wi-Fi，动作调用 SideStore 的 **Refresh All Apps**。
   - App 首页与设置页在签名剩余 `≤ 2 天` 时会自动提醒（`< 24 小时` 提示「不足 24 小时（今日到期）」）。
3. **系统分享菜单剪贴板快捷送审（`piiredactor://paste`，2 步自建）**：
   - ① 在「快捷指令」新建快捷指令，开启「在共享表单中显示」（输入仅勾选「图像」），依次添加动作：**拷贝至剪贴板** → **打开 URL：`piiredactor://paste`**。
   - ② 在 iPhone **设置 → PII Redactor → 从其他 App 粘贴** 选择 **允许**（也可直接使用首页原生 `UIPasteControl` 免弹窗粘贴）。
4. **跨端词库备份与恢复（`.piivault`）**：
   - 在 **设置 → 加密词库** 点击 **导出 `.piivault`**（设置 `≥ 8` 位口令）保存至本地「文件」或分享；卸载重装或换机（Android ↔ iOS 互通）后点击 **导入 `.piivault`** 选择「合并（白名单优先）」或「覆盖」即可无损恢复。

## 本地构建与双端门禁验证

### Android（本地 Windows/Linux/macOS）

```bash
python3 scripts/fetch_models.py
flutter pub get
dart run pigeon --input pigeons/native_bridge.dart
dart format lib/bridge/native_bridge.g.dart
dart format --output=none --set-exit-if-changed lib test pigeons
flutter analyze --fatal-infos --fatal-warnings
flutter test --coverage
python3 scripts/check_lcov_threshold.py coverage/lcov.info --include lib/core/ --min-line-rate 0.85
(cd android && ./gradlew testDebugUnitTest)
flutter build apk --release --target-platform android-arm64
python3 scripts/verify_apk_gates.py --profile v0.3 build/app/outputs/flutter-apk/app-release.apk
```

### iOS（GitHub Actions macOS CI / 本机 macOS）

```bash
xcodegen generate --spec ios/project.yml
flutter build ios --simulator --config-only
xcodebuild test -project ios/Runner.xcodeproj -scheme Runner -destination "platform=iOS Simulator,id=$SIM_UDID" CODE_SIGNING_ALLOWED=NO
flutter build ios --release --no-codesign --tree-shake-icons
python3 scripts/verify_ipa_gates.py build/ios/ipa/pii-redactor-ios-arm64-unsigned.ipa
```

## 开源许可

本项目采用 **Mozilla Public License 2.0 (`MPL-2.0`)**，详见 [LICENSE](LICENSE) 与 [THIRD_PARTY_LICENSES.txt](THIRD_PARTY_LICENSES.txt)。
