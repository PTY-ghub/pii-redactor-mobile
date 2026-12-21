# PII Redactor Mobile (Phase 2a iOS) — iPhone 离线隐私脱敏客户端（Apple Vision 原生引擎与免费自签闭环）

*   **Author:** potongyou
*   **Status:** Approved
*   **Date:** 2026-12-17
*   **Baseline & Predecessor:** [docs/designs/pii-redactor-mobile-ios-rfc.md](./pii-redactor-mobile-ios-rfc.md)（iOS Phase 2a 定稿概念简报）；[concepts_brief.md](../../concepts_brief.md)（工作区同源简报）；移动端 Android 批准基线 [docs/designs/pii-redactor-mobile.md](./pii-redactor-mobile.md)（v0.3.7+10；本文档替代其 Future Improvements 中的 iOS 早期规划）
*   **Target Repository:** `D:\Projects\pii-redactor-mobile`（`MPL-2.0` 开源协议，与桌面 `AGPL-3.0-only` 仓库物理隔离）
*   **Target OS Baseline:** 实机运行基线 `iOS 27.0.1`（最低部署目标 `IPHONEOS_DEPLOYMENT_TARGET = 18.0`，仅 `arm64`）

---

## Overview

`pii-redactor-mobile`（Phase 2a iOS）在跨端开源仓库 `D:\Projects\pii-redactor-mobile`（`MPL-2.0`，Flutter 3.50.3 / Dart AOT，Android 基线 `v0.3.7+10`）内扩展面向个人自用的 **iPhone 离线隐私脱敏客户端**，实机基线为 **`iOS 27.0.1`**，最低部署目标为 `iOS 18.0`。应用聚焦用户在 iPhone 上高频处理的海外/英文界面应用（下文简称「外网应用」，如 Telegram、Discord、X、ChatGPT 等）截图、实拍照片及多页合同/报告 PDF，在发往外部 AI 或聊天工具前，于本机离线完成敏感信息自动识别、人工二级确认编辑（单击选中遮罩后再二次点击移除以防误删）、不可逆 `#000000` 像素压平、元数据清零与无文本层纯图像 PDF 重建。

针对开发者仅持有 Windows 电脑、初期采用免费个人 Apple ID 自签（SideStore 本机无线重签工具配合 iOS 快捷指令每日连 Wi-Fi 静默续签）的约束，Phase 2a 锁定以下五项边界：

1. **单 Target 无签名 IPA（`≤ 20 MB`）与零相机权限**：由 GitHub Actions 托管 macOS runner 离线编译零第三方 CocoaPods 依赖的单 Target 无签名 `arm64` `.ipa`，仅占免费 Apple ID 3 个活跃 App ID 配额中的 1 个（不建 Share Extension），隐藏纸质件相机入口且不声明 `NSCameraUsageDescription`。提供相册选图、文件选 PDF、原生 `UIPasteControl` 免弹窗粘贴、「用其他应用打开」与零名额快捷指令五路统一句柄导入（详见 §3）。
2. **0 MB 原生 `Apple Vision` 推理与共享核心复用**：iOS Swift 薄宿主调用系统内置 `iOS 18+` `Vision.RecognizeTextRequest`（配 10 秒非结构化硬超时降级 `.fast`、Dart 侧会话熔断与进程级滞留上限）以及人脸、条码检测；复用共享 Dart 核心模块（`TilerMerger`、核心检测器、二级防误删画布、`PdfImageWriter` 与 `StreamingPngEncoder`，按 §6 补齐规则补丁），Android 端 ONNX + `zxing-cpp` 管线保持不变。
3. **Phase 2a 低回归外网文本规则补强与双 Bug 修复**：将 OLED 深色模式与多应用聊天布局延后至 Phase 2b；首版仅补齐低回归的外网高频文本规则（E.164 国际手机号、带封口黑名单的英文强/宽表单锚点、聊天模式 32 位 `@handle`）并修复高分屏宽降采样漏判与灵动岛时钟截断顶栏两处 Bug（详见 §6）。
4. **`iOS 27` `UISceneDelegate` 生命周期与本机隐私防线**：采用 `UISceneDelegate` 并在切后台叠加隐私遮罩窗；剪贴板导出启用本机限定与 5 分钟过期；词库主密钥存 Keychain 单机锁且不绑定 `kSecAttrAccessGroup`；全目录禁止进入 iCloud 备份；`Documents/Inbox/` 传入副本在入口无条件解除目录链接（详见 §3、§5）。
5. **免费自签 7 天续航预警与跨端 `.piivault` 词库防丢**：免除 `$99/年` 开发者年费，依靠 SideStore 每日 Wi-Fi 静默续签维持日常免重装；首页预警条与设置页展示 7 天证书到期倒计时（不足 24 小时按小时提示），并在共享 `VaultRepository` 落地双端双向互通的 `.piivault` v1 口令加密备份（零新增第三方库），应对断签或系统升级重置无线配对文件（`RPPairing`，首次由 Windows 端为本机环回重签生成的设备配对凭证）引发的重装恢复。

---

## The Problem

在 iPhone 上将外网应用截图、照片或 PDF 发往外部大模型与他人前做本地隐私脱敏，面临四类现实痛点与平台硬障碍：

1. **iPhone 外网应用截图与多页文档的高频脱敏缺口**：外网应用截图常包含 `+国家码` 国际手机号、英文表单字段与超过 12 位的聊天 `@handle`，另有实拍照片与带隐形文本层、书签及 XMP 元数据的多页合同/报告 PDF。iOS 系统相册标记依赖手动涂抹，无法自动检出文本、人脸与条码，无法剥离 EXIF GPS 元数据，也不支持将多页 PDF 不可逆压平为无文本层纯图像 PDF。
2. **纯 Windows 开发环境与免费 Apple ID 自签的双重硬约束**：开发者无本地 Mac 与 Xcode 真机调试器，手改 `project.pbxproj` 或维护 C++ CocoaPods 推理库的排障代价高。初期不购买 `$99/年` Apple Developer Program，免费 Apple ID 受两项硬约束：单机最多同时激活 3 个 App ID（SideStore 占 1 个、主应用占 1 个，增加 Share Extension 会占满 `3/3` 且重签改写 App Group ID 易致扩展通信中断）；签名有效期 7 天，若外出超期未连 Wi-Fi 续签或 `iOS 27` 升级重置 `RPPairing` 导致卸载重装，绑定单机的 `ThisDeviceOnly` Keychain 词库将无法随旧容器保留。
3. **现有跨端仓库的 Android 耦合与 `iOS 27` 系统级兼容断层**：当前 `v0.3.7+10` 在跨端 `pubspec.yaml` 中无条件列出 4 个 Android `.onnx` 模型、词表与清单文件（共 6 项资产），直接构建 iOS 会将权重打入 `flutter_assets` 使 IPA 超过 `50 MB`，增大无线自签耗时与失败风险；Pigeon 桥接与 `DetectionPipeline` 强绑定 Android ONNX 四阶段算子，且 `ErrorCode.fromNativeCode` 将所有未知原生异常折叠为文件损坏。同时，`iOS 27` SDK 强制要求 `UIScene` 生命周期，而旧版 `VNRecognizeTextRequest`（Revision 3 `.accurate`）在 `iOS 27` 上存在漏行退化及无法响应协作 `cancel()` 的 ANE 信号量阻塞风险。
4. **iOS 隐式落盘、坐标系/UTF-16 错位与内存强杀风险**：iOS「用其他应用打开」会在应用代码执行前由系统将副本写入 `Documents/Inbox/`，`UIDocumentPicker` 若开启拷贝模式会在临时目录残留原件。`Vision` 与 `CGPDFPage` 使用左下角原点，而 Dart 规则与压平使用左上角原点；同时 Dart 检测器按 UTF-16 码元（`text.length`）索引 `charBoxes`，而 Swift `String` 按扩展字素簇遍历——同行只要出现 1 个 Emoji，后续号码与账号切框即会整体左移。此外，iOS `ImageIO` 不支持区域解码，15 屏超长图（`1290×32000` 单张 RGBA 约 `158 MB`）若在堆上常驻或反复整图解压，叠加 Impeller 与 Vision 缓冲将突破 Jetsam `phys_footprint` 墙；画布左边缘手指补涂时亦易误触系统右滑返回手势。

---

## Goals

*   **可云端复现的单 Target 无签名 IPA（`≤ 20 MB`）与前向兼容构建**：通过 `xcodegen` 与 GitHub Actions 托管 macOS runner 产出零 CocoaPods 依赖的单 Target `arm64` 无签名 `.ipa`（`≤ 20 MB`，零 `.onnx` 与 `ppocr_keys_v1.txt`），仅占 1 个免费自签名额；Swift 代码不引用 Xcode 27 专属编译期符号，以 `IPHONEOS_DEPLOYMENT_TARGET = 18.0` 目标在托管 Xcode 16 / Xcode 26 SDK 编译并在 Phase 0 探针中验证 `iOS 27.0.1` 前向兼容运行（详见 §7）。
*   **0 MB 原生 `Apple Vision` 推理与几何/编码对齐**：在 `iOS 18+`（含 `iOS 27.0.1`）启用 `Vision.RecognizeTextRequest`（配 10 秒非结构化硬超时、Dart 侧会话熔断与进程级滞留上限），同步执行人脸与条码检测；macOS CI 无头 Swift XCTest 通过坐标翻转、EXIF `.up` 旋正、旋转且非零 `CropBox` PDF 压平覆盖（目标遮罩区 `#000000` 覆盖率 `100%`，容差 `±2 px`）及 Emoji 前缀 UTF-16 `charBoxes` 1:1 长度断言。12 MP 常规单图真机热启动（同一会话第 2 张及以上）推理耗时目标 `≤ 2.5 s`，15 屏超长图与 20 页混合 PDF 目标峰值 `phys_footprint < 220 MB` 且压测无 Jetsam 或 Watchdog 终止（详见 §3、§4）。
*   **零相机权限的五路统一导入与防误触画布**：iOS 清单不声明 `NSCameraUsageDescription` 且禁宽泛网络例外；五路入口统一收敛至单一句柄与错误回调通道；编辑画布通过 `PopScope` 拦截左边缘右滑返回手势（详见 §2、§3）。
*   **iOS 零持久化目录残留与多任务/剪贴板/备份防线**：`Documents/Inbox/` 传入文件（含 0 字节与超限件）在入口无条件 `unlink`（诊断面板 `inboxRemainingCount == 0`）；`> 25 MB` 媒体与超长图光栅采用锁屏安全的硬件加密匿名映射；切后台叠加 `.statusBar + 1` 遮罩窗（系统授权弹窗期间抑制闪烁）；剪贴板导出 `localOnly = true` + `300 s` 过期；Keychain KEK 不绑 `kSecAttrAccessGroup` 且全目录禁 iCloud 备份（详见 §3、§5）。
*   **免费自签 7 天预警、跨端 `.piivault` 互通与纯内存零明文观测**：设置页解析 `embedded.mobileprovision` 展示剩余天数（`≤ 2 天` 预警，无描述文件时静默隐藏）；`VaultRepository` 实现双端双向互通的 `.piivault` v1 备份（配 Android JVM 与 iOS Swift 双端 KAT 单测）；Dart 侧聚合纯内存零明文诊断面板，CI 同步归档 `.dSYM.zip`（详见 §5、§7）。
*   **Phase 2a 外网文本规则补强与 Android 零回归**：补齐 E.164 国际手机号、带封口黑名单的英文强/宽表单锚点与聊天模式 32 位 `@handle`，修复高分屏宽与灵动岛时钟两处 Bug；Android `verify_apk_gates.py --profile v0.3`（v0.3 白名单放行 Android 按需相机权限）与跨端 Tier A（无头离线单测与 Widget 测试）全量通过，`lib/core/` 行覆盖率保持 `≥ 85%`（详见 §6）。

---

## Non-Goals

*   **Phase 2a 不纳入外网应用 OLED 深色模式与多应用（Telegram / Discord / X / ChatGPT 等）`ChatLayoutDetector` 聊天布局重构**：延后至 Phase 2b，待在 `iOS 27.0.1` 真机采集真实 Vision 样本后再设计。
*   **Phase 2a 不内置纸质文档扫描相机（`VNDocumentCameraViewController`）**：首版保持零相机权限；纸质件由用户先以系统相机拍摄后导入。
*   **不构建 iOS Share Extension（`.appex`）与 App Group 共享容器**：避免占满免费 Apple ID `3/3` 配额及重签改写 Group ID 引起的跨进程故障。
*   **不在 iOS 捆绑 `onnxruntime-objc`、`.onnx` 模型、`ZXingCpp`、`PDFium`、`MuPDF` 或 `OpenCV`**，不引入 CocoaPods 第三方原生依赖；**不再兼容 `iOS 17` 遗留 Vision 分支**（个人真机为 `iOS 27.0.1` 且 CI Simulator 为 `iOS 18+`）。
*   **不采用 `UITextField.isSecureTextEntry` 私有图层防截屏技巧**：避免在 Flutter Impeller `CAMetalLayer` 下引发黑屏或触控失效。
*   **Phase 2a 不面向 Apple App Store 公开上架**，**不修改姊妹桌面仓库 `D:\Projects\pii-redactor` 的任何文件**，导出 PDF 不保留可选中文本层。

---

## Open Questions

以下 3 项作为 **Phase 0（基于最小 `xcodegen` + Swift 宿主骨架的云端构建与 `iOS 27.0.1` 真机探针）** 的前置实测项；实测结论回写至本节决议表后再合入后续批次：

*   **Phase 0 探针 1（托管 macOS Runner 镜像、`iOS 27.0.1` 前向兼容、`RecognizeTextRequest` SDK 签名与 `UIPasteControl` 免弹窗核验）**：实测 `macos-15`（当前默认标签）与 `macos-26` 可用性及预装最高稳定 Xcode 版本；在无头 Simulator 提前编译运行 `VisionGeometryAndUtf16Tests` 核心用例，核验 `Vision.RecognizeTextRequest`、`NormalizedRect.toImageCoordinates(..., origin: .upperLeft)` 与 `boundingBox(for:)` 在托管 SDK 下的签名及 Emoji UTF-16 断言；验证 `IPHONEOS_DEPLOYMENT_TARGET = 18.0`、`SWIFT_VERSION = 5.0` 编译产出的无签名 IPA 经 SideStore 装入 `iOS 27.0.1` 实机后启动、`UISceneDelegate`、`RecognizeTextRequest`（若协作线程池受阻则回退隔离 GCD `visionQueue` + `VNImageRequestHandler`）与 Impeller `UiKitView` 下 `UIPasteControl` 单次点击免弹窗均通过。**判定门槛**：若 `macos-26` 连续 2 次构建 + XCTest 全绿，则将默认 `runs-on` 切为 `macos-26`，否则维持 `macos-15`。
*   **Phase 0 探针 2（`iOS 27.0.1` 真机 Vision 置信度分布、同行多栏合并率与 `1290×32000` 全链路 `phys_footprint` 实测）**：通过纯内存零明文诊断面板采集外网中英混排截图、双栏表单与 `1290×32000` 15 屏超长图的单帧耗时、10 秒超时触发率、顶栏离散置信度分布、同行多栏合并比例，以及**首次分带旋正落盘瞬间**与推理稳态的真实峰值 `phys_footprint`：
    *   **阈值判定 1（`headerOcrConfMin` — 顶栏低置信度告警阈值，当前基线 `0.70`）**：若清晰样张顶栏 P10 置信度 `< 0.70` 且误报率 `> 10%`，则为 iOS 侧增加独立平台映射阈值；若双栏表单同行合并率 `> 20%`，则在 Phase 3 补齐同行多锚点切分。
    *   **阈值判定 2（长图 `phys_footprint`）**：若 `1290×32000` 首次分带旋正落盘或推理期实测峰值 `phys_footprint >= 190 MB`，则优先将光栅映射由 `RGBA8888`（4 B/px）降为 `RGB888`（3 B/px，节省 25% 内存与磁盘并与 `renderBurnedTileRgb` 零转换对齐），必要时同步将 iOS 长图像素门禁收紧至 `36_000_000`（并保持 `256 px` 重叠切片不降级）。
