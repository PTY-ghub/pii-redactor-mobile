# pii-redactor-mobile (Phase 2 iOS) — iPhone 离线隐私脱敏概念简报（Phase 2a 定稿）

* **Author:** potongyou
* **Date:** 2026-12-16
* **Status:** Finalized（7/7 Goldfish 并行压力测试 + `gemini-browser-mcp` iOS 27.0.1 专项核验 + 作者全部开放权衡拍板收口）
* **Baseline:** 移动端 Android 基线 `v0.3.7+10`（`pubspec.yaml`、`pigeons/native_bridge.dart`、[docs/designs/pii-redactor-mobile.md](docs/designs/pii-redactor-mobile.md)）
* **Target Repository:** `D:\Projects\pii-redactor-mobile`（`MPL-2.0`，与桌面仓 `AGPL-3.0-only` 物理隔离）
* **Target OS Baseline:** 实机运行基线 **`iOS 27.0.1`**（Xcode 最低兼容部署目标 `IPHONEOS_DEPLOYMENT_TARGET = 17.0`，覆盖 `iOS 17.0` ~ `iOS 27.x`）
* **评审状态:** 7/7 Goldfish 视角 + 1 外部 `gemini-browser-mcp` 专项核验全部完成

| Reviewer Lens | Agent / Source | Status |
| :--- | :--- | :--- |
| 架构、内存预算与 CI 经济性 | `egm-design` | completed |
| 代码对齐、零明文审计与可观测性 | `egm-codebase-details` | completed |
| 极简与 YAGNI 反方质询 | `egm-zoom-out` | completed |
| iOS 交互体验与人体工学 | `egm-comprehension` | completed |
| 无 Mac CI、签名与发布就绪度 | `egm-implementation-readiness` | completed |
| 长期架构与可维护性 | `egm-structural` | completed |
| TRIZ 矛盾消解与理想最终结果 | `egm-inventive-catalyst` | completed |
| iOS 26/27 新系统 API 与 SideStore 专项复核 | `gemini-browser-mcp` (`ask_gemini_web`) | completed |

---

## Overview

本项目在现有 `D:\Projects\pii-redactor-mobile`（`MPL-2.0`，Flutter 3.50 / Dart AOT）仓库内扩展面向个人自用的 **iPhone 离线隐私脱敏客户端（实机基线 `iOS 27.0.1`，部署目标 `iOS 17.0+`）**，聚焦用户在 iPhone 上高频处理的外网 App 截图、照片与合同/报告 PDF 脱敏需求，在发送给 AI 工具或他人前于本机完成自动识别、可编辑复核、不可逆 `#000000` 压平与元数据清零。

