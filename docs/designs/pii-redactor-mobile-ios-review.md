# 评审报告：PII Redactor Mobile (Phase 2a iOS) 设计方案

*   **被评审文档**：`docs/designs/pii-redactor-mobile-ios.md`（Date: 2026-12-17, Status: Approved）
*   **评审日期**：2026-12-20
*   **对照基线**：当前仓库实际源码（`pubspec.yaml`、`pigeons/native_bridge.dart`、`lib/core/`、`lib/bridge/`、`android/.../NativeBridgePlugin.kt`、`scripts/verify_apk_gates.py`、`AGENTS.md`）
*   **总体结论**：**有条件通过（架构方向与平台取舍高度成熟，建议在进入 Phase 0 / Phase 4 编码前补齐 3 项 P0 级技术闭环与 3 项 P1 级边界收敛）**

---

## 一、整体评价与核心亮点

这份设计方案整体完成度很高，已经明显经过多轮收敛，不是停留在概念层的草图，而是具备直接指导工程落地的颗粒度：

1. **约束驱动的架构取舍非常清醒**：面对“纯 Windows 无 Mac + 免费 Apple ID（3 App ID / 7 天续签）”的硬边界，果断放弃 ONNX C++ Pods、Share Extension 与相机权限，锁定“单 Target 无签名 IPA（`≤ 20 MB`）+ 0 MB 系统 `Apple Vision` + 五路统一句柄导入”，避免在无真机调试器环境下陷入原生编译与 App Group 排障泥潭。
2. **iOS 平台深水区风险预判扎实**：
    *   `Documents/Inbox/` 入口先打开只读 `FileHandle` 再无条件立即 `unlink`；
    *   `25–50 MB` 媒体与光栅映射使用 `FileProtectionType.completeUnlessOpen` + 持有只读 `FileHandle` 规避锁屏 `SIGBUS`；
    *   按 UTF-16 码元 1:1 对齐 `charBoxesFlat`，提前消除了 Emoji 同行切框左移隐患；
    *   `UIPasteControl` 条件卸载防点击劫持失效、`UIActivityViewController` 回调不立刻删文件防 AirDrop 读到 0 字节、Keychain 不绑 `kSecAttrAccessGroup` 防重签 `-34018`、`.piivault` v1 禁用 CryptoKit `.combined` 并显式拼接 `ciphertext + tag` 实现双端互通。
3. **跨端解耦与验证闭环完整**：Pigeon 拆分 `CoreHostApi` / `OnnxInferenceHostApi` / `VisionInferenceHostApi` / `NativeIntakeFlutterApi`，Android 模型资产物理迁出 `pubspec.yaml`，配合 Phase 0 真机探针 + 无头 Simulator XCTest + `verify_ipa_gates.py` 硬门禁，工程可控性强。

---

## 二、P0 级阻断与高风险问题（建议编码前补齐设计）

### P0-1：超长图“匿名 RGBA8888 光栅映射”存在初始峰值破墙、阈值错位与批量磁盘膨胀三处盲区