*   **Phase 0 探针 3（SideStore 重签、`embedded.mobileprovision` 可读性、锁屏映射安全与 Keychain 续签持久性）**：在 Windows + SideStore（首次在 Windows 生成 `RPPairing` 配对文件并开启本机环回 VPN）流程下，验证 `embedded.mobileprovision` 的 `ExpirationDate` 可解析、打开超长图后锁屏 30 秒再解锁无 `SIGBUS` 崩溃，以及执行 1 次 Wi-Fi 续签后无 `kSecAttrAccessGroup` 的 Keychain KEK 正常读回且不报 `-34018`。

| 探针项 | 实测结论 | 落地动作 | 状态 |
| :--- | :--- | :--- | :--- |
| 探针 1（Runner / `iOS 27.0.1` / `UIPasteControl`） | 待实测 | 待回写 | Pending |
| 探针 2（置信度 / 同行合并 / `phys_footprint`） | 待实测 | 待回写 | Pending |
| 探针 3（SideStore 续签 / 锁屏映射 / Keychain） | 待实测 | 待回写 | Pending |

---

## Critical User Journeys (CUJs)

### CUJ 1: 外网应用表单截图复制后经首页 `UIPasteControl` 免弹窗粘贴脱敏，安全复制回对话框

*   **Given**: 用户在 `iOS 27.0.1` iPhone 上安装了 SideStore 自签的 `pii-redactor-mobile`，在外网应用截取一张含 `+1` 国际手机号（带分隔符或无空格标准 E.164）与英文表单项（如 `Email Address:`、`Full Name:`、`Billing Address:`，同时含非敏感项 `Username:`、`Order ID:`）的截图，并在系统截屏预览中点击「拷贝并删除」。
*   **When**: 用户打开首页点击原生 `UIPasteControl` 直接导入截图；自动识别完成后进入预览画布，对一处误判遮罩单击选中后再点击「移除遮罩」；点击「复制图片」后切回目标应用粘贴。
*   **Then**: `UIPasteControl` 在原生 `paste(itemProviders:)` 回调内完成导入并推送 `sourceHandle`，全程不弹系统粘贴确认框（若剪贴板为空或非图则经 `onIntakeError` 提示）；`Username:` 与 `Order ID:` 被黑名单排除，多段 `Billing Address:` 被宽锚点完整覆盖；切后台时任务卡片显示 `.statusBar + 1` 隐私遮罩窗；导出至剪贴板的 PNG 携带 `localOnly = true` 与 `300 s` 过期且零元数据；当首页弹出弹窗或压入画布路由时，`UIPasteControl` 条件卸载，无点击穿透。

### CUJ 2: 微信/文件 App 20 页混合合同 PDF「用其他应用打开」，入口无条件 `unlink` 并重建纯图像 PDF

*   **Given**: 用户在微信或系统「文件」中存有一份 20 页含隐形文本层、`90°/270°` 旋转页与非零 `CropBox` 的合同 PDF，另有 1 份密码加密 PDF、1 份超 50 MB 文件与 1 份离线未缓存的 iCloud 云端占位 PDF。
*   **When**: 用户通过「用其他应用打开」选择 `PII Redactor`（或从首页「选取文件 / PDF」导入），第 1 页识别完成后即进入画布流式浏览与缩放其余页；在画布左边缘手绘补涂签名后点击「分享」导出；随后分别测试加密 PDF、超 50 MB 文件与飞行模式下的离线 iCloud PDF。
*   **Then**: `Documents/Inbox/` 所有传入文件（含超 50 MB 文件）均在入口无条件 `unlink`（`inboxRemainingCount == 0`）；画布瓦片解码走串行 `mediaQueue` 不被 `visionQueue` 阻塞，左边缘涂抹由 `PopScope` 拦截右滑返回；导出的 `TM_YYYYMMDD_HHMMSS.pdf` 零文本层、零 `/Info` 与 `/Metadata`，旋转与 `CropBox` 页面遮罩无偏移；加密 PDF、超限件与离线 iCloud 文件分别触发 `ERR_PDF_ENCRYPTED`、`ERR_FILE_TOO_LARGE` 与 `ERR_ICLOUD_NOT_DOWNLOADED` Fail-Closed 拦截，提示不含原始文件名。

### CUJ 3: 相册 15 屏聊天长截图（含灵动岛时钟、32 位 `@handle` 与 Emoji 同行号码）或快捷指令送审，流式压平保存

*   **Given**: 用户相册中有一张 `1320×28680` 多屏聊天长截图，左上角含灵动岛状态栏时间 `9:41`，消息内含超过 12 位的 `@handle` 及国旗/Emoji 前缀紧邻的手机号；用户已按设置页 2 步说明自建 `piiredactor://paste` 系统快捷指令并在系统设置开启「允许来自其他 App 粘贴」。
*   **When**: 用户通过首页「选取照片（`PHPicker`）」或分享菜单快捷指令（冷启动或热启动）送入图片，核对顶栏聊天昵称、`@handle` 与 Emoji 后手机号遮罩后点击「保存到相册」。
*   **Then**: 透传原始屏宽 `1320 px` 并过滤非居中状态栏时钟后，聊天模式正常激活并遮盖顶栏昵称与 32 位 `@handle`；Swift 侧按 UTF-16 码元 1:1 产出 `charBoxesFlat`，Emoji 后手机号遮罩无左移；超长图（`height > 4096`）单次解码为单一匿名光栅映射文件，推理、预览与 `StreamingPngEncoder` 分带导出均零拷贝切片，峰值 `phys_footprint < 220 MB` 且无 Jetsam 终止；首次保存触发 `.addOnly` 授权（授权弹窗期间抑制遮罩闪烁），写出零 EXIF 的 `TM_YYYYMMDD_HHMMSS.png`。

### CUJ 4: 免费 Apple ID 7 天续签预警、跨端 `.piivault` 口令加密词库备份与重装/跨端恢复

*   **Given**: 用户完成首次 Windows + SideStore 安装及每日连 Wi-Fi 自动刷新快捷指令配置，并在词库页录入了敏感词与白名单。
*   **When**: 用户在设置页查看签名剩余天数，在词库页点击「导出加密备份（`.piivault`）」输入 `≥ 8` 位口令导出文件；某次断签或 `iOS 27` 升级重置 `RPPairing` 后重新自签安装 App（或在 Android 设备上）导入该 `.piivault` 文件；另测试输入错误口令或导入篡改文件。
*   **Then**: 证书剩余 `≤ 2 天` 时首页顶栏与设置页显示续签提醒；常规 Wi-Fi 续签后无 Access Group 的 Keychain KEK 原地保留；重装或跨端导入 `.piivault` 后词条与白名单集合无损恢复；口令错误、参数不匹配或密文篡改时触发 `ERR_VAULT_BACKUP_AUTH_FAILED` Fail-Closed 阻断，保持原词库不变。

### CUJ 5: `iOS 27.0.1` Vision 10 秒超时逃逸、会话熔断与进程级滞留上限观测

*   **Given**: 用户在无本地 Mac 调试器环境下处理高密多页文档，其中某切片在 `iOS 27.0.1` 触发 `Vision` `.accurate` 不可取消挂起。
*   **When**: 单切片耗时达到 `10.0 秒` 硬超时阈值，管线自动降级并完成文档处理，用户随后打开设置页「离线运行诊断」面板。
*   **Then**: 非结构化超时守卫在 `10.0 s` 立即恢复调用方并降级 `.fast` 重试；Dart `VisionFrameInferenceBackend` 在本会话后续切片传入 `forceFast = true`（新会话自动复位），Swift 进程级原子计数 `inFlightHungAccurateCount >= 2` 跨会话限制滞留线程上界不超过 2 条；Dart 侧诊断面板仅展示纯内存聚合的耗时、切片数、`.fast` 降级次数、`inboxRemainingCount`、遮罩计数及最后 `ErrorCode` / 原生 `OSStatus` 整数码，零明文、零文件名、零路径 URI。

---

## Technical Plan (Architecture)

### 1. 跨端分层总览与 Android 模型资产物理隔离

Phase 2a 保持 **共享 Flutter/Dart AOT 核心 + 平台薄宿主** 分层：`NativeHostBridge` 仅镜像跨端共享的 `CoreHostApi`（零推理 HostApi 依赖），平台专属推理职责收敛至 `FrameInferenceBackend` 策略层：

```text
+-----------------------------------------------------------------------------------+
|                        Shared Flutter / Dart AOT Core                             |
|  UI: HomeScreen (iOS 双选择器 + 条件卸载 UIPasteControl) / Settings (倒计时/诊断)    |
|      RedactionPreviewScreen (PopScope 拦截左滑返回) / VaultScreen (.piivault)       |
|  Core: RedactionSessionController -> DetectionPipeline (2048px 切片 / 规则 / 压平)  |
|        VaultRepository (本地硬件加密词库 + 跨端 .piivault v1 口令备份/恢复)          |
|        NativeHostBridge (仅镜像共享 CoreHostApi，零平台推理依赖)                     |
|        FrameInferenceBackend (独立推理策略接口，默认 NoopFrameInferenceBackend)     |
|           ├── OnnxFrameInferenceBackend (直接持有 OnnxInferenceHostApi + CTC词表)  |
|           └── VisionFrameInferenceBackend (持有 VisionInferenceHostApi + forceFast)|
+------------------------------------+----------------------------------------------+
                                     | Pigeon (dartOut / kotlinOut / swiftOut)
                                     | CoreHostApi + NativeIntakeFlutterApi (@FlutterApi)
                 +-------------------+-------------------+
                 |                                       |
   OnnxInferenceHostApi (Android)          VisionInferenceHostApi (iOS)
+----------------------------------+    +-------------------------------------------+
|  Android Host (Kotlin)           |    |  iOS Host (Swift 5.0, iOS 18+, xcodegen)  |
|  - OrtInferenceManager           |    |  - FlutterImplicitEngineDelegate (注册)    |
|    onnxruntime-android:1.23.2    |    |  - FlutterSceneDelegate (句柄/遮罩/弹窗)   |
|    zxing-cpp:3.0.2               |    |  - 串行 mediaQueue + Swift 协作线程池 Vision |
|  - android/app/src/main/assets/  |    |    (PBKDF2 走系统全局并发队列)             |
|    models/*.onnx + keys          |    |  - VisionInferenceService (10s逃逸+背压)   |
|  - MediaCodecBridge / Keystore   |    |  - IosSourceRegistry (completeUnlessOpen) |
|  - JDK PBKDF2 (runBg) + AES-GCM  |    |  - ImageIO / CGPDFDocument (统一 CropBox) |
|                                  |    |  - Keychain (无 AccessGroup) + CryptoKit   |
+----------------------------------+    +-------------------------------------------+
```

**Android 模型资产隔离**：从 `pubspec.yaml` 移除全部 6 条 `assets/models/*` 条目，将 `manifest.json`、4 个 `.onnx` 与 `ppocr_keys_v1.txt` 迁入 `android/app/src/main/assets/models/`，同步更新 `scripts/fetch_models.py`、`OrtInferenceManager.kt` 与 `scripts/verify_apk_gates.py`（默认 `--profile` 升为 `"v0.3"`）。`CtcDecoder` 懒加载下沉至 `OnnxFrameInferenceBackend`，iOS 构建产物零模型文件残留。

---

### 2. Pigeon 强类型契约拆分、解码生命周期与错误码完备化

在 `pigeons/native_bridge.dart` 新增 `swiftOut`，将原单体 `NativeHostApi` 与无类型 `EventChannel` 拆分为 **3 个 `@HostApi()` + 1 个 `@FlutterApi()`**：

| 接口契约 | 子域 | 核心方法与契约边界 |
| :--- | :--- | :--- |
| `CoreHostApi`（双端共享） | 路径与缓存 | `getRuntimePaths()`、`sweepExpiredCache(activeSessionId, forceAll) -> CacheStatsDto`（新增 `inboxRemainingCount` 供无 Mac 真机观测 `Inbox` 零残留） |
| `CoreHostApi`（双端共享） | 统一导入 | `pickMediaSources(allowMultiple, MediaPickKind kind)`（`any \| photos \| documents`）、`consumePendingIntakeHandles() -> List<int>`（冷启动拉取并置位 `isFlutterIntakeReady`）、`importImageFromClipboard() -> int?`、`capturePaperDocumentInMemory() -> int?`（Android 走 CameraX，iOS 返 `null`，保持 `NativeHostBridge` 零推理耦合） |
| `CoreHostApi`（双端共享） | 解码与导出 | `probeMediaHeader`、`disposeSourceHandle`、`decodeInferenceFrame`、`extractFrameProxyRgb`（`240 px` 聊天代理图）、`releaseFrame`、`decodePreviewTile`、`commitImageBurnIn`、`renderBurnedTileRgb`、`renderPdfPageJpegWithMasks`、`shareExportFiles`、`copyImageSensitive`、`saveToPublicStorage` |
| `CoreHostApi`（双端共享） | 词库与签名 | `authenticateForVaultReveal`、`loadEncryptedVaultJson`、`saveEncryptedVaultJson`、`resetEncryptedVault`、`sealVaultBackup`、`openVaultBackup`、`pickAndReadVaultBackupEnvelope() -> String?`（取消返 `null`，`> 2 MB` 抛 `ERR_FILE_TOO_LARGE`）、`getProvisioningStatus() -> ProvisioningStatusDto?`（Android 或无描述文件返 `null`） |
| `OnnxInferenceHostApi`（Android） | 推理算子 | `runOcrDet`、`cropAndRunOcrClsRec`、`runYunetFace`、`scanBarcodes` |
| `VisionInferenceHostApi`（iOS） | 单帧推理 | `detectFrameWithVision(int frameHandle, bool forceFast) -> VisionFrameResultDto`（会话熔断状态由 Dart 传入，原生无会话状态） |
| `NativeIntakeFlutterApi`（`@FlutterApi`） | 异步入口 | `onIncomingIntakeHandles(List<int> sourceHandles)`、`onIntakeError(String errorCode)`（闭合 `UIPasteControl` 与快捷指令剪贴板失败的错误提示） |

**媒体解码句柄生命周期**：每个导入文件在原生注册为不透明 `sourceHandle`；Dart 切片循环每处理 1 页或 1 片 `2048 px` 窗口时，先调 `decodeInferenceFrame(sourceHandle, spec)` 获取持有该单片像素的临时 `frameHandle`，随即调 `FrameInferenceBackend.inferFrame(frameHandle)` 并按需调 `extractFrameProxyRgb(frameHandle, 240)`，最后在 `finally` 中调 `releaseFrame(frameHandle)` 释放单片像素；整份会话关闭时调 `disposeSourceHandle(sourceHandle)` 释放源映射。

新增核心 DTO 契约（运行诊断全量在 Dart 侧 `RedactionSessionController` 聚合，原生 `OSStatus` 经 `FlutterError.details` 透传至 `RedactionException.nativeOsStatus`）：