针对开发者**仅持有 Windows 电脑、初期采用免费个人 Apple ID 自签（方案 A：SideStore 配合 iOS 自动化后台静默续签）**的约束，首版（Phase 2a）锁定五项核心边界：
1. **单 Target 轻量无签名 IPA（`≤ 20 MB`）与零相机权限**：由 GitHub Actions macOS runner（`macos-26` / Xcode 27，或兼容的 `macos-15`）云端构建无签名 `arm64` `.ipa`（零第三方 CocoaPods 依赖），仅占免费 Apple ID 3 个活跃名额中的 1 个（不构建 Share Extension）。首版裁掉内置纸质文档相机（不声明 `NSCameraUsageDescription`），首页拆分为「选取照片（`PHPickerViewController`）」与「选取文件 / PDF（`UIDocumentPickerViewController`）」双直达按钮，配原生 `UIPasteControl` 一键无弹窗粘贴，以及 `CFBundleDocumentTypes` 承接微信/文件 App 的「用其他应用打开」与零名额系统快捷指令（`piiredactor://paste`）。
2. **0 MB 系统原生 `Apple Vision` 推理（适配 `iOS 27` 新 API）**：Swift 宿主通过单帧粗粒度 Pigeon 接口调用系统内置 `Vision`（`#available(iOS 18.0, *)` 采用新版 Swift `RecognizeTextRequest` 规避 `iOS 27` 旧版 `VNRecognizeTextRequest` Revision 3 `.accurate` 死锁与漏行退化，仅 `iOS 17` 回落旧 API，且强制 10 秒超时降级 `.fast` 重试；同步调用原生人脸与条码检测），100% 复用共享 Dart 层的 `2048 px`（`256 px` 重叠）长图切片、检测规则、防误删画布、流式 `PdfImageWriter` 与流式 PNG 编码器；Android 端保持现有 ONNX + `zxing-cpp` 管线不动。
3. **Phase 2a 聚焦高精准文本补丁（延后深色模式/多应用聊天重构至 Phase 2b）**：首版不动 1,028 行 `ChatLayoutDetector` 主体架构（杜绝 Android 回归与盲写启发式），仅补齐低回归的外网高频文本规则（E.164 国际手机号、英文强表单锚点与防误杀黑名单、32 位 `@handle`）并修复现有 `pipeline_isolate.dart:151` 降采样漏判 `1320 px` 屏宽与灵动岛状态栏时钟截断顶栏两处确定性 Bug；OLED 深色模式与 Telegram/Discord/X/ChatGPT 多应用聊天布局重构明确延后至 Phase 2b。
4. **iOS 27 `UISceneDelegate` 原生生命周期与本机隐私防线**：原生宿主按 `iOS 27` 强制规范采用 `UISceneDelegate`（避免修改 `AppDelegate` 导致启动闪退），在 `sceneWillResignActive` 叠加后台多任务隐私遮罩窗（不采用破坏 Flutter Metal 的 `isSecureTextEntry` 私有技巧），剪贴板导出强制 `.localOnly` + 5 分钟过期，私有词库主密钥存 Keychain `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`（严禁写死 `kSecAttrAccessGroup`），全数据/缓存/收件箱目录设 `NSURLIsExcludedFromBackupKey = true` 禁止进入 iCloud 备份。
5. **免费自签 7 天续签防断链与词库防丢失兜底**：配合 SideStore 每日 Wi-Fi 自动化静默续签（免重装、保数据），在设置页内置 **7 天签名到期倒计时**（解析 `embedded.mobileprovision` `ExpirationDate`）与 **离线口令加密词库导入/导出（`.piivault`）**，防止偶发超 7 天断签或 `iOS 27` 小版本升级引起 `RPPairing` 失效重装后 `ThisDeviceOnly` 词库永久丢失。

---

## Analysis

本节汇总并去重了 7 路独立 Goldfish 视角对照 `D:\Projects\pii-redactor-mobile` 源码以及 `gemini-browser-mcp` 针对 `iOS 27.0.1` 专项核验的压力测试结论。

### 1. 🔴 Blockers（多视角独立命中，设计前已全部锁定收口方案）