*   **涉及章节**：§3（双队列内存模型）、Item 33（`IosSourceRegistry.swift`）、Item 34（`ImageIoCodecAndBurnIn.swift`）
*   **问题拆解**：
    1. **首次旋正落盘的瞬时峰值内存缺口**：Item 34 规定“超长图（`height > 4096`）单次解码旋正并流式写入单一匿名 RGBA8888 光栅文件，严禁整图 `CGBitmapContext`”，但未给出不分配整图 `CGBitmapContext` 时的具体旋正落盘算法。`CGImageSourceCreateImageAtIndex` 解码 `1290×32000` 整图本身即占约 `165 MB` 解码缓存；若再叠加分带 `cropping` + `2048 px` 临时 `CGBitmapContext`（约 `10.5 MB`）及 Flutter Impeller 基线内存（约 `50–80 MB`），**落盘瞬间的 `phys_footprint` 就会触及 `225–255 MB`**，尚未开始 Vision 推理就可能撞线（`64 MP` 满配时单张 RGBA8888 更达 `256 MB`）。
    2. **中等长图切片触发条件与当前 Dart 代码不一致**：核对 `lib/core/pipeline_isolate.dart:108` 与 `lib/core/session_controller.dart:815`，推理层按 `header.isLongImage`（`H/W > 2.5`）触发切片并传 `cropTop >= 0`，而导出层按 `header.height > 4096` 触发流式 PNG。对于 `1170×3500` 或 `1206×3800` 这类 `H/W > 2.5` 但 `height <= 4096` 的常见 1.5–2 屏长图，Dart 推理依然会传 `cropTop >= 0`。如果 iOS 仅对 `height > 4096` 建立光栅映射，而 `height <= 4096` 走 `CGImageSourceCreateThumbnailAtIndex` 忽略 `cropTop`/`cropHeight`，将直接引发切片坐标错位。
    3. **长图 `longProxy` 二次全图解码隐患与批量 9 图磁盘膨胀**：`lib/core/pipeline_isolate.dart:263–275` 在长图切片结束后会再以 `cropTop: -1, maxLongEdge: 1600` 调一次 `decodeInferenceFrame` 提取聊天代理图；文档未明确该调用走缩略图接口而非重读整图。此外，单会话允许 `maxBatchFiles = 9`，若批量导入 9 张长图且光栅文件直到 `disposeSession` 才释放，将占住约 `1.5 GB` 未链接 inode 空间。
*   **修改建议**：
    *   明确 iOS 光栅化/裁剪路径覆盖 **`cropTop >= 0 || height > 4096`**，且 `cropTop == -1 && maxLongEdge <= 2240`（含 `longProxy`）一律直接走 `CGImageSourceCreateThumbnailAtIndex`；
    *   明确首次落盘采用“逐带 `CGImage.cropping(to:)` 绘制到可复用 `2048 px` 高小 `CGBitmapContext` 并立即 `FileHandle.write`”，并在 **Phase 0 探针 2 中将“首次旋正落盘瞬间峰值 `phys_footprint`”纳入必测项**；若接近 `190 MB` 红线，除收紧像素门禁至 `36 MP` 外，可考虑光栅文件改存 `RGB888`（3 B/px，节省 25% 空间且与 `renderBurnedTileRgb` 零转换对齐）；
    *   对多文件批量会话，采用“单活/LRU 懒构建”策略（只缓存当前活跃 `sourceHandle` 的大光栅文件），避免 9 图叠加撑爆临时存储。

### P0-2：`Vision.RecognizeTextRequest`（Swift Concurrency）与 GCD `visionQueue` 的线程模型存在概念错配

*   **涉及章节**：§3、§4、Item 32、Item 36（`VisionInferenceService.swift`）
*   **问题拆解**：
    *   文档计划放弃 `VNRecognizeTextRequest`，统一采用 `iOS 18+` 的 Swift Concurrency 接口 `Vision.RecognizeTextRequest`（`async throws`），同时又声称“在 `visionQueue` 经非结构化 `withCheckedThrowingContinuation` + `DispatchSourceTimer` 竞速执行”。
    *   **技术事实**：Swift 的 `async` 方法（`RecognizeTextRequest.perform(on:)`）调度在 **Swift Cooperative Thread Pool** 上，无法通过 `visionQueue.async { Task { ... } }` 绑定到自定义 GCD 队列。一旦 `RecognizeTextRequest` 在 ANE 侧发生不可取消挂起，它占住的是 Swift 全局协作线程池的线程，而非隔离的 `visionQueue`。