```dart
enum MediaPickKind { any, photos, documents }

class ProvisioningStatusDto {
  int remainingDays;
  int expirationEpochMs;
  bool isFreePersonalProfile;
}

class VisionTextTokenDto {
  String text;                  // Dart UTF-16 长度 N = text.length
  double confidence;            // [0.0, 1.0]
  double x0, y0, x1, y1;        // 左上角原点帧像素轴对齐外框
  Float64List charBoxesFlat;    // 长度 == 4 * N：[x0, y0, x1, y1, ...]
}

class VisionFrameResultDto {
  List<VisionTextTokenDto> tokens;
  List<NormalizedBoxDto> faceBoxes;     // 已外扩的 [0,1] 左上角坐标
  List<NormalizedBoxDto> barcodeBoxes;  // [0,1] 左上角坐标
  bool usedFastFallback;                // 本帧是否走 .fast
  int elapsedMs;
}
```

**解耦与错误码收敛**：
*   `NativeHostBridge` 与 `FakeNativeHostBridge` 移除 4 个 ONNX 算子方法；`DetectionPipeline` 默认回退至纯核心 `NoopFrameInferenceBackend`（核心层零测试替身耦合），由应用入口 `main.dart` 按平台显式注入 `VisionFrameInferenceBackend` 或 `OnnxFrameInferenceBackend`。
*   `ErrorCode` 新增 `errICloudNotDownloaded`、`errClipboardEmptyOrDenied`、`errPhotoSaveDenied`、`errVisionInferenceFailed`、`errVaultBackupAuthFailed` 与 `errUnknownNative`；`ErrorCode.fromNativeCode` 及双端兜底 `catch` 将未知异常统一映射为 `errUnknownNative`。

---

### 3. `iOS 27` `UIScene` 生命周期、五路统一句柄输入与双队列内存模型

**`UIScene` 注册时序与冷启动就绪门控**：
*   `AppDelegate` 实现 `FlutterImplicitEngineDelegate`，在 `didInitializeImplicitFlutterEngine` 内完成插件、Pigeon 通道与 `IosPasteControlFactory` 注册。
*   `SceneDelegate` 继承 `FlutterSceneDelegate`：① 在 `willConnectTo` 与 `openURLContexts` 接管文件 URL 与 `piiredactor://paste`，双端宿主均维护 `isFlutterIntakeReady` 门控（在 Dart 首次调用 `consumePendingIntakeHandles()` 置 `true` 前，所有到达句柄均入队缓冲，避免通道未注册时丢句柄致 FD 泄漏）；热启动收到新句柄而 Dart 正处于未导出的活跃编辑会话（`SessionState.editing`）时，弹出确认框由用户选择「追加到当前会话」或「放弃未保存编辑并新建会话」，防止人工手绘遮罩被静默覆盖；`UIPasteboard.general` 读取严格约束在主线程且 `UIApplication.shared.applicationState == .active` 之后执行（禁止在 `willConnectTo` 后台态提前读取）；② `sceneWillResignActive` 覆盖 `.statusBar + 1` 隐私遮罩窗（应用内发起 `LAContext` 或相册授权时由 `isSystemAuthDialogInFlight` 抑制闪烁）；③ 选择器与分享面板锚定活跃 `UIWindowScene` 顶层控制器。

**五路导入统一收敛至 `IosSourceRegistry`（`sourceHandle` + `onIntakeError`）**：

```mermaid
flowchart LR
  S1["用其他应用打开 (Documents/Inbox)"] --> I1["打开只读 FileHandle + 无条件立即 unlink + 体积校验"]
  S2["选取文件/PDF (UIDocumentPicker, asCopy=false)"] --> I2["SecurityScope + 离线 iCloud 阻断 + NSFileCoordinator"]
  S3["选取照片 (PHPicker, 零相册读权限)"] --> I3["loadFileRepresentation 流式读入"]
  S4["首页 UIPasteControl (无裁剪/无遮罩 UiKitView)"] --> I4["paste(itemProviders:) 回调内直读 (<=25MB 内存 / 25-50MB 映射)"]
  S5["快捷指令 (piiredactor://paste)"] --> I5["热启动直读剪贴板 / 冷启动置待读位由 consumePendingIntakeHandles 拉取"]
  I1 --> REG["IosSourceRegistry (OSAllocatedUnfairLock: 有界 Data 或 completeUnlessOpen 匿名映射)"]
  I2 --> REG
  I3 --> REG
  I4 --> REG
  I5 --> REG
  REG --> H["isFlutterIntakeReady ? onIncomingIntakeHandles : pendingQueue (失败走 onIntakeError)"]
```

*   **锁屏安全的匿名映射与无条件 `Inbox` 清除**：`Documents/Inbox/` 传入文件（含 `0` 字节与 `> 50 MB` 超限件）一律先打开只读 `FileHandle` 并**无条件立即 `unlink`**，再按体积校验报错（`0` 字节抛 `ERR_MEDIA_CORRUPT`，`> 50 MB` 抛 `ERR_FILE_TOO_LARGE`）。`≤ 25 MB` 媒体优先存有界 `Data`；`25–50 MB` 媒体写入附加 `FileProtectionType.completeUnlessOpen` 硬件加密的临时文件，在句柄条目中同时持有只读 `FileHandle`（锁屏期间保活文件密钥，避免 `FileProtectionType.complete` 引发不可捕获 `SIGBUS`）与 Foundation 标准 `Data(contentsOf: fileURL, options: .alwaysMapped)`（替代手写 POSIX `mmap`/`munmap`，可回收 clean page 不计入 `phys_footprint`），随即立即 `unlink` 路径，并通过 `CGDataProvider(data:)` 统一对接 `CGImageSourceCreateWithDataProvider` 与 `CGPDFDocument(provider)`。
*   **`UIPasteControl` 与 `piiredactor://paste` 授权边界**：iOS 对 `UIPasteControl` 实施防点击劫持可见性校验，任何裁剪、缩放、阴影或浮层遮挡均会导致免弹窗豁免失效，因此该控件固定于首页非滚动区域、无裁剪/无阴影并在弹窗或路由覆盖时由父级显式状态位条件卸载；其内部在 `paste(itemProviders:)` 回调直接注入 `IosSourceRegistry` 并推送句柄（失败走 `onIntakeError`）。`piiredactor://paste` 通过设置页与 `README.md` 的 2 步自建指引交付（单图剪贴板边界），需用户在系统设置一次性开启「从其他 App 粘贴：允许」。

**线程模型隔离与超长图单一匿名光栅映射**：
*   宿主明确分离三类执行上下文：① 串行 `mediaQueue` 负责媒体解码、PDF 渲染、画布瓦片、句柄释放与 Keychain；② `iOS 18+` `Vision.RecognizeTextRequest` 为 Swift Concurrency `async` 接口，通过 `Task.detached(priority: .userInitiated)` 运行在 Swift Cooperative Thread Pool（Dart 顺序 `await` 约束逻辑并发度 1，进程级 `inFlightHungAccurateCount >= 2` 将协作线程池滞留上界锁定在 `≤ 2` 条；若 Phase 0 探针 1 实测协作线程池受阻，则回退为隔离的并发 GCD `visionQueue` + `VNImageRequestHandler`）；③ 罕见的 PBKDF2 一次性派生直接派发至 `DispatchQueue.global(qos: .userInitiated)` 不阻塞媒体队列。跨上下文访问 `IosSourceRegistry` 句柄与帧表均受 `OSAllocatedUnfairLock` 保护。
*   `autoreleasepool {}` 仅包裹同步 `ImageIO` / `CoreGraphics` / `CGPDFPage` 代码段（不包裹 `async` `RecognizeTextRequest`）。
*   **长图（`cropTop >= 0 || height > 4096`）分带旋正光栅映射与导出分流**：鉴于 `ImageIO` 无区域解码能力，且 Dart `DetectionPipeline` 对 `H/W > 2.5`（含 `height <= 4096` 的 1.5–2 屏长图）即会传入 `cropTop >= 0`，iOS 侧对满足 `cropTop >= 0 || height > 4096` 的源图统一按需懒构建**单一** `FileProtectionType.completeUnlessOpen` 匿名 `unlink` 光栅文件（持只读 `FileHandle` + `.alwaysMapped` `Data`）：首次解码后**严禁分配整图 `CGBitmapContext`**，改以 `2048 px` 高度逐带调用 `CGImage.cropping(to:)` 绘制至可复用的小 `CGBitmapContext` 并流式 `FileHandle.write` 旋正至 `.up`（若已为 `.up` 8-bit 可直接逐行拷贝），写毕立即释放整图 `CGImage`；后续推理切片、画布预览与 `renderBurnedTileRgb` 分带导出均按行字节偏移零拷贝切片。对于 `cropTop == -1 && maxLongEdge <= 2240` 的整图缩略请求（含长图切片结束后的 `1600 px` `longProxy` 代理图提取），直接走 `CGImageSourceCreateThumbnailAtIndex` 而不重读全光栅。多文件批量会话（最多 9 份）采用**单活/LRU 光栅缓存**（仅保留当前活跃 `sourceHandle` 的大光栅文件，避免 9 张长图同时占住 `> 1 GB` 临时空间）。导出继续复用 `RedactionSessionController` 既有分流：常规图（`height <= 4096`）走 `commitImageBurnIn`，超长图（`height > 4096`）走 `renderBurnedTileRgb` + Dart `StreamingPngEncoder`，PDF 走 `renderPdfPageJpegWithMasks` + Dart `PdfImageWriter`。

---

### 4. `Apple Vision` 超时逃逸、几何变换与 UTF-16 `charBoxes` 对齐

*   **`iOS 18+` 原生接口、非结构化超时逃逸与双层熔断**：
    *   统一基于 `IPHONEOS_DEPLOYMENT_TARGET = 18.0` 直接使用 `Vision.RecognizeTextRequest`（`["zh-Hans", "en-US"]`、`automaticallyDetectsLanguage = true`、`usesLanguageCorrection = false`），不再维护不可测的 `iOS 17` 遗留分支。
    *   单切片 `.accurate` 与 `.fast` 均经 `Task.detached(priority: .userInitiated)` 与非结构化超时竞速（单次恢复守卫 + `10.0 s` `DispatchSourceTimer`）执行，含人脸与条码的整帧调用设 `25.0 s` 硬上限：
        *   **正常返回空数组 `[]`**：直接视为合法 0 文本结果，不重试、不报错；
        *   **超时或抛错**：返回 `usedFastFallback = true` 并以 `.fast` 重试一次（二次失败才抛 `ERR_VISION_INFERENCE_FAILED`）。Dart `VisionFrameInferenceBackend` 收到单会话首次降级后，本会话剩余切片传入 `forceFast = true`（新会话自动复位）；Swift 侧另维护进程级原子计数 `inFlightHungAccurateCount`（超时逃逸 `+1`、滞留任务退出 `-1`），达到 `>= 2` 时跨会话强制直走 `.fast`，将 Swift 协作线程池滞留任务总量锁定在 `≤ 2` 条。
    *   同一 `.up` `CGImage` 顺序执行人脸检测（顶 `+15%`、左/右/底 `+5%` 安全外扩裁剪至 `[0, 1]`）与条码检测。
*   **左下→左上坐标翻转与 `CGPDFPage` `.cropBox` 统一渲染**：
    *   Vision 左下角 `[0, 1]` 框经 `toImageCoordinates(..., origin: .upperLeft)` 翻转为左上角像素坐标；PDF 推理帧、预览与压平导出共用 `PdfPageRenderer.drawCropBox`（先铺 `#FFFFFF` 白底再应用 `CGPDFPage.getDrawingTransform(.cropBox, ...)`），按 `72 pt/in` 换算目标像素并报告 `/Rotate` 旋正后的视觉 `pageWidthPt` / `pageHeightPt`。
*   **UTF-16 码元 `charBoxesFlat` 1:1 映射不变式**：
    *   按扩展字素簇调用 `candidate.boundingBox(for:) -> NormalizedRect?`，按字素簇的 UTF-16 码元数水平均分子框并对 `nil`/零宽框线性插值，保证 `charBoxesFlat.count == 4 * text.utf16.count`（对应 Dart `4 * text.length`）。

---

### 5. Keychain 单机锁、跨端 `.piivault` v1 规范与 7 天自签续航

*   **无 Access Group Keychain 与全目录禁 iCloud 备份**：`VaultKeychainBridge` 以 `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` 存储 256-bit KEK（不设 `kSecAttrAccessGroup` 防重签 `-34018`）；除首次无 `vault.enc` 的 `errSecItemNotFound` 外，其余异常一律 Fail-Closed 抛 `ERR_VAULT_DECRYPT_FAILED`（`OSStatus` 写入 `details`）。冷启动对全部沙箱目录设 `isExcludedFromBackup = true`。
*   **跨端 `.piivault` v1 精确信封规范（集成于 `VaultRepository`）**：
    *   明文载荷复用 `VaultRepository` 既有 `{"schema_version": 1, "custom_words": [...], "allowlist": [...]}`；口令要求 `≥ 8` 字符、纯 UTF-8 编码（不做 NFKC）。
    *   外层加密信封锁定以下精确 JSON Schema（双端 KDF 均为 `PBKDF2-HMAC-SHA256`、`600000` 次迭代、派生 `256-bit` 密钥、`AES-256-GCM`、`AAD = UTF8("piivault:v1")`）：
        ```json
        {
          "format": "piivault",
          "schema_version": 1,
          "kdf": "PBKDF2-HMAC-SHA256",
          "iterations": 600000,
          "salt_b64": "<Base64(16B random salt)>",
          "iv_b64": "<Base64(12B random IV)>",
          "ciphertext_b64": "<Base64(ciphertext || 16B GCM tag)>"
        }
        ```
        iOS 端显式拼接 `sealedBox.ciphertext + sealedBox.tag`（禁用含 `nonce` 前缀的 `.combined`）；双端在 KDF 前校验全部字段取值与字节长度（`salt == 16 B`、`iv == 12 B`、`ciphertext_b64 >= 16 B`、`iterations == 600000`）；导入文件硬限 `≤ 2 MB`（iOS 同步执行 SecurityScope 与离线 iCloud `.notDownloaded` 阻断）。Android 端 KDF 跑在后台 `runBg` 执行器防 ANR；`merge` 模式按既有最小长度（`customWordMinLen = 2`、`allowlistMinLen = 1`，去首尾空白、保留大小写）求并集去重，冲突时白名单优先；校验失败均抛 `ERR_VAULT_BACKUP_AUTH_FAILED` Fail-Closed。
*   **导出清理、`.piivault` UTType 与 7 天自签倒计时**：剪贴板导出 `localOnly = true` + `300 s` 过期；iOS `saveToPublicStorage` 按 MIME 分流——`image/*` 按需申请 `.addOnly` 写入相册，`application/pdf` 与 `application/octet-stream`（`.piivault`）弹出 `UIDocumentPickerViewController(forExporting: [url], asCopy: true)` 存储到「文件」App（Android `saveToPublicStorage` 将所有非 `image/*` 路由至 `MediaStore.Files`）；`Info.plist` 为 `.piivault` 声明 `UTExportedTypeDeclarations`（继承 `public.json` / `public.data`）且导入选择器以 `[.item]` 兜底，防止跨端备份文件变灰不可选。PDF 与 `.piivault` 导出文件写入 `exports/<subdir>/` 子目录后经 `shareExportFiles` / `saveToPublicStorage` 导出，**不在 `UIActivityViewController` 回调内立即删文件**（避免 AirDrop/微信异步拷贝读到 0 字节），统一由 5 分钟宽限期 `sweepExpiredCache` 清扫。`ProvisioningProfileInspector` 从 `embedded.mobileprovision` 二进制截取 `<plist>...</plist>` 解析 `ExpirationDate` 与 `isFreePersonalProfile`（有效期 `≤ 8 天` 且不含 `ProvisionsAllDevices == true`；缺失或解析失败静默返回 `null`），UI 侧依据 `expirationEpochMs` 在剩余 `< 24 小时` 时精确显示「不足 24 小时（今日到期）」。