| # | 问题 | 代码/系统证据与失效模式 | 已锁定收口方案 |
| :--- | :--- | :--- | :--- |
| **B1** | **`pubspec.yaml` 无条件打包 5 个 Android ONNX 模型，击穿 `≤ 20 MB` IPA 红线**（6 路命中） | `pubspec.yaml:22-31` 把 5 个 `.onnx` / `ppocr_keys_v1.txt` 列在跨端 `flutter.assets` 下，编译 iOS 会全量打入 `App.framework/flutter_assets/`（仅 Flutter 引擎 + Impeller + AOT 已占 `14–17 MB`）；`lib/core/pipeline_isolate.dart:85-106` 无条件读取 `ppocr_keys_v1.txt`。 | 将 5 个 Android 模型迁出 `flutter.assets` 移入 `android/app/src/main/assets/models/`（同步更新 Android 解压路径与 `verify_apk_gates.py:208`）；iOS 构建加 `--tree-shake-icons` 且 CI 硬门禁断言零 `.onnx` / `ppocr_keys_v1.txt` 与 IPA `≤ 20 MB`。 |
| **B2** | **`iOS 27` 旧版 `VNRecognizeTextRequest` Revision 3 `.accurate` 死锁退化 & 强制 `UIScene` 启动闪退**（`gemini-browser-mcp` 独立命中） | ① `iOS 27` 上旧版 `VNRecognizeTextRequest`（Revision 3 + `.accurate`）存在漏行退化及 ANE/E5RT 线程死锁（`semaphore_wait_trap`），挂起后无法 `cancel()`；② Xcode 27 / `iOS 27` SDK 强制要求 `UIScene` 生命周期，改写 `AppDelegate.swift` 会令 Flutter 自动迁移失效并启动闪退；且 `macos-15` 最高仅提供 Xcode 26.x。 | ① `#available(iOS 18.0, *)` 统一采用新版 Swift `RecognizeTextRequest`（仅 `iOS 17` 回落旧 API），单次 OCR 强制套 **10 秒硬超时 + 超时/空结果自动降级 `.fast` 重试**；<br>② Swift 宿主按标准 `UISceneDelegate` 实现 `openURLContexts`、`sceneWillResignActive` 与弹窗宿主（从活跃 `UIWindowScene` 获取，禁用废弃 `keyWindow`）；CI 优先评估 `macos-26` / Xcode 27 runner。 |
| **B3** | **Pigeon 单体接口耦合 Android ONNX，且未知原生异常折叠为“文件损坏”**（5 路命中） | `pigeons/native_bridge.dart:3-14, 190-290` 仅配了 `dartOut`/`kotlinOut`，27 个方法单体化；`pipeline_isolate.dart:312-438` 硬编码调用 4 个 ONNX 接口；`lib/core/types.dart:235-240` 把所有未识别原生错误折叠为 `ERR_MEDIA_CORRUPT`。 | 拆分 `@HostApi()` 为 `CoreHostApi`（共享）+ `OnnxInferenceHostApi`（Android）+ `VisionInferenceHostApi`（iOS **单帧粒度** `detectFrameWithVision(frameHandle)`）；无类型 `EventChannel`（`lib/main.dart:43-45`）改为 Pigeon `@FlutterApi()`；Dart 抽出 `FrameInferenceBackend` 策略接口；扩展 `ErrorCode` 覆盖权限拒权、剪贴板受限、Keychain 错误、Vision 超时/失败与 iCloud 离线未缓存。 |
| **B4** | **Vision 左下角坐标系、EXIF/PDF 旋正偏差与 Swift `Character` vs Dart UTF-16 `charBoxes` 错位**（4 路命中） | ① `Vision` 与 `CoreGraphics`/`CGPDFPage` 为左下角原点，Dart/压平为左上角原点；② Dart 检测器（`regex_detector.dart:317-340`、`form_anchor_detector.dart:74-83`、`chat_layout_detector.dart:365-378`）按 **UTF-16 码元索引**读 `charBoxes[idx]`，Swift `String` 按扩展字素簇遍历——同行只要有 1 个 Emoji / 国旗（2 个 UTF-16 码元），后续所有手机号/`@handle` 切框将整体左移漏涂。 | Swift 解码阶段一次性旋正为 `.up`，PDF 推理与 `renderPdfPageJpegWithMasks` 共用同一 `.cropBox + /Rotate` 变换；强制完成左下→左上 Y 轴翻转，并按 `text.utf16.count` 1:1 产出 `charBoxes`（多码元字素复写/均分其 `boundingBox(for:)`，相邻退化框线性插值）；由 macOS CI 跑无头 Swift XCTest 验证不对称象限、EXIF-6 旋正、旋转非零 CropBox PDF 与 Emoji 前缀 UTF-16 索引。 |
| **B5** | **iOS 落盘泄漏（`Documents/Inbox/`、`UIDocumentPicker` `asCopy`、`PHPicker`）与 SideStore 改写 Bundle ID / `RPPairing` 丢词库**（6 路命中） | ① `CFBundleDocumentTypes` 默认在代码运行前向 `Documents/Inbox/` 写明文副本；`UIDocumentPicker` 若开 `asCopy: true` 会往 `tmp` 写明文副本，未协调读 iCloud Drive 按需文件易读出空字节/截断流；② SideStore 改写 Bundle ID 与 `keychain-access-groups`（写死 `kSecAttrAccessGroup` 报 `-34018`），且 `iOS 27` 升级易致 `RPPairing`/LocalDevVPN 断连，超 7 天重装会导致 `ThisDeviceOnly` Keychain 孤立丢词库。 | ① `openURLContexts` 入口立即 `open(O_RDONLY) + unlink`（或读入有界内存并在 `defer` 删除）清除 `Documents/Inbox/`，冷启动与 `sweepExpiredCache` 兜底清扫；`UIDocumentPicker` 严禁 `asCopy: true`，成对执行 `startAccessingSecurityScopedResource()`/`stopAccessingSecurityScopedResource()` 并经 `NSFileCoordinator` 协调读入内存；全目录设 `isExcludedFromBackup = true`。<br>② Swift Keychain 严禁设置 `kSecAttrAccessGroup`；区分 `errSecItemNotFound` 与解密失败；设置页内置 **7 天签名到期倒计时** 与 **离线口令加密 `.piivault` 词库导入/导出**。 |
| **B6** | **iOS Jetsam 峰值内存爆炸（无 `BitmapRegionDecoder` + `Vision` 缓冲）与主线程阻塞**（3 路命中） | iOS `ImageIO` 无原生区域解码器，`1290×32000` 长图整图解码约 `165 MB` RGBA，叠加 `Vision` `150–350 MB` 缓冲与 `9×50 MB` 批量堆数据易触发 Jetsam 静默强杀；Pigeon 默认主线程回调易触发 Watchdog `0x8badf00d`。 | 全部解码、Vision 推理、压平与 PDF 渲染走**单一串行后台 `DispatchQueue`** + 每片 `autoreleasepool {}`；常规帧与代理图用 `CGImageSourceCreateThumbnailAtIndex`；长图活动句柄至多缓存 1 张解码 `CGImage` 用完即放；大图源文件优先采用已 `unlink` 的只读 POSIX FD 控制堆峰值。 |
| **B7** | **无 Mac 盲编 `project.pbxproj` 脆性与 `UIPasteControl` 安全校验/点击穿透陷阱**（4 路命中，含 `gemini-browser-mcp`） | ① 纯 Windows 下手改 `project.pbxproj` 极易破坏 CI；`flutter build ipa --no-codesign` 不直接产出 `.ipa` 且可能丢失 Entitlements；② `UIPasteControl` 必须经 `UIPasteControl(configuration:)` 显式初始化，系统跨进程严格核验其**无任何遮挡、裁剪（`ClipRRect`）、阴影或缩放动画**，否则安全校验失败回退弹窗或吞点击；且 Flutter iOS `UiKitView` 被弹窗/BottomSheet 盖住时若仅用 `Opacity(0)` 隐藏会点击穿透。 | ① 采用 **`xcodegen`（`ios/project.yml`）** 在 CI 确定性生成工程，零 CocoaPods 第三方库，经 `flutter build ios --release --no-codesign` + 打包 `Payload/Runner.app` 产出无签名 `.ipa` 并归档 `.dSYM.zip`；<br>② `UIPasteControl` 保持纯净无裁剪/无缩放/无遮罩的独立按钮容器，当编辑页、弹窗或 BottomSheet 覆盖首页时，**必须从 Flutter Widget 树直接条件卸载**。 |