*   **修改建议**：
    *   **二选一明确锁定**：
        *   **方案 1（保持 `iOS 18+` `Vision.RecognizeTextRequest`）**：去掉将其绑在 `visionQueue` 上的不准确表述，直接用 `Task.detached(priority: .userInitiated)` 配合非结构化超时守卫，并在文档中明确 `inFlightHungAccurateCount >= 2` 保护的是 Swift 协作线程池（在 6–8 核 iPhone 上滞留上限 2 条是安全的）；同时将 Phase 4 的 `VisionGeometryAndUtf16Tests` 核心编译与断言前移到 Phase 0 探针 1，尽早核验 Xcode 16 / `macos-15` SDK 下 `RecognizeTextRequest`、`NormalizedRect.toImageCoordinates(..., origin: .upperLeft)` 及 `boundingBox(for:)` 的签名与行为。
        *   **方案 2（若 Phase 0 探针发现协作线程池受阻）**：保留隔离的 GCD `visionQueue`，在其中同步执行 `VNImageRequestHandler.perform([VNRecognizeTextRequest])`，使挂起严格隔离在私有队列内。

### P0-3：iOS 侧 `.piivault` 与 PDF 的“保存到本地”路径及 `UIDocumentPicker` UTType 选件闭环缺失

*   **涉及章节**：§5、Item 15、Item 16、Item 22、Item 32、Item 45
*   **问题拆解**：
    1. **iOS `saveToPublicStorage` 对非图片 MIME 未定义**：Item 16 明确了 Android `saveToPublicStorage` 会把 `application/pdf` 和 `application/octet-stream`（`.piivault`）路由至 `MediaStore.Files`（`Documents/PII-Redactor`），但 Item 32 中 iOS 的保存实现只提到了 `PHPhotoLibrary`（`.addOnly`）。`PHPhotoLibrary` 无法写入 PDF 或 `.piivault`，导致词库页 `onSaveBackup` 与 PDF 的 `saveExportsToLocal` 在 iOS 上无落点。
    2. **`.piivault` 缺少 UTType 声明，导入时可能变灰不可选**：iOS 的 `UIDocumentPickerViewController` 如果未将自定义后缀 `.piivault` 声明为 `UTExportedTypeDeclarations`（或未放开 `[.item]`），用户在「文件」App 中选择刚导出的 `.piivault` 备份时文件会变灰无法点击。
    3. **Android JVM 单测框架依赖风险**：Item 15 计划在 `./gradlew testDebugUnitTest`（纯 JVM 环境）跑 `VaultKeystoreBridgeTest.kt`。如果 `VaultKeystoreBridge.kt` 的 `.piivault` 编解码直接调用了 `android.util.Base64` 或 `org.json.JSONObject`，纯 JVM 单测在无 Robolectric 时会直接抛 `Method ... not mocked`。
*   **修改建议**：
    *   明确 iOS `saveToPublicStorage(path, mimeType)` 路由：`image/*` 走 `PHPhotoLibrary`（`.addOnly`）；`application/pdf` 与 `application/octet-stream` 弹出 `UIDocumentPickerViewController(forExporting: [url], asCopy: true)` 导出到「文件」App（或在 iOS 词库页仅保留「导出备份（系统分享/存储到文件）」单按钮，避免与「保存到本地」语义重叠）。
    *   在 `ios/Runner/Info.plist` 补充 `.piivault` 的 `UTExportedTypeDeclarations`（`UTTypeConformsTo: ["public.json", "public.data"]`），且 `pickAndReadVaultBackupEnvelope()` 的 `UIDocumentPicker` 使用 `[.item]` 作为兜底，确保跨端传来的 `.piivault` 文件在任何来源目录均可选。
    *   Android `.piivault` 编解码抽离为纯 Kotlin/JDK 密码学编解码器（使用 `java.util.Base64`，不依赖 `android.util.*`），保证 JVM KAT 单测零 mock 稳定通过。

---

## 三、P1 级架构、规则与体验隐患

### P1-1：外网规则补丁对照现有代码存在 3 处边界误报/漏报风险

对照 `lib/core/detectors/regex_detector.dart`、`form_anchor_detector.dart` 与 `chat_layout_detector.dart` 源码，建议在 Phase 3 编码前收紧以下细节：