---

### 6. Phase 2a 共享 Dart 规则补丁、双 Bug 修复与 iOS 界面适配

*   **Bug 1 修复（分离归一化帧宽与原始手机屏宽）**：系统包含 `auto`、`chat`、`document` 三种脱敏模式，其中 `auto` 模式通过常见手机屏宽等线索自动激活聊天模式。`DetectionPipeline` 与 `RedactionSessionController`（含模式切换与白名单重算）保持 `imageWidth: frame.width.toDouble()` 用于坐标归一化，另透传可选 `sourcePixelWidth: header.width` 供 `ChatLayoutDetector` 匹配常见手机屏宽，并补入 `1206`（iPhone 16 Pro）。
*   **Bug 2 修复（过滤左上角灵动岛状态栏时钟）**：`ChatLayoutDetector` 截断聊天顶栏高度时，仅采纳水平中心位于 `[0.25 * w, 0.75 * w]` 的居中时间戳。
*   **三项低回归外网文本规则补丁**：
    1. **E.164 国际手机号（`RegexDetector`）**：仅在保留空格与标点的原文扫描通道（`_scanRaw`）执行，不进入去空格拼接通道（`_scanCompact`）；带分隔符形式仅允许空格、连字符、点号与圆括号（排除逗号与斜杠以防误报千分位金额），左边界仅排除前导数字或 `+`（兼容 OCR 粘连如 `Tel+1 415-555-0199`），右边界保持 `_isNonAlnumBoundary`，配合自定义 `validator` 排除日期与多点版本号，同时支持无分隔符标准 E.164（`10–15` 位）。
    2. **英文强/宽表单锚点、封口黑名单与停止头（`FormAnchorDetector`）**：按冒号切出 `head` 后转小写并压缩连续空白（允许剥离前导序号或 `*`），先过滤 34 项封口黑名单，再对英文强锚点（单值扫描）与英文宽锚点（6 项地址锚点，右邻多段连续扫描）执行独立整词组全匹配（禁用 `endsWith` 后缀匹配）；`_isStopHeader` 同样在切掉冒号后对 24 项英文停止头执行大小写不敏感整词/词组全匹配（禁用 `startsWith`，防止误截断 `Agency`、`Sexton` 或 `Salt Lake City`）。
    3. **聊天模式 32 位 `@handle`（`ChatLayoutDetector`）**：聊天模式 `@` 提及上限由 12 位扩至 32 位，排除邮箱内部 `@` 并剥离尾部常见中英文句末标点（防止 `,` / `.` 污染「加入白名单」词条；不放入全局 `RegexDetector`，防止误涂代码注解）。
*   **iOS 界面适配（统一使用 `defaultTargetPlatform == TargetPlatform.iOS` 以支持桌面 Widget 单测）**：`RedactionPreviewScreen` 根部包裹 `PopScope(canPop: false)`；`HomeScreen` 在 iOS 隐藏 `拍照直脱` 按钮、拆出双选择器、固定非滚动区条件卸载的 `IosPasteControlView`、显示 `零联网 · 零相机权限 · 零目录残留` 徽标与 `≤ 2 天` 续签提醒条；`SettingsScreen` 在 iOS 将「零权限验真」中的相机权限行改为 `无（已移除）`。

---

### 7. 无 Mac 云端构建与自动化门禁架构（`xcodegen` + 无头 XCTest + `verify_ipa_gates.py`）

*   **声明式工程生成（`ios/project.yml`）**：`xcodegen` 生成单应用 Target `Runner` 与单测 Target `RunnerTests`（`IPHONEOS_DEPLOYMENT_TARGET: "18.0"`、`ARCHS[sdk=iphoneos*]: arm64`、`SWIFT_VERSION: "5.0"`、零 `Podfile`，显式声明 `Runner-Bridging-Header.h`、`AppFrameworkInfo.plist` 与 Flutter `xcode_backend.sh` 构建脚本阶段）。
*   **GitHub Actions 流水线（`.github/workflows/release-ios.yml`）**：锁定 `flutter-version: '3.50.3'` 与固定版本 `xcodegen 2.42.0`（Release 二进制 + SHA-256 校验）；默认 `runs-on: macos-15`（支持 `workflow_dispatch` 切换 `macos-26`）并设 `paths` 过滤；按依赖顺序先执行 `flutter pub get` → `dart run pigeon` → `xcodegen generate` → `flutter build ios --simulator --config-only`（确保 `Generated.xcconfig` 就绪）→ 无头 Simulator `xcodebuild test` → `flutter build ios --release --no-codesign --tree-shake-icons` → 封装无签名 `.ipa`、`.dSYM.zip` 与 `SHA256SUMS.txt` → 运行 `verify_ipa_gates.py`。
*   **IPA 硬门禁（`scripts/verify_ipa_gates.py`）**：① 包体 `≤ 20 MB`；② 零 `.onnx` 与 `ppocr_keys_v1.txt`；③ 仅审计 `Payload/Runner.app/Runner` 主二进制（排除 `Flutter.framework`），按大端/小端校验 Thin 与 Fat 头仅含 `arm64`；④ 校验 `Info.plist` 必含键与禁声明权限/宽泛 ATS；⑤ 校验 `flutter_assets` 含 `LICENSE` 与 `THIRD_PARTY_LICENSES.txt`。

---

## Alternatives Considered

### Alternative A: 在 iOS 移植 `onnxruntime-objc` + 4 个 `.onnx` 模型 + `ZXingCpp` 对齐 Android 细粒度算子接口

*   **Pros**: 可复用现有 Android 4 个 ONNX / 条码 Pigeon 算子签名，保持双端模型输出一致。
*   **Cons**: 引入 C++ CocoaPods（`onnxruntime-objc`、`ZXingCpp`），在无本地 Mac Xcode 调试器条件下手写张量预处理与透视裁剪排障周期长；捆绑权重使 IPA 膨胀至约 `55 MB`，增大无线重签传输耗时与失败风险；`PP-OCRv4_rec` 动态宽度在 CoreML 下存在图重编译与退回 CPU 风险。
*   **Reason for Rejection**: 无本地 Mac 调试环境下原生 C++ Pods 排障代价高且包体突破 `20 MB` 上限；改用 0 MB 系统内置 `Apple Vision` 与单帧粗粒度桥接（见 [pii-redactor-mobile-ios-rfc.md](./pii-redactor-mobile-ios-rfc.md)）。

### Alternative B: 首版构建双 Target（主应用 + 纯 Swift Share Extension `.appex`）承接系统相册分享

*   **Pros**: 可在 iOS 系统分享面板顶部应用行直接点击图标启动。
*   **Cons**: 免费 Apple ID 单机最多激活 3 个 App ID，SideStore 与主应用已占 2 个，加入 Share Extension 直接占满 `3/3` 且无余量；SideStore 重签改写 App Group ID 易引发主应用与扩展容器通信中断；扩展进程受约 `120 MB` 内存限制，长图与多页 PDF 仍需跳转主应用。
*   **Reason for Rejection**: 为保留免费 Apple ID 自签名额余量并规避重签 App Group 通信中断风险，首版采用单 Target 主应用配双选择器、`UIPasteControl`、`CFBundleDocumentTypes` 与零名额快捷指令。

### Alternative C: 构建纯本地离线主屏幕 PWA（Safari「添加到主屏幕」免签 Web 应用）

*   **Pros**: 绕开苹果 7 天自签周期，无需 macOS CI 即可在 Windows 构建更新。
*   **Cons**: WebKit 沙箱无法调用原生 `Apple Vision` 硬件加速，且移动端 Safari `<canvas>` 面积与内存上限难以承载 15 屏超长图；无法注册 `CFBundleDocumentTypes` 承接微信/文件「用其他应用打开」PDF；无法提供 `sceneWillResignActive` 后台遮罩窗与免弹窗 `UIPasteControl`。
*   **Reason for Rejection**: WebKit 沙箱缺失原生 `Vision` 加速、系统文档关联与后台隐私遮罩能力，不满足多页 PDF/长图性能及本机隐私要求。

### Alternative D: 首期购买 `$99/年` Apple Developer Program 走 TestFlight 或 Ad-Hoc 1 年期分发

*   **Pros**: 免除 7 天续签周期与 3 个 App ID 限制，可使用标准 App Group 与 Keychain 权限组。
*   **Cons**: 在个人日常工作流尚未完成实机验证前产生固定 `$99/年` 续费支出。
*   **Reason for Rejection**: 初期仅个人自用，采用免费 Apple ID + SideStore 每日 Wi-Fi 自动续签 + 7 天预警 + `.piivault` 口令备份即可免除 `$99/年` 年费运行；工程采用标准 `xcodegen` / `UIScene` 结构，后续无需重构主架构即可切换付费签名并扩展 Share Extension。

### Alternative E: 脱离现有 Flutter 跨端仓库，另起纯 Swift / SwiftUI 独立 iOS 工程

*   **Pros**: 省去 Flutter 引擎（约 `14–17 MB`）体积与 `UiKitView` 挂载逻辑。
*   **Cons**: 需重写并双端重复维护二级防误删画布、全部 PII 检测器、`TilerMerger`、无文本层 `PdfImageWriter`、流式 PNG 编码器与 Tier A 单测，导致双端脱敏规则持续分叉。
*   **Reason for Rejection**: 违背移动仓跨端共享核心原则，需双端重复维护同一套规则、画布与导出逻辑并引入长期分叉风险。

### Alternative F: 在 Flutter 视图层套用 `UITextField.isSecureTextEntry` 私有层级技巧模拟全局防截屏

*   **Pros**: 尝试在 iOS 上模拟 Android `FLAG_SECURE` 阻断前台手动截屏。
*   **Cons**: 依赖未公开 UIKit 内部子图层结构，将 Flutter `CAMetalLayer` 移入 `UITextField` 在 `iOS 26/27` 与 Impeller Metal 下存在黑屏、触控错乱与 `UiKitView` 合成异常风险。
*   **Reason for Rejection**: 依赖未公开 UIKit 图层在 `iOS 27` 与 Impeller 下存在黑屏与触控失效风险；锁定公开 API `sceneWillResignActive` 遮罩窗 + 剪贴板 `localOnly`/5 分钟过期 + 禁 iCloud 备份作为隐私防线。

---

## Risks & Mitigations

| 风险域 | 触发场景与失败模式 | 缓解与回退机制 |
| :--- | :--- | :--- |
| **免费自签断签与 `RPPairing` 失效** | 外出超 7 天未连 Wi-Fi 续签，或 `iOS 27` 升级重置无线配对导致卸载重装、单机 Keychain KEK 失效。 | 首页与设置页在剩余 `≤ 2 天` 展示续签提醒；Keychain 不绑 `kSecAttrAccessGroup` 确保常规续签原地保留；`VaultRepository` 提供跨端 `.piivault` v1 口令加密备份，重装后无损恢复（见 §5）。 |
| **`iOS 27` Vision 阻塞、漏行与置信度漂移** | `.accurate` 触发不可取消 ANE 阻塞、同行多栏合并或离散置信度偏离 `0.70` 基线。 | 非结构化 `10.0 s` 超时逃逸 + `.fast` 降级 + Dart 会话熔断 + Swift 进程级 `inFlightHungAccurateCount >= 2` 跨会话硬门控（总滞留线程 `≤ 2`）；Phase 0 探针 2 实测校准置信度与同行合并率（见 §4）。 |
| **超长图与多页 PDF Jetsam 内存强杀** | `1290×32000` 15 屏长图解码与 Vision/Impeller 缓冲并发叠加突破 `phys_footprint` 墙。 | 超长图单次解码写入单一 `completeUnlessOpen` 匿名映射光栅文件（可回收干净页）并零拷贝切片；Phase 0 实测 `phys_footprint >= 190 MB` 时收紧 iOS 长图门禁至 `36 MP`（见 §3）。 |
| **无本地 Mac 排障盲区与 macOS CI 配额** | 真机偶发崩溃无本地 Xcode 联调；高频提交消耗 GitHub Actions macOS 分钟数。 | Release 归档 `.dSYM.zip`；Dart 侧聚合纯内存零明文诊断面板（原生 `OSStatus` 经 `FlutterError.details` 透传，`inboxRemainingCount` 校验零残留）；CI 配置 `paths` 过滤控时（见 §2、§7）。 |
| **苹果免费自签服务端策略变动** | 苹果调整免费个人证书配额或 Anisette（SideStore 体系中生成苹果设备鉴权头的服务）接口导致短期不可用。 | 工程保持零私有补丁的标准 `xcodegen` 构建，可随时切换付费开发者签名做 1 年期 Ad-Hoc / TestFlight 分发而无需改动业务架构。 |

---

## Non-Functional Requirements

*   **Security & Privacy（安全、零联网与零持久化目录残留）**：
    *   **零联网与最小按需权限**：iOS 业务代码零网络调用；`Info.plist` 禁声明相机、麦克风、定位、相册读取权限及 `NSAllowsArbitraryLoads == true`，仅在主动保存到相册时按需请求 `.addOnly`。
    *   **零持久化目录残留与锁屏安全匿名映射**：`Documents/Inbox/` 传入文件（含 0 字节与超限件）在入口无条件 `unlink`（`inboxRemainingCount == 0`）；`≤ 25 MB` 媒体走有界内存，`25–50 MB` 媒体与超长图光栅走 `FileProtectionType.completeUnlessOpen` 匿名 `unlink` 映射；离线 iCloud 文件返回 `ERR_ICLOUD_NOT_DOWNLOADED` Fail-Closed。
    *   **本机防泄漏与零明文观测**：切后台覆盖 `.statusBar + 1` 遮罩窗；剪贴板导出 `localOnly = true` + `300 s` 过期；全目录 `isExcludedFromBackup = true`；Keychain KEK 不绑 `kSecAttrAccessGroup`；词库与 `.piivault` 异常一律 Fail-Closed；日志、异常栈与诊断面板零文件名、零 URI、零识别明文（Release 模式 `debugPrint` 置空）。
    *   **协议与仓库隔离**：遵守 `MPL-2.0`，禁引入 `PyMuPDF`/`MuPDF`、`PDFium`、`libheif` 或 `OpenCV`，禁修改桌面仓 `D:\Projects\pii-redactor`。
*   **Performance, Memory & Footprint（性能、Jetsam 预算与包体指标）**：
    *   **包体上限**：无签名 `arm64` IPA `≤ 20 MB`（`20,971,520` 字节），零 `.onnx` 与 `ppocr_keys_v1.txt`；Android `arm64-v8a` APK 维持 `≤ 65 MB` 与 `16 KB` 对齐。
    *   **推理与派生耗时目标**：`iOS 27.0.1` 实机 12 MP 单图热启动（同会话第 2 张及以上）推理耗时目标 `inferenceMs <= 2500`；单切片超时 `10.0 s`、整帧硬上限 `25.0 s`；60 万次 PBKDF2-HMAC-SHA256 派生在 iOS 系统全局并发队列目标耗时 `< 250 ms`（Android 跑在后台 `runBg` 执行器不阻塞 UI 线程）。
    *   **峰值内存预算**：15 屏超长图（`1290×32000`）与 20 页混合 PDF 目标峰值 iOS `phys_footprint < 220 MB`，压测无 Jetsam 或主线程 Watchdog `0x8badf00d` 终止。