---

### 2. 🟡 Major 与 🟢 Nit 工程约束（已锁定）

1. **Phase 2a 共享 Dart 规则的精准补丁与已知 Bug 修复（不破坏 Android 回归）**
   - **修复 `pipeline_isolate.dart:151` 降采样屏宽 Bug**：将原始 `header.width`（而非降采样至 `2240 px` 后的 `frame.width`）传给 `ChatLayoutDetector` 做 `isPhoneWidth` 判定，并在 `PolicyConstants.commonPhoneScreenWidths` 显式补入 `1206`（iPhone 16 Pro）。
   - **修复灵动岛时钟误截断顶栏（`chat_layout_detector.dart:486-490, 510-513`）**：`firstTsY` 仅采信水平居中区域（`cx ∈ [0.25*w, 0.75*w]`）的时间戳，防止左上角状态栏时间截断聊天对象昵称。
   - **低回归外网高频文本补强**：① 国际 E.164 手机号仅走 `_scanRaw`（强制显式 `+国家码` 分隔结构，禁走 `_scanCompact` 防误杀版本号/订单号）；② 英文高频强表单锚点区分词边界并配明确负面词黑名单（`File Name`、`Username`、`IP Address`、`MAC Address`、`Order ID` 等）；③ `_atMentionRe` 上限由 12 位扩至 32 位覆盖 Telegram/Discord/X `@handle`；④ `lib/core/` 测试覆盖率保持 `≥ 85%`。
2. **iOS 交互手势、权限与保存语义对齐**
   - **拦截画布左边缘右滑返回**：`RedactionPreviewScreen` 必须包裹 `PopScope(canPop: false, ...)` 统一走 `onClose`（释放会话），防止手指在左侧补涂时触发 iOS 返回手势丢进度。
   - **首页双选择器与保存反馈**：首页与画布追加入口在 iOS 显式拆分为「选取照片（`PHPicker`）」与「选取文件 / PDF（`UIDocumentPicker`）」；PDF 导出走系统「文件」选择器或分享面板，写相册按需声明 `NSPhotoLibraryAddUsageDescription`，首页隐私标识文案与实际按需权限保持一致。