1. **E.164 左边界校验过严**：当前 `regex_detector.dart:264` 的 `_isNonAlnumBoundary` 会拒绝左侧紧邻英文字母的匹配。若外网截图因 OCR 漏空格产出 `Tel+1 415-555-0199` 或 `Phone+44 7700 900077`，`_isNonAlnumBoundary` 会直接漏检。由于 `+` 本身已是强分隔符，建议 E.164 专用左边界仅排除前导数字或 `+`（防 `1+1...` / `++1...`），右边界继续复用 `_isNonAlnumBoundary`。同时建议在单测中显式覆盖 `+86 138 0013 8000` 同时命中 E.164 与中国手机号时的合并行为。
2. **聊天模式 32 位 `@handle` 吞入尾部标点污染白名单**：Item 21 的 `(?<![A-Za-z0-9._%+-])@[^\s\u2005]{1,32}` 在英文对话 `Thanks @alice_dev, please check.` 中会把末尾逗号 `,` 或句号 `.` 一并匹配进 `matchedText`。用户点击“加入白名单”后存入的是 `@alice_dev,`，导致同账号不带标点出现时仍被误涂。建议在正则末尾剥离或排除常见中英文句末标点（`,.;:!?)]}，。；：！？】）`）。
3. **英文表单锚点与停止头匹配规则需对齐 `_firstColonIndex`**：现有 `FormAnchorDetector._matchAnchor` 先按冒号切出 `head`，再做匹配。英文分支应明确：① 对 `head` 做 `trim().toLowerCase()` 并压缩连续空白为单空格，再与 `englishAnchorBlocklist`、`englishStrongAnchors`、`englishWideAnchors` 做**整词组全匹配**（而非仅禁止 ASCII 字母前缀的 `endsWith`，仅允许去除前导序号或 `*` 符号如 `* Email Address`）；② `_isStopHeader` 同样在切掉冒号后对 `englishStopHeaders` 做全匹配，确保 `Salt Lake City`、`State St` 等多段地址值不会被 `city` / `state` 误截断。

### P1-2：热启动导入与活跃编辑会话的冲突策略未定义，冷启动剪贴板读取时机需设为硬约束

*   **涉及章节**：§3、Item 16、Item 31、Item 32
*   **隐患**：
    1. 当用户已在画布页手动补涂了多处遮罩（`SessionState.editing`），此时切到微信/文件点「用其他应用打开」触发热启动 `onIncomingIntakeHandles`，文档未说明 Dart 侧是直接销毁当前会话覆盖、追加到当前会话，还是弹窗确认。直接覆盖会导致人工编辑成果静默丢失。
    2. `piiredactor://paste` 冷启动通过 `hasPendingClipboardPaste = true` 延迟到 Dart 调 `consumePendingIntakeHandles()` 再读剪贴板的设计是正确的，但建议显式加注硬约束：**必须在主线程且确认 `UIApplication.shared.applicationState == .active` 后再访问 `UIPasteboard.general`**，防止后续重构误将读剪贴板前移到 `willConnectTo` 导致后台态静默失败。

### P1-3：7 天自签倒计时粒度与 `ProvisioningProfileInspector` 的无头单测覆盖

*   **涉及章节**：§5、Item 37、Item 40、Item 44
*   **隐患**：
    1. 当证书仅剩不到 24 小时（例如 14 小时），仅展示整数 `remainingDays` 容易出现“剩余 0 天”引发误解。既然 `ProvisioningStatusDto` 已携带 `expirationEpochMs`，建议 UI 层在剩余 `< 24 小时` 时精确展示“不足 24 小时（今日到期）”。
    2. Simulator 运行无头测试时包内不存在 `embedded.mobileprovision`。建议在 Item 40（`InboxZeroResidueAndVaultCryptoTests.swift`）增加针对 `ProvisioningProfileInspector` 的纯字节流单元测试（覆盖 7 天免费签、365 天付费签、`ProvisionsAllDevices == true`、损坏截断文件），避免核心续签预警逻辑在 CI 中零覆盖。

---

## 四、P2 级工程细节与一致性建议