*   **Rollout, Signing Continuity & Rollback（云端交付、7 天续签与回滚）**：
    *   GitHub Actions iOS 流水线每次发布归档无签名 `.ipa`、`SHA256SUMS.txt` 与 `Runner.app.dSYM.zip`。
    *   个人自用依靠 SideStore + 每日 Wi-Fi 快捷指令静默续签、剩余 `≤ 2 天` 提醒及跨端 `.piivault` 备份维持可用；新版本异常时可回退上一版 Release `.ipa` 并导入 `.piivault` 恢复词库，Android 发布链路独立不受影响。

---

## Additional Resources

*   前置定稿概念简报：[docs/designs/pii-redactor-mobile-ios-rfc.md](./pii-redactor-mobile-ios-rfc.md)
*   工作区同源简报：[concepts_brief.md](../../concepts_brief.md)
*   移动端 Android 批准基线设计：[docs/designs/pii-redactor-mobile.md](./pii-redactor-mobile.md)
*   定稿视觉原型（方案 A：Warm Mineral × Swiss Minimalism）：[reports/PII脱敏移动端_界面原型设计_20261214.html](../../reports/PII脱敏移动端_界面原型设计_20261214.html)

---

## Future Improvements

*   **Phase 2b — 外网应用 OLED 深色模式与多应用聊天布局检测器演进**：待 Phase 2a 在 `iOS 27.0.1` 真机采集真实 `Vision` 坐标与深色背景统计样本后，扩展 `ChatLayoutDetector` 支持深色背景采样及 Telegram / Discord / X / ChatGPT 对话布局。
*   **Phase 2b — 按需评估内存级纸质文档扫描相机（`VNDocumentCameraViewController`）**：因 `capturePaperDocumentInMemory()` 已保留在共享 `CoreHostApi`，后续按需接入系统 `VisionKit` 扫描器时无需改动桥接分层。
*   **付费 Apple Developer 签名切换**：后续若升级付费开发者账号，解除 3 个 App ID 限制后可在现有 `xcodegen` 与 `UIScene` 工程上扩展 `< 30 MB` 纯原生 Swift Share Extension 及 1 年期分发。

---

## Detailed Implementation Plan

### Execution Phases & Checkpoints

在前置探针阶段（`Phase 0`）后，49 项文件变更按 5 个顺序阶段（`Phase 1` → `Phase 5`）推进，每阶段结束均保持仓库可编译、可静态分析与可测试：

1.  **Phase 0（云端构建与 `iOS 27.0.1` 真机探针）**：在独立探针分支基于最小 `ios/project.yml` + `UIScene` + `VisionInferenceService` + `UIPasteControl` 骨架经 GitHub Actions 编译并由 SideStore 装机，完成 `Open Questions` 3 项实测并回写决议表。
    *   *Exit Checkpoint*：冷启动无崩溃、`UIPasteControl` 单击免弹窗通过；单图与 `1290×32000` 长图完成 Vision 回调且无强杀、实测 `phys_footprint` / 耗时 / 降级率已回写决议表；打开长图锁屏 30 秒解锁无 `SIGBUS`；执行 1 次 SideStore 续签后 Keychain 测试项正常读回；写定默认 Runner 标签。
2.  **Phase 1（Android 模型资产物理隔离：Items 1–6）**：从 `pubspec.yaml` 剥离模型资产并迁入 `android/app/src/main/assets/models/`，更新拉取脚本、Kotlin 加载路径与 APK 门禁。
    *   *Exit Checkpoint*：`flutter analyze`、`flutter test` 与 Android Release APK `verify_apk_gates.py --profile v0.3` 全部通过。
3.  **Phase 2（Pigeon 契约拆分、推理后端解耦、`main.dart` 通道迁移与 Android `.piivault` 原语/单测：Items 7–17）**：先改 `pigeons/native_bridge.dart` 并运行 `dart run pigeon`，再同步适配 Dart 桥接/后端/控制器/`main.dart`（含 `NativeIntakeFlutterApi` 与 `isFlutterIntakeReady` 门控，保障 Android 冷/热启动分享不中断）及 Android Kotlin 宿主与 JVM 单测。
    *   *Exit Checkpoint*：`dart format`、`flutter analyze`、既有 Tier A 单测、`./gradlew testDebugUnitTest` 与 Android APK 构建全部通过。
4.  **Phase 3（外网文本规则补丁、双 Bug 修复、`VaultRepository` `.piivault` 集成与核心单测：Items 18–25）**：落地封口英文词表、E.164 正则与 `validator`、表单锚点/聊天检测器修复、`VaultRepository` 备份恢复及精确受影响既有单测 + 新增纯 Dart 单测。
    *   *Exit Checkpoint*：`flutter test --coverage` 全量通过且 `lib/core/` 行覆盖率 `≥ 85%`。
5.  **Phase 4（iOS `xcodegen` 工程、Swift 薄宿主与无头 XCTest：Items 26–40）**：创建完整 `ios/` 声明式工程（`iOS 18.0+`）、双队列宿主、`completeUnlessOpen` 匿名映射与超长图单光栅文件、`VisionInferenceService`、Keychain/`.piivault` 模块与两套 Swift XCTest。
    *   *Exit Checkpoint*：macOS CI 上 `xcodegen generate` → `flutter build ios --simulator --config-only` → 无头 Simulator `xcodebuild test` 全部通过。
6.  **Phase 5（跨端/iOS UI 适配、IPA 硬门禁、CI 流水线与文档：Items 41–49）**：完成首页双选择器、条件卸载 `UIPasteControl`、画布 `PopScope`、设置页倒计时/零明文诊断、Widget 单测（桌面 `debugDefaultTargetPlatformOverride` 实跑 iOS 分支）、`verify_ipa_gates.py`、`release-ios.yml` 与文档更新。
    *   *Exit Checkpoint*：双端 CI 门禁（`verify_apk_gates.py --profile v0.3` 与 `verify_ipa_gates.py`）及 `iOS 27.0.1` 真机 Tier B（真机端到端验收 `AC-1` ~ `AC-6`）全部通过。

---

### Target Files to Create/Modify

#### 1. `./pubspec.yaml` (Modify)

*   **Type / Scope**: Flutter 依赖与跨端资产清单配置（Phase 1）
*   **Proposed Changes**: 从 `flutter.assets` 删除全部 6 条 `assets/models/*` 条目，仅保留 `assets/icon/app_icon.png`、`LICENSE` 与 `THIRD_PARTY_LICENSES.txt`。保持 `material_ui: 1.13.0` 与 `pigeon: 26.0.1` 精确版本锁定，不引入 `^` / `any` 范围约束或任何新增第三方包。

#### 2. `./assets/models/manifest.json` → `./android/app/src/main/assets/models/manifest.json` (Move: Delete + Create)

*   **Type / Scope**: Android 离线模型 SHA-256 校验清单（Phase 1）
*   **Proposed Changes**: 将 5 个 Android ONNX/词表文件的校验清单从跨端 `assets/models/` 迁入 Android `AssetManager` 专属目录。

#### 3. `./.gitignore` (Modify)

*   **Type / Scope**: Git 忽略规则（Phase 1）
*   **Proposed Changes**: 将模型二进制忽略路径更新为 `android/app/src/main/assets/models/*.onnx`、`android/app/src/main/assets/models/ppocr_keys_v1.txt`、`android/app/src/main/assets/models/*.zip`；保留既有 `*.piivault` 忽略项，新增忽略 iOS 生成工程与构建产物（`ios/Runner.xcodeproj/`、`ios/Runner.xcworkspace/`、`ios/Flutter/ephemeral/`、`ios/Flutter/Generated.xcconfig`、`ios/Flutter/flutter_export_environment.sh`、`*.ipa`、`*.dSYM.zip`、`*.mobileprovision`）。

#### 4. `./scripts/fetch_models.py` (Modify)

*   **Type / Scope**: Python 离线模型拉取与校验脚本（Phase 1）
*   **Proposed Changes**: 将 `MODELS_DIR` 更新为 `REPO_ROOT / "android" / "app" / "src" / "main" / "assets" / "models"`。

#### 5. `./scripts/verify_apk_gates.py` (Modify)

*   **Type / Scope**: Android Release APK 硬门禁脚本（Phase 1）
*   **Proposed Changes**: 将 `MANIFEST_PATH` 更新为 `android/app/src/main/assets/models/manifest.json`，将 `gate_assets_and_models` 内 APK 归档路径 `arc_path` 从 `assets/flutter_assets/assets/models/{mname}` 更新为 `assets/models/{mname}`，并将 `gate_permissions` 函数签名默认参数与 CLI `--profile` 默认值均从 `"v0.2"` 升级为 `"v0.3"`。

#### 6. `./android/app/src/main/kotlin/io/piiredactor/mobile/OrtInferenceManager.kt` (Modify)

*   **Type / Scope**: Android ONNX 模型解压与推理管理器（Phase 1）
*   **Proposed Changes**: 将 `ensureModelsExtracted()` 中 `context.assets.open(...)` 的读取路径从 `flutter_assets/assets/models/manifest.json` 及 `flutter_assets/assets/models/$name` 更新为 `models/manifest.json` 及 `models/$name`。

#### 7. `./pigeons/native_bridge.dart` (Modify)

*   **Type / Scope**: Pigeon 跨端强类型接口定义（Phase 2 — 必须在宿主实现前先执行）
*   **Proposed Changes**:
    *   在 `@ConfigurePigeon` 新增 `swiftOut: 'ios/Runner/Bridge/NativeBridge.g.swift'`；
    *   新增 `enum MediaPickKind { any, photos, documents }`、`ProvisioningStatusDto`、`VisionTextTokenDto`（无 `polygonPoints`）与 `VisionFrameResultDto`；为 `CacheStatsDto` 新增 `int inboxRemainingCount`；
    *   将 `NativeHostApi` 拆分为 `CoreHostApi`（保留单一 `pickMediaSources(bool allowMultiple, MediaPickKind kind)` 与 `capturePaperDocumentInMemory()`，将 `consumePendingShareHandles` 更名为 `consumePendingIntakeHandles()`，新增 `sealVaultBackup`、`openVaultBackup`、`pickAndReadVaultBackupEnvelope() -> String?`、`getProvisioningStatus() -> ProvisioningStatusDto?`）；
    *   拆出 Android 专属 `OnnxInferenceHostApi`（4 个 ONNX/条码方法）与 iOS 专属 `VisionInferenceHostApi`（`detectFrameWithVision(int frameHandle, bool forceFast)`）；
    *   新增 `@FlutterApi() NativeIntakeFlutterApi`：`onIncomingIntakeHandles(List<int> sourceHandles)` 与 `onIntakeError(String errorCode)`。

#### 8. `./lib/bridge/native_bridge.g.dart`, `./android/app/src/main/kotlin/io/piiredactor/mobile/NativeBridge.g.kt`, `./ios/Runner/Bridge/NativeBridge.g.swift` (Modify / Create — Generated)

*   **Type / Scope**: Pigeon 自动生成三端强类型通道代码（Phase 2）
*   **Proposed Changes**: 运行 `dart run pigeon --input pigeons/native_bridge.dart` 生成 Dart、Kotlin 与 Swift 绑定文件。

#### 9. `./lib/core/types.dart` (Modify)

*   **Type / Scope**: 核心领域模型与错误码枚举（Phase 2）
*   **Proposed Changes**: 新增 6 项 `ErrorCode`（`errICloudNotDownloaded`、`errClipboardEmptyOrDenied`、`errPhotoSaveDenied`、`errVisionInferenceFailed`、`errVaultBackupAuthFailed`、`errUnknownNative`）及零明文中文提示；将 `ErrorCode.fromNativeCode` 未知码默认返回值改为 `errUnknownNative`；在 `RedactionException` 新增可选 `final int? nativeOsStatus;`（`const RedactionException(this.errorCode, {this.nativeOsStatus})`）。

#### 10. `./lib/bridge/native_bridge.dart` (Modify)

*   **Type / Scope**: Dart 共享宿主桥接抽象与测试替身（Phase 2）
*   **Proposed Changes**: 从 `NativeHostBridge`、`PigeonNativeHostBridge` 与 `FakeNativeHostBridge` 移除 4 个 ONNX 张量方法（使 `PigeonNativeHostBridge` 仅持有 `CoreHostApi`，零 `OnnxInferenceHostApi` 依赖）；更新 `pickMediaSources({bool allowMultiple = true, MediaPickKind kind = MediaPickKind.any})`；将 `consumePendingShareHandles` 同步替换为 `consumePendingIntakeHandles()`；新增 `sealVaultBackup`、`openVaultBackup`、`pickAndReadVaultBackupEnvelope`、`getProvisioningStatus` 及 `CacheStats.inboxRemainingCount`；`_guard` 在捕获 `PlatformException` 时解析 `e.details` 中的整数 `OSStatus` 传入 `RedactionException(code, nativeOsStatus: osStatus)`。

#### 11. `./lib/core/inference_backend.dart` (Create)

*   **Type / Scope**: 跨端推理后端策略层（Phase 2）
*   **Proposed Changes**: 定义 `FrameInferenceResult`（`tokens`、`faceBoxes`、`barcodeBoxes`、`usedFastFallback`、`elapsedMs`）与 `abstract class FrameInferenceBackend`（`Future<FrameInferenceResult> inferFrame(FrameInfoDto frame)`、`void resetSession()`）；实现：
    *   `const NoopFrameInferenceBackend()`（纯核心零依赖默认回退，返回空列表）；
    *   `OnnxFrameInferenceBackend({required OnnxInferenceHostApi api, required Future<String> Function() resolveModelsDir})`（内聚懒加载 `CtcDecoder`、`DbNetPostProcessor`、`YunetPostProcessor` 与条码扫描）；
    *   `VisionFrameInferenceBackend({required VisionInferenceHostApi api})`（维护会话级 `bool _forceFast = false`，单帧收到 `usedFastFallback == true` 后本会话后续帧传 `forceFast: true`，`resetSession()` 归零；校验 `charBoxesFlat.length == 4 * token.text.length` 解包为 `OcrTextToken` / `CharSpanPx`）；
    *   `FakeFrameInferenceBackend`（供离线单测构造确定性响应与延迟门控）。

#### 12. `./lib/core/pipeline_isolate.dart` (Modify)

*   **Type / Scope**: 核心检测管线编排器（Phase 2）
*   **Proposed Changes**: 将 `DetectionPipeline` 改为接收可选 `FrameInferenceBackend? inferenceBackend`（未传入时默认使用 `const NoopFrameInferenceBackend()`，移除原 `dbNet`、`yunet` 构造参数及未用 import 与 `_loadCtcDecoder()`）；保持 `extractFrameProxyRgb` 由 `DetectionPipeline` 经 `NativeHostBridge` 调用；为 `PageAnalysisOutput` 新增 `tileCount`、`fastFallbackCount` 与 `inferenceMs` 并在单图与长图切片循环中累加；`analyzePage` 调用 `applyRules` 时保持 `imageWidth: frame.width.toDouble()` 并透传可选 `sourcePixelWidth: header.width`。

#### 13. `./lib/core/session_controller.dart` (Modify)