3. **Vision 置信度校准、人脸框余量与无 Mac 排障观测**
   - 校准 `Vision` 离散置信度与 `TilerMerger` 低置信度告警阈值（`headerOcrConfMin`）；对偏紧贴的原生人脸框做适度外扩（顶部 `+15%`、其余 `+5%`）。
   - 设置页提供纯内存零明文诊断面板（记录阶段耗时、切片数、分类计数、最后 `ErrorCode` 与 Swift `OSStatus`，严禁出现文本/文件名/URI），CI 归档 `.dSYM.zip`；`scripts/verify_ipa_gates.py` 的 Mach-O 符号审计限定在 `Payload/Runner.app/Runner` 主业务二进制（避开 `Flutter.framework` 自带 `CFNetwork`），CI workflow 配置路径过滤触发以控 macOS 分钟数配额。

---

### 3. TRIZ 矛盾消解与理想最终结果（`egm-inventive-catalyst`）

| # | 技术矛盾 | 应用模式 | 方案要点 | 次生运维代价（Secondary Trade-offs） | 理想最终结果（IFR） |
| :--- | :--- | :--- | :--- | :--- | :--- |
| 1 | 跨端单仓 `pubspec.yaml` 挂 Android ONNX 资产 vs iOS `≤ 20 MB` 零模型 IPA | **分割 + 预先防范** | 将 5 个模型文件迁出 `flutter.assets` 至 `android/app/src/main/assets/models/`，配 CI 零 `.onnx` 硬门禁 | 需一次性调整 Android 模型解压路径、单元测试路径与 `verify_apk_gates.py` | 仓库目录天然隔离双端模型资产，iOS 自动产出零模型轻量 IPA |
| 2 | 仅有 Windows 电脑无本地 Mac vs 验证 Swift Vision 坐标/UTF-16/PDFKit 烧死正确性 | **抽取 + 廉价一次性件 + 预先作用** | 将 Vision 推理、坐标翻转、UTF-16 `charBoxes` 与 PDFKit 压平抽成纯 Foundation/CoreGraphics 模块，在 macOS CI 跑无头 `xcodebuild test` | 无法覆盖 UIKit 专属路径与真机 ANE 数值细差，每次 CI 增 1–2 分钟耗时 | 每次推送由云端自动验证 Vision 几何与零残留压平，真机自签仅验证交互手感 |
| 3 | 「用其他应用打开」系统强写 `Documents/Inbox/` vs 原图零明文落盘红线 | **预先作用 + 廉价一次性件 + 自服务** | `openURLContexts` 入口立即 `open(O_RDONLY) + unlink`（或有界内存读入 + `defer` 删除），冷启动清扫 + 全目录禁备份 | 内存读取增峰值 RSS（需严格文件体积门禁），POSIX FD 方案需自封装数据源 | `Documents/Inbox/` 文件仅存在毫秒级，崩溃/强杀/备份均零明文残留 |
| 4 | 免费 Apple ID 3 名额限制（禁用 Share Extension）vs 相册/截图一键脱敏体验 | **中介 + 逆向 + 预先作用** | 借道 0 名额系统「快捷指令」承接相册分享，首页剪贴板改用纯净无裁剪原生 `UIPasteControl`（被覆盖时条件卸载） | `UIPasteControl` 需薄 `UiKitView` 封装与条件卸载逻辑，快捷指令需首次导入一次 | 不占第 3 个自签名额即可实现零弹窗一键粘贴与系统分享流转 |

---

## Goals vs. Non-Goals

