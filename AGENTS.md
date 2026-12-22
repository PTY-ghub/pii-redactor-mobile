# AGENTS.md — pii-redactor-mobile

- 项目定位：`pii-redactor` 移动端独立开源仓库（`MPL-2.0` 协议，与桌面仓 `D:\Projects\pii-redactor` 的 `AGPL-3.0-only` 物理隔离）
- 权威设计文档（双端基线）：
  - Android 基线：[docs/designs/pii-redactor-mobile.md](docs/designs/pii-redactor-mobile.md)（`Status: Approved`）
  - iOS Phase 2a 引擎与自签闭环：[docs/designs/pii-redactor-mobile-ios.md](docs/designs/pii-redactor-mobile-ios.md)（`Status: Approved`）
  - 概念简报基线：[docs/designs/concepts_brief_mobile.md](docs/designs/concepts_brief_mobile.md) & [docs/designs/pii-redactor-mobile-ios-rfc.md](docs/designs/pii-redactor-mobile-ios-rfc.md)
  - 定稿视觉原型：[reports/PII脱敏移动端_界面原型设计_20261214.html](reports/PII脱敏移动端_界面原型设计_20261214.html)（方案 A：Warm Mineral × Swiss Minimalism）
- 技术栈：`Flutter / Dart AOT`（双端共享 UI、画布、核心规则、纯 Dart 几何/PDF/PNG 封装与 `FrameInferenceBackend` 策略层）+ Pigeon 强类型三端通道（`CoreHostApi` / `OnnxInferenceHostApi` / `VisionInferenceHostApi` / `NativeIntakeFlutterApi`）+ Android Kotlin（`onnxruntime-android` + `io.github.zxing-cpp:android:3.0.2`，模型物理隔离于 `android/app/src/main/assets/models/`）+ iOS Swift 5.0（`iOS 18.0+`、`xcodegen` 声明式零 CocoaPods 工程、0 MB 原生 `Apple Vision` + `ImageIO`/`CGPDFDocument` + `Keychain`/`CryptoKit`）

## 约定与红线

1. **协议与仓库物理隔离红线**：
   - 本仓库采用 **`MPL-2.0`** 协议，**严禁引入** `PyMuPDF` / `MuPDF`（`AGPL-3.0-only`）、`PDFium`、`libheif`、全量 `libopencv_java4.so` 或任何 iOS CocoaPods。
   - **严禁在移动端任务中修改桌面仓 `D:\Projects\pii-redactor` 的任何文件**（仅允许只读参考模型与基线文档）。
2. **隐私、样本与密钥隔离红线**：
   - `samples/`、真实用户文档/截图、签名密钥（`*.jks`、`*.keystore`、`key.properties`、`*.mobileprovision`）、离线模型二进制（`android/app/src/main/assets/models/*.onnx`、`ppocr_keys_v1.txt`）、`*.ipa`、`*.piivault` 及根目录临时 EGM 草稿/评审报告（`design_draft.md`、`*_report.md`）**严禁提交到 Git**。
   - 输入原图/PDF 全程零明文持久化落盘（Android 只读 FD / `Os.memfd_create`；iOS `Documents/Inbox/` 入口无条件 `unlink` + `completeUnlessOpen` 匿名映射）；Android `FLAG_SECURE` + `allowBackup="false"`；iOS `.statusBar + 1` 后台遮罩窗 + 全目录 `isExcludedFromBackup = true` + 无 `kSecAttrAccessGroup` Keychain；词库与 `.piivault` 校验失败必须 Fail-Closed 阻断。
   - 严禁把原始 `DISPLAY_NAME`、`content://` URI、文件路径、识别明文或私有词条写入任何日志、`logcat`、异常栈或诊断面板。
3. **双端硬门禁**：
   - Android Release APK 必须通过 `python scripts/verify_apk_gates.py --profile v0.3 <apk>`（权限白名单、`allowBackup=false`、纯 Python ELF64 `16 KB` + `zipalign -c -P 16 4`、APK `≤ 65 MB`、许可与 5 模型 SHA-256 校验）及 `(cd android && ./gradlew testDebugUnitTest)`。
   - iOS Release IPA 必须通过 `python scripts/verify_ipa_gates.py <ipa>`（IPA `≤ 20 MB`、零 `.onnx`/`ppocr_keys_v1.txt`、`Runner` Mach-O 仅 `arm64`、`Info.plist` 必含/禁声明项校验、许可文件、仅 `Flutter.framework` & `App.framework`）及无头 Simulator `xcodebuild test`（且 `xctest.log` 哨兵明文零泄漏）。
4. **精确版本锁定与验证闭环**：
   - Gradle/Pub 依赖禁止使用 `+` / `^` 动态通配符；每次代码修改后必须运行 `dart format`、`flutter analyze --fatal-infos --fatal-warnings`、`flutter test --coverage`（`lib/core/` `≥ 85%`）及对应平台门禁脚本验证通过。