*   **Type / Scope**: 会话状态机、重算与纯内存诊断聚合器（Phase 2）
*   **Proposed Changes**: 构造函数新增可选 `FrameInferenceBackend? inferenceBackend` 透传给 `DetectionPipeline`，在 `startSessionFromHandles` / `disposeSession` 调用 `inferenceBackend?.resetSession()`；在 `_recomputeActivePageRules()` 补传 `sourcePixelWidth: doc.header!.width`；将页面检测未知异常 `catch (_)` 回退由 `errMediaCorrupt` 改为 `errUnknownNative`；维护纯内存零明文 `SessionDiagnosticSnapshot`（汇总 `inferenceMs`、`tileCount`、`fastFallbackCount`、遮罩分类计数、`inboxRemainingCount`、最后 `ErrorCode` 与 `nativeOsStatus`）。

#### 14. `./android/app/src/main/kotlin/io/piiredactor/mobile/VaultKeystoreBridge.kt` (Modify)

*   **Type / Scope**: Android 硬件密钥库与跨端 `.piivault` v1 密码学实现（Phase 2）
*   **Proposed Changes**: 新增 `sealVaultBackup(plainJson: String, passphrase: String): String` 与 `openVaultBackup(envelopeJson: String, passphrase: String): String`：口令纯 UTF-8 编码；将 `.piivault` 信封编解码与密码学逻辑抽离为纯 JDK/Kotlin 辅助对象（使用 `java.util.Base64`，不依赖 `android.util.*` 以支持无 Robolectric 纯 JVM 单测）；严格按 §5 精确 JSON Schema（`format`、`schema_version`、`kdf`、`iterations`、`salt_b64`、`iv_b64`、`ciphertext_b64`）读写，KDF 前校验全部字段取值与字节长度（`salt == 16 B`、`iv == 12 B`、`ciphertext >= 16 B`、`iterations == 600000`）；使用 `PBKDF2WithHmacSHA256`（`600000` 次、`256-bit` 密钥）与 `AES/GCM/NoPadding`（`128-bit` Tag、`AAD = "piivault:v1"`），异常统一抛 `FlutterError("ERR_VAULT_BACKUP_AUTH_FAILED", ...)`。

#### 15. `./android/app/src/test/kotlin/io/piiredactor/mobile/VaultKeystoreBridgeTest.kt` (Create)

*   **Type / Scope**: Android JVM `.piivault` v1 跨端向量单元测试（Phase 2）
*   **Proposed Changes**: 在纯 JVM 单测环境下零 mock 校验 `.piivault` 编解码器对与 iOS 共享的固定 `.piivault` v1 已知答案向量（KAT）解密一致、自加密往返通过，以及错误口令、篡改 `ciphertext_b64`/Tag/AAD 与非法 `iterations`（如 `1000` 或 `10000000`）均抛 `ERR_VAULT_BACKUP_AUTH_FAILED`。

#### 16. `./android/app/src/main/kotlin/io/piiredactor/mobile/MainActivity.kt` & `./android/app/src/main/kotlin/io/piiredactor/mobile/NativeBridgePlugin.kt` (Modify)

*   **Type / Scope**: Android 宿主通道注册、导出路由与插件适配（Phase 2）
*   **Proposed Changes**:
    *   `MainActivity.configureFlutterEngine` 改为注册 `CoreHostApi.setUp`、`OnnxInferenceHostApi.setUp` 与 `NativeIntakeFlutterApi(messenger)`，移除 `EventChannel("io.piiredactor.mobile/share_events")` 与 `StreamHandler`；
    *   在 `NativeBridgePlugin` 新增 `isFlutterIntakeReady` 布尔门控（首次 `consumePendingIntakeHandles()` 置 `true`，此前冷启动到达句柄入队 `pendingShareHandles` 不丢失），热启动改调 `intakeFlutterApi.onIncomingIntakeHandles(handles) {}`；
    *   修改 `saveToPublicStorage`：将所有非 `image/*` MIME 类型（含 `application/pdf` 与 `application/octet-stream`）路由至 `MediaStore.Files.getContentUri("external")` 与 `${Environment.DIRECTORY_DOCUMENTS}/PII-Redactor`；
    *   在后台 `runBg` 执行器上实现 `sealVaultBackup`、`openVaultBackup`、`pickAndReadVaultBackupEnvelope`（SAF 读取，`> 2 MB` 抛 `ERR_FILE_TOO_LARGE`，取消返 `null`）、`pickMediaSources(allowMultiple, kind)`、`getProvisioningStatus()`（返 `null`）与 `CacheStatsDto(..., inboxRemainingCount = 0)`；
    *   将 `runBg`（`NativeBridgePlugin.kt:68`）未知异常回退码从 `"ERR_MEDIA_CORRUPT"` 改为 `"ERR_UNKNOWN_NATIVE"`。

#### 17. `./lib/main.dart` (Modify)

*   **Type / Scope**: 应用根入口、后端装配与事件协调器（Phase 2 迁移通道；Phase 5 补充 iOS UI 接线）
*   **Proposed Changes**:
    *   **Phase 2**：移除 `_shareChannel`（`EventChannel`），注册 `NativeIntakeFlutterApi`（处理 `onIncomingIntakeHandles` 与 `onIntakeError` 弹窗提示；热启动收到新句柄时若当前处于未导出的活跃编辑会话，弹窗供用户选择「追加到当前会话」或「放弃未保存编辑并新建会话」），冷启动改调 `consumePendingIntakeHandles()`；按平台显式装配 `VisionFrameInferenceBackend` 或 `OnnxFrameInferenceBackend` 注入 `RedactionSessionController`；未知异常回退统一改为 `ErrorCode.errUnknownNative`；
    *   **Phase 5**：在 iOS 启动及 `onResume` 刷新 `getProvisioningStatus()`；向 `HomeScreen`、`RedactionPreviewScreen`、`SettingsScreen` 与 `VaultScreen` 接线双选择器回调、诊断控制器、`ProvisioningStatusDto` 与 `.piivault` 分享/保存回调。

#### 18. `./lib/core/policy_constants.dart` (Modify)

*   **Type / Scope**: 全局策略常量与封口英文词表（Phase 3）
*   **Proposed Changes**: 在 `commonPhoneScreenWidths` 新增 `1206` 并顺手清理 `stopHeaders` 中重复的 `'日期'` 条目；新增 `vaultBackupMinPassphraseLen = 8`、`vaultBackupMaxBytes = 2 * 1024 * 1024`、`provisioningWarnDaysThreshold = 2`；新增 4 组完整封口英文词表（全小写）：
    *   `englishStrongAnchors`（17 项）：`['full name', 'legal name', 'patient name', 'phone number', 'mobile number', 'passport no', 'passport number', 'id number', 'ssn', 'social security number', 'tax id', 'date of birth', 'dob', 'account number', 'iban', 'routing number', 'email address']`；
    *   `englishWideAnchors`（6 项）：`['home address', 'mailing address', 'billing address', 'shipping address', 'street address', 'residential address']`；
    *   `englishAnchorBlocklist`（34 项）：`['username', 'user name', 'screen name', 'display name', 'file name', 'filename', 'host name', 'hostname', 'domain name', 'app name', 'device name', 'model name', 'company name', 'product name', 'ip address', 'mac address', 'web address', 'url address', 'contract address', 'wallet address', 'order id', 'transaction id', 'apple id', 'bundle id', 'message id', 'session id', 'request id', 'tracking number', 'order number', 'version number', 'serial number', 'build number', 'port number', 'page number']`；
    *   `englishStopHeaders`（24 项）：`['gender', 'sex', 'age', 'date', 'time', 'status', 'amount', 'total', 'subtotal', 'currency', 'type', 'category', 'quantity', 'qty', 'price', 'balance', 'country', 'state', 'city', 'zip', 'postal code', 'notes', 'remark', 'description']`。

#### 19. `./lib/core/detectors/regex_detector.dart` (Modify)

*   **Type / Scope**: 强格式正则检测器（Phase 3）
*   **Proposed Changes**: 新增 `_e164PhoneRe` 与 `_e164PhoneValidator` 且仅在原文扫描方法 `_scanRaw` 中调用（禁止放入 `_scanCompact`）：匹配两类合法形式——① 带分隔符 `[\s\-\.\(\)]`（排除 `,` 与 `/`）的 `+` + `1–3` 位国家码国际号码（总数字 `8–15` 位）；② 无分隔符标准 E.164（`\+[1-9]\d{9,14}`，总数字 `10–15` 位）。左边界仅拒绝前导数字或 `+`（兼容 `Tel+1 415-555-0199` 等 OCR 粘连），右边界保持 `_isNonAlnumBoundary`；`_e164PhoneValidator` 显式拒绝含 `YYYY-MM-DD` 日期子串（`\b(19|20)\d{2}-\d{1,2}-\d{1,2}\b`）或纯多点版本号（`^\+\d+\.\d+\.\d+$`）的匹配。

#### 20. `./lib/core/detectors/form_anchor_detector.dart` (Modify)

*   **Type / Scope**: 轴对齐表单锚点检测器（Phase 3）
*   **Proposed Changes**: 在锚点匹配逻辑中新增英文分支：按 `_firstColonIndex` 切出 `head` 后转小写、压缩连续空白并剥离可选前导序号/`*`，先过滤 `englishAnchorBlocklist`，再对 `englishStrongAnchors` 与 `englishWideAnchors` 执行独立整词组全匹配（禁用 `endsWith` 后缀匹配，命中 `englishWideAnchors` 置 `isWide = true` 支持多段地址连续合并）；在 `_isStopHeader` 同样切掉冒号后对 `englishStopHeaders` 执行大小写不敏感整词/词组全匹配（禁用 `startsWith`，防止误截断 `Agency`、`Sexton` 或 `Salt Lake City` 等字段值）。

#### 21. `./lib/core/detectors/chat_layout_detector.dart` (Modify)

*   **Type / Scope**: 聊天布局检测器（Phase 3）
*   **Proposed Changes**: 在 `analyze()` 新增可选参数 `int? sourcePixelWidth` 专用于 `_matchesPhoneWidth(sourcePixelWidth ?? imageWidth.round())`；在顶栏首条时间戳高度截断分支中增加水平中心约束 `tsCx >= 0.25 * w && tsCx <= 0.75 * w` 过滤左上角灵动岛状态栏时间；将 `_atMentionRe` 上限扩至 32 位，排除邮箱内部 `@` 并剥离尾部常见中英文句末标点（`,.;:!?)]}，。；：！？】）`），避免标点污染「加入白名单」词条。

#### 22. `./lib/core/vault/vault_repository.dart` (Modify)

*   **Type / Scope**: 硬件加密词库与跨端 `.piivault` v1 备份/恢复仓储（Phase 3）
*   **Proposed Changes**:
    *   新增 `enum VaultImportMode { merge, replace }`、`exportBackupFile(String passphrase) -> Future<String>` 与 `importBackupFromPicker(String passphrase, {required VaultImportMode mode}) -> Future<VaultData?>`；
    *   校验口令长度 `>= 8`（纯 UTF-8）；导出时序列化 `VaultData` 调 `_bridge.sealVaultBackup` 写入子目录 `cacheDir/exports/vault_<epochMs>/vault_backup_YYYYMMDD_HHMMSS.piivault`（匹配 Android/iOS 缓存清扫），返回路径供调用方以 `mimeType = "application/octet-stream"` 传给 `shareExportFiles` / `saveToPublicStorage`；
    *   导入时调 `_bridge.pickAndReadVaultBackupEnvelope()`（返回 `null` 即用户取消），再调 `_bridge.openVaultBackup` 解密校验 `schema_version == 1`；`replace` 直接覆盖保存，`merge` 按 `customWordMinLen = 2` / `allowlistMinLen = 1`（去首尾空白、保留大小写）求并集去重且冲突时白名单优先；任何校验异常均 Fail-Closed 抛 `ERR_VAULT_BACKUP_AUTH_FAILED` 且不改写现有本地词库。

#### 23. `./test/pipeline_and_risks_test.dart` & `./test/v034_fixes_test.dart` (Modify)

*   **Type / Scope**: 受桥接与后端解耦影响的 2 个精确既有单测文件（Phase 3；其余 6 个既有 `test/*.dart` 文件保持零改动通过）
*   **Proposed Changes**: 将 `test/pipeline_and_risks_test.dart` 中的 `_RichFakeBridge` 推理存根迁移至 `FakeOnnxInferenceHostApi` + `OnnxFrameInferenceBackend` 注入 `DetectionPipeline`（同步覆盖 `ErrorCode.fromNativeCode` 未知码返回 `errUnknownNative`）；将 `test/v034_fixes_test.dart` 中的 `_DelayedDetBridge` 迁移为延迟 `FakeFrameInferenceBackend` 注入 `RedactionSessionController`。

#### 24. `./test/core/overseas_detectors_and_bugfixes_test.dart` (Create)

*   **Type / Scope**: Tier A 外网规则补丁与双 Bug 回归测试（Phase 3）
*   **Proposed Changes**: 覆盖 `1320×2868` 降采样至 `1031×2240` 传 `sourcePixelWidth: 1320`（含 `switchMode` / `addMaskTextToAllowlist` 重算路径及 `1206` 屏宽）且坐标不偏移、左上角 `9:41` 不截断顶栏、带分隔符与无分隔符 E.164 命中且拒绝 `+12,345,678` / `+1 2026-12-17` / `+1.2.3`、英文强/宽锚点（多段地址不断裂）与 34 项黑名单 / 24 项停止头（验证 `Agency`/`Sexton` 不误截断），以及聊天模式 32 位 `@handle` 与邮箱排除。

#### 25. `./test/core/vision_backend_and_vault_backup_test.dart` (Create)

*   **Type / Scope**: Tier A Vision 后端解包、会话熔断与 `VaultRepository` `.piivault` 单测（Phase 3）
*   **Proposed Changes**: 覆盖 `VisionFrameInferenceBackend` 按 `4 * text.length` 解包 Emoji 前缀 UTF-16 `CharSpanPx`、单帧 `usedFastFallback == true` 后本会话后续帧传 `forceFast: true` 及 `resetSession()` 复位、新增 6 类 `ErrorCode.fromNativeCode` 与 `RedactionException.nativeOsStatus`，以及 `VaultRepository` `.piivault` 导出子目录路径/取消导入/`merge`（白名单优先）/`replace`/短口令与损坏密文 Fail-Closed 断言。

#### 26. `./ios/project.yml` (Create)

*   **Type / Scope**: `xcodegen` 声明式 iOS 工程规格（Phase 4）
*   **Proposed Changes**: 定义单应用 Target `Runner`（`type: application`）与单测 Target `RunnerTests`（`type: bundle.unit-test`，`dependencies: [{target: Runner}]`）；配置 `IPHONEOS_DEPLOYMENT_TARGET: "18.0"`、`ARCHS[sdk=iphoneos*]: arm64`、`SWIFT_VERSION: "5.0"`、`SWIFT_OBJC_BRIDGING_HEADER: Runner/Runner-Bridging-Header.h`、零 CocoaPods；显式声明 Flutter 前置 `xcode_backend.sh build` 与后置 `xcode_backend.sh embed_and_thin` Run Script Build Phases；仅链接苹果系统框架（`Vision`、`CoreGraphics`、`ImageIO`、`Photos`、`PhotosUI`、`UniformTypeIdentifiers`、`LocalAuthentication`、`Security`、`CryptoKit`，不链接 `PDFKit`）。