* **In-Scope Goals（Phase 2a：iOS 首版个人自用闭环）**：
  * 在 `D:\Projects\pii-redactor-mobile`（`MPL-2.0`）内补齐零 CocoaPods 第三方依赖、基于 `xcodegen` 与 `UISceneDelegate` 的 `ios/` Swift 薄宿主层及 GitHub Actions macOS 流水线，产出适配 **`iOS 27.0.1` 实机**（部署目标 `iOS 17.0+`）、仅 `arm64` 的单 Target 无签名 `.ipa`（`≤ 20 MB`），适配免费 Apple ID + SideStore 自动化后台静默续签。
  * 通过拆分的 Pigeon 强类型契约接入 0 MB 系统原生 `Apple Vision`（`#available(iOS 18.0, *)` 走新版 Swift `RecognizeTextRequest` + 10 秒超时降级 `.fast`，单帧粗粒度接口，强制左上角坐标转换、EXIF/PDF 旋正对齐、UTF-16 1:1 `charBoxes`），100% 复用共享 Dart 长图切片、核心规则、防误删画布、流式 `PdfImageWriter` 与流式 PNG 编码器。
  * 首版实现 **iOS 零相机权限**（裁掉内置纸质文档相机），提供「选取照片（`PHPicker`）」与「选取文件 / PDF（`UIDocumentPicker`，禁 `asCopy` + `NSFileCoordinator`）」双直达按钮、纯净无遮挡原生 `UIPasteControl` 一键无弹窗粘贴、「用其他应用打开」与零名额快捷指令指引。
  * 落地 iOS 本机隐私防线与防丢兜底：`sceneWillResignActive` 后台多任务遮罩窗、`UIPasteboard` `.localOnly` + 5 分钟过期、Keychain `ThisDeviceOnly`（禁写死 `kSecAttrAccessGroup`）+ 全目录 `isExcludedFromBackup`、`Documents/Inbox/` 毫秒级清除、设置页 **7 天签名到期倒计时**、**离线口令加密 `.piivault` 词库导入/导出** 与纯内存无明文诊断面板。
  * 在共享 Dart 层完成低回归外网文本补丁（E.164 国际号码、英文强表单锚点与防误杀黑名单、32 位 `@handle`）及两处现有 Bug 修复（`1320 px` 屏宽降采样与灵动岛时钟截断），保持 Android 回归测试与 `lib/core/` `≥ 85%` 覆盖率全绿。
* **Out-of-Scope Non-Goals（Phase 2a 明确不做）**：
  * **外网 App OLED 深色模式与多应用（Telegram / Discord / X / ChatGPT 等）`ChatLayoutDetector` 复杂聊天布局重构**（作者拍板首版暂不纳入，延后至 Phase 2b 待实机采集 `iOS 27.0.1` Vision 样本后再重构）。
  * **内置纸质文档相机（`VNDocumentCameraViewController`）**（作者拍板首版裁掉，保持零相机权限）。
  * **iOS Share Extension（`.appex`）与 App Group 共享容器**（避免顶满免费 Apple ID 3 个名额与重签脆性）。
  * 在 iOS 捆绑 `onnxruntime-objc`、4 个 `.onnx` 模型、`ZXingCpp`、`PDFium`、`MuPDF` 或 `OpenCV`。
  * 使用 `UITextField.isSecureTextEntry` 私有防截屏技巧；面向 Apple App Store 公开上架；修改桌面端仓库 `D:\Projects\pii-redactor`。

---

## Alternatives Weighed

1. **在 iOS 移植 `onnxruntime-objc` + 4 个 `.onnx` 模型 + `ZXingCpp` 对齐现有 Android 细粒度 Pigeon 接口**
   * `Rejected by author`: 在纯 Windows 无本地 Mac 调试器环境下，引入第三方 C++ CocoaPods 与 Swift 手写 NCHW 预处理/4 点透视裁剪/argmax 排障周期极长；IPA 膨胀至 `~55 MB` 增加 SideStore 免费重签失败率，且 `PP-OCRv4_rec` 动态宽度在 CoreML 下易抖动退回 CPU。改用 0 MB 原生 `Apple Vision` 硬件加速。
2. **首版构建双 Target（主应用 + 纯 Swift Share Extension）承接系统相册分享**
   * `Rejected by author`: 免费 Apple ID 手机端同时最多激活 3 个 App ID，SideStore 已占 1 个、主应用占 1 个，加 Share Extension 直接顶满 3/3 上限，且 SideStore 重签改写 App Group ID 易致通信断裂，扩展受 120 MB 内存墙限制仍需跳回主应用。改用单 Target（`CFBundleDocumentTypes` + 双选择器 + `UIPasteControl` + 零名额快捷指令）。