1. **`verify_ipa_gates.py` 与 CI 流水线加固（Item 27, Item 47, Item 48）**：
    *   Release 产物中的 `Info.plist` 为 Binary plist（`bplist00`），Item 47 应明确使用 Python 标准库 `plistlib.loads()` 解析，禁止手写正则或 XML 解析。
    *   建议在 `verify_ipa_gates.py` 增加第 6 条轻量门禁：校验 `Payload/Runner.app/Frameworks/` 下**仅存在** `Flutter.framework` 与 `App.framework`，把“零第三方原生依赖”固化为机器门禁。
    *   `ios/Flutter/Debug.xcconfig` 与 `Release.xcconfig` 建议使用 `#include? "Generated.xcconfig"`（可选包含，与 Flutter 官方模板一致），避免 `xcodegen generate` 阶段在 `Generated.xcconfig` 尚未生成时触发静态检查工具报错。
2. **首页 `SnackBar` 与 `UIPasteControl` 可见性防冲突（Item 41, Item 42）**：
    *   `SnackBar` 不会改变 `ModalRoute.of(context)?.isCurrent`。需确保 `HomeScreen` 底部弹出的错误提示 `SnackBar` 不会覆盖到非滚动区的 `IosPasteControlView`，以免触发 iOS 反点击劫持遮挡判定导致免弹窗失效。
3. **既有代码与文档内部微小一致性**：
    *   现有 `lib/core/policy_constants.dart` 第 148 行与第 173 行存在重复的 `'日期'` 停止头，Phase 3 修改该文件时可顺手去重。
    *   Overview 第 22 行仅提到“设置页展示 7 天证书到期倒计时”，建议与 CUJ 4 / Item 42 对齐补上“首页预警条”。
    *   Phase 5 更新 `AGENTS.md`（Item 49）时，记得将当前第 5 行“唯一权威设计 `pii-redactor-mobile.md`”更新为 Android 基线 + iOS Phase 2a 双权威设计索引。

---

## 五、落地前修订清单（Checklist）

| 优先级 | 修订项 | 归属文档位置 | 建议动作 |
| :--- | :--- | :--- | :--- |
| **P0** | 明确长图首次旋正分带落盘算法、覆盖 `cropTop >= 0 \|\| height > 4096`、`longProxy` 走缩略图及批量多图光栅单活策略 | §3、Phase 0 探针 2、Item 33/34 | 补写规格并在 Phase 0 实测首帧落盘峰值 `phys_footprint` |
| **P0** | 厘清 `Vision.RecognizeTextRequest`（Swift Cooperative Pool）与 `visionQueue` 队列关系 | §3、§4、Item 36 | 去除矛盾表述，并在 Phase 0 探针 1 提前编译验证 Vision 几何/UTF-16 断言 |
| **P0** | 补齐 iOS `saveToPublicStorage` 对 PDF/`.piivault` 的导出路由、`.piivault` UTType 声明及 Android JVM 纯 JDK Base64 编解码 | §5、Item 14/15/28/32/45 | 补齐双端文件保存与选件闭环，避免真机选不到备份或 JVM 单测报 mock 错 |
| **P1** | 收紧 E.164 左边界、`@handle` 尾部标点剥离、英文锚点/停止头全匹配规则 | §6、Item 18–21 | 写入 Phase 3 规则与单测用例 |
| **P1** | 明确热启动导入遇活跃编辑会话的交互策略；加注 `UIPasteboard` 仅在前台激活态主线程读取 | §3、Item 17/31/32 | 补齐竞态与防误丢编辑保护 |
| **P1** | `ProvisioningProfileInspector` 补充合成字节流 XCTest，`< 24h` 倒计时按小时提示 | §5、Item 40/44 | 补齐无头测试覆盖与到期体验 |
| **P2** | `verify_ipa_gates.py` 使用 `plistlib.loads` 并增加 Frameworks 白名单；xcconfig 用 `#include?`；顺手清理 `policy_constants.dart` 重复项 | §7、Item 18/27/47/49 | 编码阶段同步落地 |