#### 27. `./ios/Flutter/AppFrameworkInfo.plist`, `./ios/Flutter/Debug.xcconfig` & `./ios/Flutter/Release.xcconfig` (Create)

*   **Type / Scope**: Flutter iOS 框架清单与构建配置（Phase 4）
*   **Proposed Changes**: 创建 `AppFrameworkInfo.plist`（`MinimumOSVersion = 18.0`）；在 `Debug.xcconfig` / `Release.xcconfig` 中使用可选包含 `#include? "Generated.xcconfig"`（避免预生成前静态解析报错），锁定 `ENABLE_BITCODE = NO`、`IPHONEOS_DEPLOYMENT_TARGET = 18.0` 及 Release `DEBUG_INFORMATION_FORMAT = dwarf-with-dsym`。

#### 28. `./ios/Runner/Runner-Bridging-Header.h` & `./ios/Runner/Info.plist` (Create)

*   **Type / Scope**: Objective-C 桥接头文件与 iOS 应用清单（Phase 4）
*   **Proposed Changes**: `Runner-Bridging-Header.h` 导入 `#import "GeneratedPluginRegistrant.h"`；`Info.plist` 声明 `UIApplicationSceneManifest`（绑定 `SceneDelegate`）、`CFBundleDocumentTypes`（`public.image`、`com.adobe.pdf`，`LSHandlerRank = Alternate`）、`UTExportedTypeDeclarations`（为 `.piivault` 扩展名声明导出类型并继承 `public.json` / `public.data`）、`CFBundleURLTypes`（`piiredactor`）、`LSSupportsOpeningDocumentsInPlace = false`、`UIFileSharingEnabled = false` 与 `NSPhotoLibraryAddUsageDescription`，禁止声明相机、麦克风、定位、相册读权限及 `NSAllowsArbitraryLoads == true`。

#### 29. `./ios/Runner/Assets.xcassets/` & `./ios/Runner/Base.lproj/LaunchScreen.storyboard` (Create)

*   **Type / Scope**: iOS 应用图标与启动屏资源（Phase 4）
*   **Proposed Changes**: 由 `assets/icon/app_icon.png` 生成 `AppIcon.appiconset`，并创建 Warm Mineral `#F6F4EF` 背景 `LaunchScreen.storyboard`。

#### 30. `./ios/Runner/AppDelegate.swift` (Create)

*   **Type / Scope**: iOS 隐式 Flutter 引擎宿主入口（Phase 4）
*   **Proposed Changes**: `@main class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate`，在 `didInitializeImplicitFlutterEngine(_ engineBridge:)` 内注册 `GeneratedPluginRegistrant`、`CoreHostApiSetup`、`VisionInferenceHostApiSetup`、`NativeIntakeFlutterApi` 与 `IosPasteControlFactory`；冷启动对 `Documents`、`Library/Application Support`、`Library/Caches` 与 `tmp` 设置 `isExcludedFromBackup = true`。

#### 31. `./ios/Runner/SceneDelegate.swift` (Create)

*   **Type / Scope**: `iOS 27` `UISceneDelegate` 生命周期宿主（Phase 4）
*   **Proposed Changes**: 继承 `FlutterSceneDelegate`：在 `willConnectTo` 与 `openURLContexts` 接管传入文件 URL（立即交 `IosSourceRegistry` 无条件 `unlink`）与 `piiredactor://paste`（受 `isFlutterIntakeReady` 门控：就绪时仅在主线程且 `UIApplication.shared.applicationState == .active` 后直读剪贴板推送句柄或 `onIntakeError`，未就绪时置位 `hasPendingClipboardPaste = true` 待 `consumePendingIntakeHandles()` 拉取，禁止在 `willConnectTo` 后台态提前读剪贴板）；在 `sceneWillResignActive`（当 `!isSystemAuthDialogInFlight`）覆盖 `windowLevel = .statusBar + 1` 遮罩窗、`sceneDidBecomeActive` 移除；提供活跃 `UIWindowScene` 顶层控制器与 `popoverPresentationController` 锚点。

#### 32. `./ios/Runner/Bridge/IosCoreBridgePlugin.swift` (Create)

*   **Type / Scope**: iOS Pigeon 调度器与系统交互桥（Phase 4）
*   **Proposed Changes**:
    *   维护串行 `mediaQueue`（`"io.piiredactor.mobile.media"`, `.userInitiated`）；Vision 异步推理通过 `Task.detached(priority: .userInitiated)` 派发（PBKDF2 派生派发至 `DispatchQueue.global(qos: .userInitiated)`）；
    *   `getRuntimePaths()` 返回 `modelsDir: ""`、`dataDir: ApplicationSupport/pii_redactor`、`cacheDir: Caches/pii_redactor`；`capturePaperDocumentInMemory()` 直接返回 `nil`；
    *   `consumePendingIntakeHandles()` 置位 `isFlutterIntakeReady = true` 并排空挂起句柄及冷启动剪贴板请求（确保在主线程 `.active` 状态读取剪贴板，失败经 `onIntakeError` 上报而不丢弃有效文件句柄）；
    *   编排 `PHPicker`（`.photos`）、`UIDocumentPicker`（`.documents` / `.any`，`asCopy = false`）、`UIActivityViewController`（**不在 `completionWithItemsHandler` 内删文件**，统一交由 5 分钟 `sweepExpiredCache` 清理）、`UIPasteboard`（`localOnly = true` + `300 s` 过期）、`saveToPublicStorage` 按 MIME 分流（`image/*` 走 `PHPhotoLibrary` `.addOnly` 并切换 `isSystemAuthDialogInFlight`；`application/pdf` 与 `application/octet-stream` 弹 `UIDocumentPickerViewController(forExporting: [url], asCopy: true)` 存储到「文件」App）；
    *   `pickAndReadVaultBackupEnvelope()` 使用 `[.item]` 兜底防止 `.piivault` 变灰，成对管理 SecurityScope，拦截 `.notDownloaded` 离线 iCloud 抛 `ERR_ICLOUD_NOT_DOWNLOADED`，超 `2 MB` 抛 `ERR_FILE_TOO_LARGE`，取消返 `nil`；
    *   `sweepExpiredCache` 返回 `CacheStatsDto` 实时填入 `inboxRemainingCount`；Keychain/系统错误码写入 `FlutterError.details`。

#### 33. `./ios/Runner/Media/IosSourceRegistry.swift` (Create)

*   **Type / Scope**: iOS 源句柄、锁屏安全匿名映射与输入配额管理器（Phase 4）
*   **Proposed Changes**:
    *   以 `OSAllocatedUnfairLock` 保护跨上下文访问的源句柄表与帧句柄表；
    *   `Documents/Inbox/` 传入文件一律先打开只读 `FileHandle` 并**无条件立即 `unlink`**，再做 `0` 字节（`ERR_MEDIA_CORRUPT`）与 `> 50 MB`（`ERR_FILE_TOO_LARGE`）校验；
    *   `UIDocumentPicker` 成对管理 SecurityScope、离线 iCloud 抛 `ERR_ICLOUD_NOT_DOWNLOADED` 并经 `NSFileCoordinator` 读取；`≤ 25 MB` 媒体存有界 `Data`，`25–50 MB` 媒体写入 `FileProtectionType.completeUnlessOpen` 临时文件并同时持有只读 `FileHandle` 与 `Data(contentsOf: fileURL, options: .alwaysMapped)` 后立即 `unlink`；
    *   强制校验五项输入门禁：`50 MB`（`ERR_FILE_TOO_LARGE`）、`64 MP` / `32000 px`（`ERR_IMAGE_TOO_LARGE`）、`30 页`（`ERR_PDF_PAGE_LIMIT`）、动图（`ERR_ANIMATED_UNSUPPORTED`）与 `0` 字节/损坏（`ERR_MEDIA_CORRUPT`）；
    *   为满足 `cropTop >= 0 || height > 4096` 的长图按需懒托管单一 `completeUnlessOpen` 匿名 `unlink` 光栅文件（持 `FileHandle` + `.alwaysMapped` `Data`），多文件批量会话采用**单活/LRU 光栅缓存**（仅保活当前活跃源的大光栅），`disposeSourceHandle` 释放；`sweepExpiredCache` 按 5 分钟宽限期清扫 `Caches/exports/` 与残留 `Documents/Inbox/`/`tmp/`。

#### 34. `./ios/Runner/Media/ImageIoCodecAndBurnIn.swift` (Create)

*   **Type / Scope**: iOS `ImageIO` / `CoreGraphics` 同步解码与像素压平器（Phase 4）
*   **Proposed Changes**: 所有同步解码与渲染外层包裹 `autoreleasepool {}`：基于 `CGImageSourceCreateWithDataProvider` 探测头部与相机 EXIF；常规单图、预览与 `cropTop == -1 && maxLongEdge <= 2240` 的缩略请求（含长图切片结束后的 `1600 px` `longProxy` 提取）一律走 `CGImageSourceCreateThumbnailAtIndex`（`kCGImageSourceCreateThumbnailWithTransform: true`）；满足 `cropTop >= 0 || height > 4096` 的长图在首次切片前单次解码后，以 `2048 px` 高度逐带 `CGImage.cropping(to:)` 绘制至可复用小 `CGBitmapContext` 并流式写入 `IosSourceRegistry` 的单一匿名光栅映射文件后立即释放整图 `CGImage`（严禁整图 `CGBitmapContext`），后续推理切片、预览瓦片与 `renderBurnedTileRgb` 均按行字节偏移零拷贝切片；常规图（`height <= 4096`）`commitImageBurnIn` 输出零元数据 PNG/JPEG。

#### 35. `./ios/Runner/Media/PdfPageRenderer.swift` (Create)

*   **Type / Scope**: iOS `CGPDFDocument` 统一 `.cropBox` 渲染与压平模块（Phase 4）
*   **Proposed Changes**: 基于 `CGPDFDocument(provider)` 探测 `isEncrypted || !isUnlocked` 立即抛 `ERR_PDF_ENCRYPTED`；抽出唯一共享同步函数 `drawCropBox(cgPdfPage, in: context, targetSize:)`（包裹 `autoreleasepool {}`，先铺 `#FFFFFF` 白底再应用 `cgPdfPage.getDrawingTransform(.cropBox, rect: targetRect, rotate: 0, preserveAspectRatio: true)`），按 `targetPx = round(visualPt * maxDpi / 72.0)`（受 `pdfMaxPageSide = 4096` 与 `pdfMaxPagePixels = 12_000_000` 钳制）供推理、预览与 `renderPdfPageJpegWithMasks` 共用，对 `90°/270°` 旋转页返回旋正后的视觉 `pageWidthPt` / `pageHeightPt`。

#### 36. `./ios/Runner/Inference/VisionInferenceService.swift` (Create)

*   **Type / Scope**: iOS 0 MB 原生 `Apple Vision` 推理服务（Phase 4）
*   **Proposed Changes**:
    *   直接调用 `iOS 18.0+` `Vision.RecognizeTextRequest`（`["zh-Hans", "en-US"]`、`automaticallyDetectsLanguage = true`、`usesLanguageCorrection = false`；不维护 `iOS 17` 回落分支；若 Phase 0 探针 1 发现协作线程池受阻则回退隔离 GCD `visionQueue` + `VNImageRequestHandler`）；
    *   在 `OSAllocatedUnfairLock` 下取出强引用 `CGImage` 后立即解锁；若入参 `forceFast == true` 或进程级原子计数 `inFlightHungAccurateCount >= 2` 则直走 `.fast`；
    *   `.accurate` 与 `.fast` 均经 `Task.detached(priority: .userInitiated)` + 非结构化 `withCheckedThrowingContinuation` + `OSAllocatedUnfairLock` 单次恢复守卫 + `10.0 s` `DispatchSourceTimer` 竞速（整帧含人脸与条码设 `25.0 s` 硬上限）；`.accurate` 超时逃逸时 `inFlightHungAccurateCount += 1`（若滞留调用后续退出则 `-1`）；正常空数组 `[]` 直接作为合法 0 文本返回，仅超时或抛错才降级 `.fast` 重试，二次失败抛 `ERR_VISION_INFERENCE_FAILED`；
    *   顺序执行人脸（顶 `+15%`、其余 `+5%` 外扩）与条码检测；用 `toImageCoordinates(..., origin: .upperLeft)` 翻转坐标，基于 `candidate.boundingBox(for:) -> NormalizedRect?` 按 `s[chRange].utf16.count` 均分与线性插值生成 `4 * s.utf16.count` 长度的 `charBoxesFlat`。

#### 37. `./ios/Runner/Security/VaultKeychainBridge.swift` & `./ios/Runner/Security/ProvisioningProfileInspector.swift` (Create)

*   **Type / Scope**: iOS Keychain、`.piivault` v1 原语与自签描述文件解析（Phase 4）
*   **Proposed Changes**: 实现无 `kSecAttrAccessGroup` 的 `WhenUnlockedThisDeviceOnly` Keychain KEK 存取与 `CryptoKit.AES.GCM` 本地 `vault.enc` 读写（异常抛 `ERR_VAULT_DECRYPT_FAILED` 并在 `details` 附 `OSStatus`）；按 §5 精确 JSON Schema 实现 `.piivault` v1 `CommonCrypto.CCKeyDerivationPBKDF`（`256-bit` 密钥、`600000` 次迭代，KDF 前强校验全部字段与长度）+ `CryptoKit.AES.GCM`（显式拼接 `sealedBox.ciphertext + sealedBox.tag`，解码切分末 16 字节，禁用 `.combined`）；封装 `LAContext` 解锁（切换 `isSystemAuthDialogInFlight`）；`ProvisioningProfileInspector` 定位 `<plist` 与 `</plist>` 字节段解析 XML plist，按「有效期 `≤ 8 天` 且不含 `ProvisionsAllDevices == true`」计算 `isFreePersonalProfile`（文件缺失或解析失败静默返回 `nil`）。

#### 38. `./ios/Runner/UI/IosPasteControlFactory.swift` (Create)

*   **Type / Scope**: iOS 原生 `UIPasteControl` PlatformView 工厂（Phase 4）
*   **Proposed Changes**: 注册 `io.piiredactor.mobile/paste_control` 视图工厂，托管无裁剪、无缩放、无阴影、无遮罩的 `UIPasteControl(configuration:)`，在 `paste(itemProviders:)` 回调内按 `≤ 25 MB` 内存 / `25–50 MB` `completeUnlessOpen` 映射规则注入 `IosSourceRegistry`，成功推送 `onIncomingIntakeHandles([handle])`，空剪贴板/非图/超限推送 `onIntakeError(errorCode)`。

#### 39. `./ios/RunnerTests/VisionGeometryAndUtf16Tests.swift` (Create)

*   **Type / Scope**: macOS CI 无头 Swift 几何、旋转 PDF 与 UTF-16 单测（Phase 4）
*   **Proposed Changes**: 动态合成四角象限文本图、EXIF-6 顺时针 `90°` 旋转图、`90°/270°` 旋转且非零原点 `CropBox` PDF、超长图单一光栅映射切片及含国旗/ZWJ Emoji 前缀的哨兵号码行（如 `SENTINEL_PII_13800138000`），定量断言：Vision 左上角框落入预期象限、`charBoxesFlat.count == 4 * text.utf16.count`、压平后目标文本像素区 `#000000` 覆盖率 `100%`（容差 `±2 px`）且重建 PDF 零文本流。

#### 40. `./ios/RunnerTests/InboxZeroResidueAndVaultCryptoTests.swift` (Create)