3. **纯本地离线主屏幕 PWA（Safari「添加到主屏幕」永久免签 Web 应用）**
   * `Rejected by author`: 虽可永久绕开苹果签名限制，但 WebKit 网页沙箱无法调用苹果原生 `Apple Vision` 硬件加速（浏览器跑 WASM 模型更慢且超长图受 Canvas 内存限制更严）、无法承接其他 App「用其他应用打开」直传 PDF、且无法实现原生切后台多任务遮罩窗与 `UIPasteControl` 零弹窗粘贴。
4. **首期付费 \$99/年 Apple Developer Program 走 TestFlight / Ad-Hoc 1 年签**
   * `Rejected by author`: 初期仅个人自用，采用方案 A（免费 Apple ID + SideStore 手机自动化每日 Wi-Fi 后台静默续签 + 7 天到期倒计时 + `.piivault` 加密词库备份）即可零成本长期运行；架构保持标准 Xcode/Swift 结构，后续按需可平滑切换付费账号。
5. **脱离 Flutter 另起纯 Swift / SwiftUI 独立 iOS 工程**
   * `Rejected by author`: 原有移动仓立项时即以 Flutter / Dart AOT 跨端共享为目标，现已沉淀完整的防误删画布、核心 PII 规则、流式无文本层 `PdfImageWriter`、流式 PNG 编码器与 Tier A 单测；重写纯 Swift 会造成双端规则长期分叉。
6. **在 Flutter 层强套 `UITextField.isSecureTextEntry` 技巧模拟 Android `FLAG_SECURE` 防截屏**
   * `Rejected by author`: iOS 无官方全局防截屏窗口标志，该私有视图层级技巧在 Flutter `CAMetalLayer` 上存在黑屏或触控异常风险；锁定 `sceneWillResignActive` 后台多任务遮罩窗 + 剪贴板 `.localOnly` + 禁 iCloud 备份作为可靠防线。

---

## Key Decisions & Staging for Next Steps

以下 6 项核心决议已全部拍板收口，可直接带入 `/egm-draft` 逐章起草正式设计文档（`docs/designs/pii-redactor-mobile-ios.md`）：

1. **分发与持久使用（方案 A）**：单 Target 无签名 `arm64` IPA（`≤ 20 MB`），适配 **`iOS 27.0.1` 实机**（部署目标 `17.0+`）与免费 Apple ID SideStore 每日 Wi-Fi 自动化静默续签；设置页内置 7 天证书到期倒计时与离线口令加密 `.piivault` 词库导入/导出。
2. **原生引擎与 `iOS 27` 生命周期**：`#available(iOS 18.0, *)` 使用新版 Swift `RecognizeTextRequest` + 10 秒超时降级 `.fast`（规避 `iOS 27` 旧版 Revision 3 `.accurate` 死锁），严格按 `UISceneDelegate` 实现 `openURLContexts`、`sceneWillResignActive` 与活跃 `UIWindowScene` 弹窗宿主。
3. **资产物理隔离与 Pigeon 拆分**：5 个 Android `.onnx` 资产迁出 `flutter.assets` 至 `android/app/src/main/assets/models/`；拆分 `CoreHostApi` / `OnnxInferenceHostApi` / `VisionInferenceHostApi`（单帧粒度）与 `@FlutterApi()`，Dart 层注入 `FrameInferenceBackend`。
4. **首版零相机权限与交互收敛**：裁掉 `VNDocumentCameraViewController`；首页拆为「选取照片（`PHPicker`）」与「选取文件 / PDF（`UIDocumentPicker`，禁 `asCopy` + `NSFileCoordinator`）」双按钮 + 纯净无遮挡 `UIPasteControl`（被覆盖时条件卸载）；画布加 `PopScope` 拦截左滑返回。
5. **Phase 2a / 2b 范围切分**：Phase 2a 仅做 E.164 国际号码、英文强表单锚点、32 位 `@handle` 与 `1320 px`/灵动岛两处确定性 Bug 修复；OLED 深色模式与多应用 `ChatLayoutDetector` 重构延后至 Phase 2b。
6. **无 Mac 云端质量门禁**：采用 `xcodegen`（`ios/project.yml`）消除手改 `project.pbxproj` 脆性，macOS CI 跑无头 Swift XCTest（验证左下→左上坐标翻转、UTF-16 1:1 `charBoxes`、EXIF/PDF 旋正、零文本层压平与 `Documents/Inbox/` 清除）+ `scripts/verify_ipa_gates.py` + 归档 `.dSYM.zip`。