*   **Type / Scope**: macOS CI 无头 Swift 零目录残留、描述文件与密码学向量单测（Phase 4）
*   **Proposed Changes**: 定量断言：`Documents/Inbox/` 传入的正常文件、0 字节文件与超 50 MB 文件经入口处理后均满足 `FileManager.fileExists == false`（`inboxRemainingCount == 0`），正常文件映射后可完整解码直至释放；沙箱目录 `isExcludedFromBackup == true`；使用合成 CMS + XML plist 字节流单测 `ProvisioningProfileInspector`（覆盖 7 天免费签、365 天付费签、`ProvisionsAllDevices == true` 企业签与截断损坏文件）；PBKDF2/AES-GCM 原语向量与跨 Android/iOS 共享的 `.piivault` v1 KAT 解密一致，篡改或错误 `iterations` 抛 `ERR_VAULT_BACKUP_AUTH_FAILED`。

#### 41. `./lib/ui/widgets/ios_paste_control_view.dart` (Create)

*   **Type / Scope**: iOS `UIPasteControl` 条件卸载封装组件（Phase 5）
*   **Proposed Changes**: 接收父级显式参数 `required bool isActive`，托管无裁剪、无阴影、无缩放动画的 `UiKitView(viewType: 'io.piiredactor.mobile/paste_control')`，当 `!isActive` 或 `ModalRoute.of(context)?.isCurrent != true` 时直接返回占位 `SizedBox.shrink()` 从 Widget 树卸载。

#### 42. `./lib/ui/home_screen.dart` (Modify)

*   **Type / Scope**: 首页导入界面（Phase 5）
*   **Proposed Changes**: 新增可选参数 `onPickPhotos`、`onPickDocuments`、`provisioningStatus`、`isPasteControlActive`（保持既有单测零破坏）；使用 `defaultTargetPlatform == TargetPlatform.iOS` 在 iOS 隐藏 `拍照直脱`（`btn_capture_paper`）、渲染「选取照片 / 选取文件 / PDF」双按钮、将条件卸载的 `IosPasteControlView` 固定于非滚动区域（且确保底部 `SnackBar` 不遮挡该区域）、显示 `零联网 · 零相机权限 · 零目录残留` 徽标及剩余 `≤ 2 天` 续签提醒条（`< 24 小时` 显示「不足 24 小时（今日到期）」；Android 保持单入口布局）。

#### 43. `./lib/ui/canvas/redaction_preview_screen.dart` (Modify)

*   **Type / Scope**: 二级确认防误删编辑画布页（Phase 5）
*   **Proposed Changes**: 新增可选参数 `Future<void> Function(MediaPickKind kind)? onAppendMediaWithKind`；页面根部包裹 `PopScope(canPop: false, onPopInvokedWithResult: ...)` 拦截左边缘右滑返回并路由至 `onClose`；在 `defaultTargetPlatform == TargetPlatform.iOS` 点击追加素材时弹出 BottomSheet 供选 `MediaPickKind.photos` 或 `MediaPickKind.documents`。

#### 44. `./lib/ui/settings/settings_screen.dart` (Modify)

*   **Type / Scope**: 设置、自签倒计时与零明文诊断页（Phase 5）
*   **Proposed Changes**: 新增可选参数 `RedactionSessionController? sessionController` 与 `ProvisioningStatusDto? provisioningStatus`；在 `defaultTargetPlatform == TargetPlatform.iOS` 下将「零权限验真」卡片中的 `相机权限` 值渲染为 `无（已移除）`；当 `provisioningStatus != null` 时展示 7 天签名倒计时（依据 `expirationEpochMs` 在 `< 24 小时` 时显示「不足 24 小时（今日到期）」）、SideStore 每日连 Wi-Fi 续签指引与 `piiredactor://paste` 2 步自建及系统粘贴授权说明；新增读取 `sessionController?.diagnosticSnapshot` 的可展开「离线运行诊断」面板。

#### 45. `./lib/ui/vault/vault_screen.dart` (Modify)

*   **Type / Scope**: 加密私有词库管理页（Phase 5）
*   **Proposed Changes**: 新增可选回调 `Future<void> Function(String path)? onShareBackup` 与 `Future<void> Function(String path)? onSaveBackup`；新增「导出加密备份（`.piivault`）」与「导入加密备份（`.piivault`）」按钮、禁联想/禁自动纠错口令弹窗（`≥ 8` 字符校验）、`合并（白名单优先） / 覆盖` 模式选择，对接 `VaultRepository.exportBackupFile` 与 `importBackupFromPicker`。

#### 46. `./test/ui/ios_intake_and_popscope_widget_test.dart` (Create)

*   **Type / Scope**: Tier A Flutter Widget 交互与防穿透单测（Phase 5）
*   **Proposed Changes**: 使用 `debugDefaultTargetPlatformOverride = TargetPlatform.iOS`（在 `addTearDown` 复位为 `null`）覆盖：`RedactionPreviewScreen` `PopScope(canPop: false)` 拦截系统返回、`HomeScreen` 在 iOS 隐藏 `拍照直脱` 并展示双选择器与 `零目录残留` 徽标且 `isPasteControlActive: false` 时完全卸载 `IosPasteControlView`、`SettingsScreen` 展示 `相机权限: 无（已移除）`、7 天倒计时预警及零明文诊断面板。

#### 47. `./scripts/verify_ipa_gates.py` (Create)

*   **Type / Scope**: iOS Release IPA 纯 Python 硬门禁脚本（Phase 5）
*   **Proposed Changes**: 对 `.ipa` 执行 6 项阻断校验：① 文件大小 `≤ 20,971,520` 字节；② ZIP 归档内零 `.onnx` 与 `ppocr_keys_v1.txt`；③ 仅解析 `Payload/Runner.app/Runner` 主二进制 Mach-O 头，支持 Thin `MH_MAGIC_64`（`0xFEEDFACF`）与大端 `FAT_MAGIC`（`0xCAFEBABE`）/ `FAT_CIGAM`（`0xBEBAFECA`），断言全部切片 `cputype == CPU_TYPE_ARM64 (0x0100000C)`；④ 使用标准库 `plistlib.loads()` 解析（兼容 Binary plist `bplist00`）`Info.plist`，强制存在 `UIApplicationSceneManifest`、`CFBundleDocumentTypes`、`UTExportedTypeDeclarations`（含 `.piivault`）、`LSSupportsOpeningDocumentsInPlace == false`、`UIFileSharingEnabled == false`，禁声明 `NSCameraUsageDescription`、`NSPhotoLibraryUsageDescription`、`NSMicrophoneUsageDescription`、`NSLocation*` 与 `NSAllowsArbitraryLoads == true`；⑤ `flutter_assets` 含 `LICENSE` 与 `THIRD_PARTY_LICENSES.txt`；⑥ `Payload/Runner.app/Frameworks/` 仅允许存在 `Flutter.framework` 与 `App.framework`（固化零第三方原生依赖）。

#### 48. `./.github/workflows/release-ios.yml` (Create)

*   **Type / Scope**: GitHub Actions 无 Mac 云端构建与门禁流水线（Phase 5）
*   **Proposed Changes**:
    *   默认 `runs-on: macos-15`（`workflow_dispatch` 支持 `runner_label: macos-15 | macos-26`）并配置 `paths` 过滤；锁定 `flutter-version: '3.50.3'`；从 GitHub Release 下载固定版本 `xcodegen 2.42.0` 的 `xcodegen.artifactbundle.zip` 并校验 SHA-256；
    *   按顺序执行：`flutter pub get` → `dart run pigeon --input pigeons/native_bridge.dart` → `xcodegen generate --spec ios/project.yml` → `dart format` / `flutter analyze` / `flutter test --coverage`（`lib/core/` `≥ 85%`）；
    *   执行 `flutter build ios --simulator --config-only` 生成 `ios/Flutter/Generated.xcconfig`，再用 `xcrun simctl list devices available -j` 动态选取可用 iPhone Simulator UDID 执行无头 `xcodebuild test`（日志经 `tee` 落盘后以 `grep -Fq "SENTINEL_PII_13800138000"` 断言零明文泄漏）；
    *   执行 `flutter build ios --release --no-codesign --tree-shake-icons`，再用 `mkdir -p build/ios/ipa/Payload && cp -R build/ios/iphoneos/Runner.app build/ios/ipa/Payload/ && (cd build/ios/ipa && ditto -c -k --sequesterRsrc Payload pii-redactor-ios-arm64-unsigned.ipa)` 打包 `.ipa`，并压缩 `Runner.app.dSYM` 为 `Runner.app.dSYM.zip` 与生成 `SHA256SUMS.txt`；
    *   执行 `python3 scripts/verify_ipa_gates.py build/ios/ipa/pii-redactor-ios-arm64-unsigned.ipa` 并上传构建产物。

#### 49. `./README.md` & `./AGENTS.md` (Modify)

*   **Type / Scope**: 仓库使用说明与工程红线规范（Phase 5）
*   **Proposed Changes**: 将 `AGENTS.md` 权威设计索引更新为 Android 基线（`pii-redactor-mobile.md`）+ iOS Phase 2a（`pii-redactor-mobile-ios.md`）双权威文档；补充 iOS Phase 2a 架构与 `verify_ipa_gates.py` 门禁命令、Windows + SideStore 首次配对（`RPPairing`）与每日连 Wi-Fi 快捷指令静默续签步骤、`piiredactor://paste` 2 步快捷指令自建及系统粘贴权限设置说明，以及 `.piivault` 跨端词库备份恢复指南。

---

### Verification Plan

*   **Compilation / Build（双端构建与打包硬门禁）**：
    *   Android 回归验证：
        ```text
        python3 scripts/fetch_models.py && flutter pub get && dart run pigeon --input pigeons/native_bridge.dart && (cd android && ./gradlew testDebugUnitTest) && flutter build apk --release --target-platform android-arm64 && python3 scripts/verify_apk_gates.py --profile v0.3 build/app/outputs/flutter-apk/app-release.apk
        ```
        退出码为 `0`（APK `≤ 65 MB`、`16 KB` 对齐、零网络权限、`allowBackup=false`、5 模型 SHA-256 与 Android `.piivault` KAT 单测全部通过）。
    *   iOS 云端构建（macOS CI）：
        ```text
        flutter pub get && dart run pigeon --input pigeons/native_bridge.dart && xcodegen generate --spec ios/project.yml && flutter build ios --simulator --config-only && xcodebuild test -project ios/Runner.xcodeproj -scheme Runner -destination "platform=iOS Simulator,id=$SIM_UDID" | tee xctest.log && ! grep -Fq "SENTINEL_PII_13800138000" xctest.log && flutter build ios --release --no-codesign --tree-shake-icons
        ```
        封装 `build/ios/ipa/pii-redactor-ios-arm64-unsigned.ipa` 与 `Runner.app.dSYM.zip`，执行 `python3 scripts/verify_ipa_gates.py build/ios/ipa/pii-redactor-ios-arm64-unsigned.ipa` 退出码为 `0`。
*   **Unit & Widget Tests（Tier A 离线单测 + Android JVM + 无头 Swift XCTest）**：
    *   Dart：`flutter test --coverage`（6 个零改动既有测试 + 2 个适配测试 `pipeline_and_risks_test.dart`/`v034_fixes_test.dart` + 3 个新增测试 `overseas_detectors_and_bugfixes_test.dart`/`vision_backend_and_vault_backup_test.dart`/`ios_intake_and_popscope_widget_test.dart` 全部通过）。
    *   Android JVM：`VaultKeystoreBridgeTest.kt` 验证跨端 `.piivault` v1 KAT 与篡改拒绝。
    *   iOS Swift：`VisionGeometryAndUtf16Tests` 与 `InboxZeroResidueAndVaultCryptoTests` 全部通过且 `xctest.log` 哨兵明文命中为 `0`。
*   **Static Analysis & Linting**：
    *   `dart format --output=none --set-exit-if-changed lib test pigeons`
    *   `flutter analyze --fatal-infos --fatal-warnings`
*   **Test Coverage Requirement**：
    *   `python3 scripts/check_lcov_threshold.py coverage/lcov.info --include lib/core/ --min-line-rate 0.85`（`lib/core/` 行覆盖率 `≥ 85%`）。
*   **E2E / Physical Device Acceptance（`iOS 27.0.1` 真机 Tier B `AC-1` ~ `AC-6`）**：
    *   **AC-1（PDF 底层零文本流与旋转/`CropBox` 对齐）**：飞行模式下将 20 页含 `90°/270°` 旋转与非零 `CropBox` 的合同 PDF 经「用其他应用打开」脱敏导出后，传回 Windows 用内联 Python 扫描脚本（复用 `test/export_and_vault_test.dart` 的 `/Font`、`/Info`、`/Metadata` 字节断言）核验零文本流与零元数据，目标遮罩区 `#000000` 像素覆盖率 `100%`（容差 `±2 px`）；加密 PDF 触发 `ERR_PDF_ENCRYPTED`。
    *   **AC-2（图片元数据清零与热启动耗时）**：飞行模式下处理 12 MP 含 EXIF GPS 与方向标签的照片，导出文件经 Python/ExifTool 校验零 EXIF/GPS/TIFF/IPTC/XMP 数据块；同会话第 2 张及以上（热启动）诊断面板记录的推理耗时 `inferenceMs <= 2500`。
    *   **AC-3（零明文文件名与零明文诊断面板）**：全部导出文件匹配 `TM_YYYYMMDD_HHMMSS.<ext>`；设置页离线诊断面板仅含数值耗时、计数、`inboxRemainingCount` 与错误码/`OSStatus` 整数，零原始文件名、URI 或识别文本。
    *   **AC-4（五路导入、本机防线与跨设备剪贴板负向验证）**：① 飞行模式下实测 `PHPicker`、`UIDocumentPicker`（离线 iCloud 返回 `ERR_ICLOUD_NOT_DOWNLOADED`）、`UIPasteControl`（免弹窗，弹窗/子路由打开时零点击穿透，空剪贴板弹 `ERR_CLIPBOARD_EMPTY_OR_DENIED`）、微信/文件「用其他应用打开」（正常/超限件均满足 `inboxRemainingCount == 0`）及冷/热启动 `piiredactor://paste`；画布左边缘涂抹不触发右滑退出；切后台仅显示遮罩窗且生物识别弹窗期间无闪烁；② **关闭飞行模式并开启双机 Wi-Fi 与蓝牙**，验证「复制图片」后同 Apple ID 另一台苹果设备无法经通用剪贴板粘贴该图，且本机剪贴板在 5 分钟后自动清空。
    *   **AC-5（15 屏超长图稳定性与 Emoji UTF-16 切框）**：飞行模式下导入 `1320×28680`（含左上角 `9:41` 时钟、32 位 `@handle` 与 Emoji 同行手机号）15 屏长图，全程无 Jetsam 强杀（锁屏 30 秒再解锁无 `SIGBUS`），顶栏聊天昵称、`@handle` 与 Emoji 后手机号均被 `#000000` 遮罩覆盖。
    *   **AC-6（7 天续签保留与 `.piivault` 跨端集合相等验证）**：设置页签名剩余天数与 `embedded.mobileprovision` 的 `ExpirationDate` 一致；执行 1 次 SideStore Wi-Fi 续签后本地词库不变；导出的 `.piivault` 在卸载重装后及 Android 端导入，恢复后的 `customWords` 与 `allowlist` 集合与备份前完全相等，输错口令触发 `ERR_VAULT_BACKUP_AUTH_FAILED` 且保持原词库不变。

---

*Drafted & Resolved with EGM*
