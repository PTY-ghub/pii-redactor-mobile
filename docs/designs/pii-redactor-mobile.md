# PII Redactor Mobile — 跨端离线隐私脱敏移动端（v0.1 Android 先行 + iOS 共享底座）

*   **Author:** potongyou
*   **Status:** Approved（EGM 8/8 评审全部收口，Owner 拍板定稿）
*   **Date:** 2026-12-14
*   **Baseline & Predecessor:** [docs/designs/pii-redactor-mobile-rfc.md](./pii-redactor-mobile-rfc.md)（移动端概念简报 RFC）；[concepts_brief_mobile.md](../../concepts_brief_mobile.md)（移动端概念简报；本文档对 OCR 后处理方案与 v0.1/v0.2 分期做了正式演进覆盖）；姊妹桌面基线 [docs/designs/pii-redactor.md](./pii-redactor.md)（v1.0）、[docs/designs/pii-redactor-v1.1.md](./pii-redactor-v1.1.md)（v1.1）、[docs/designs/pii-redactor-v1.2-installer.md](./pii-redactor-v1.2-installer.md)（v1.2）
*   **Target Repository:** `D:\Projects\pii-redactor-mobile`（独立建仓，`MPL-2.0` 开源协议，与桌面 `AGPL-3.0-only` 仓库物理隔离）

--------------------------------------------------------------------------------

## Overview

`pii-redactor-mobile` 是面向个人手机用户的纯离线本地隐私脱敏应用，与 Windows 桌面端 `pii-redactor` v1.2.0 互为姊妹项目。它覆盖手机上向 AI 应用（豆包、Kimi、ChatGPT、Claude 等）或即时通讯软件上传素材前的 7 类高频场景：体检单、医院门诊单、医院检查报告、合同扫描件、银行/缴费凭证、微信/IM 聊天长截图、孩子作业与证件。

项目采用分阶段跨端交付：
1. **v0.1（Phase 1 最小零权限闭环）**：以 `MPL-2.0` 协议通过 GitHub Releases 发布 **Android `arm64-v8a` 直装签名 APK**（`minSdk 29` / `targetSdk 35`，预期体积 `38–52 MB`、硬上限 `≤ 65 MB`，Snapdragon 778G / 7 Gen 2 或同级机型 12 MP 常规单图推理目标 `≤ 3.0 s`）。v0.1 聚焦核心闭环且**零危险权限**（无联网、无相机、无存储权限），发布清单移除 `INTERNET` 与 `ACCESS_NETWORK_STATE` 供用户系统级验真。
2. **v0.2（Phase 1 增强）与 Phase 2（iOS）**：v0.2 增量补齐内置隐私相机、`.piivault` 便携加密备份与双层词库锁、离线崩溃诊断；Phase 2 复用同一套 Dart AOT 跨端核心扩展 **iOS 版本**。

技术上锁定 **Flutter / Dart AOT 跨端架构（对应 RFC 路线 A）+ 单一官方 ONNX Runtime 引擎**：
* **共享层（Dart AOT）**：防截屏可编辑遮罩画布、无 OpenCV 依赖的 PP-OCRv4 / YuNet 轻量几何后处理（须先通过 Phase 0 实测门禁）、Phase 1 高精准核心检测规则与纯 Dart 流式 JPEG-in-PDF 封装器全部在 Dart 层统一实现，双端 100% 复用。
* **原生宿主桥接层（Android Kotlin / Phase 2 iOS Swift）**：通过 `Pigeon` 生成的强类型粗粒度异步通道管理单一 `OrtEnvironment`、`zxing-cpp` 条码扫描、0 MB 系统原生解码器（Android `ImageDecoder` / `PdfRenderer`，iOS `ImageIO` / `PDFKit`）与硬件密钥库；原生侧保留不透明帧句柄并在原地做 `rec` `argmax` 降维，避免大图与大张量跨桥拷贝。
* **输出与隐私流转**：导出时以不可逆像素压平（burn-in，`#000000`）清零元数据，PDF 统一重建为 `200–400 KB/页` 的无文本层纯图像 PDF，输出固定零明文文件名 `TM_YYYYMMDD_HHMMSS.<ext>`；默认「分享」仅走私有 `cacheDir` 临时流，绝不自动污染系统相册。

## The Problem

个人用户在手机端向大模型或他人发送含个人敏感信息的图片与 PDF 时，面临四类现实痛点与移动端特有工程障碍：

1. **手机端传图频次高于桌面，但现有相册打码低效且漏项**：大量体检报告、聊天长截图、门诊单与孩子作业直接产生在手机端。系统相册涂鸦/马赛克依赖人工放大逐处涂抹，多图或多页耗时高，极易遗漏边角小字、二维码/条码、EXIF 定位/设备元数据与敏感文件名，部分马赛克可逆，且无法处理多页 PDF。
2. **现有 Windows 桌面方案无法移植，且 `AGPL-3.0` 协议阻断后续 iOS 分发**：桌面版 `pii-redactor` v1.2 依赖 `CPython 3.10 + PySide6 + PyMuPDF + Windows DPAPI`（解压 `288 MB`），无法适配移动端内存与包体约束；`PyMuPDF`（底层 MuPDF 为 `AGPL-3.0-only`）与 Apple App Store 分发条款冲突，移动端必须独立建仓并剔除 MuPDF。
3. **手机端没有外部人工补刀工具，且受限于小屏误触与内存/GPU 硬上限**：桌面端高风险件可分流至复核目录交由第三方工具 `Stirling-PDF` 补刀，而手机端必须在单一应用内完成“自动识别 → 取消误涂 → 手指补涂 → 转发”闭环。手机 12 MP 实拍图、`1080×18000` 长截图与多页 PDF 若整图常驻内存或跨桥反复拷贝，会触发移动 GPU 最大纹理限制（`4096–8192 px`）以及 Android LMK / iOS Jetsam（内存超限强杀机制）查杀。
4. **移动端存在隐式隐私旁路泄密与硬件密钥损毁陷阱**：第三方选图插件常静默把 `content://` 原图拷进缓存落盘；未开 `FLAG_SECURE` 会被系统最近任务卡片截获未脱敏画面；第三方输入法会云端学习用户录入的家人姓名与证件号；Android 默认开启 `android:allowBackup="true"` 会把硬件密钥加密的词库备份到新机导致永久不可读。

## Goals

*   **可验证的零联网、零危险权限 Android 直装 APK（v0.1）**：以 `MPL-2.0` 开源并在 GitHub Releases 发布 `arm64-v8a` 签名 APK 与 `SHA256SUMS.txt`；锁定 `minSdk 29` / `targetSdk 35`，预期体积 `38–52 MB`（硬上限 `≤ 65 MB`）；通过权限白名单门禁断言零联网、零相机、零存储权限，且满足 Android 15 强制的 `16 KB` ELF 与 ZIP 页对齐。
*   **双端共享的轻量跨端底座**：在 `D:\Projects\pii-redactor-mobile` 下用 `Flutter / Dart AOT` 统一界面、画布、核心检测规则与纯图 PDF 写入器；通过 `RuntimePaths`（3 目录宿主注入）与归一化 `[0.0, 1.0]` 坐标为 Phase 2 iOS 与 `< 30 MB` 纯原生 Swift Share Extension 预留边界。
*   **覆盖高频场景的 Phase 1 核心自动检测 + 防误删画布闭环**：自动覆盖 `PP-OCRv4` 中文识别、6 类强格式正则（含跨 Token 归一化与上下文标签 PII）、本地加密词库/白名单、`YuNet` 人脸、`ZXing` 条码、含单 Token 冒号切分的轴对齐表单锚点，以及智能触发/可一键撤销的「聊天模式」；画布全局常驻 `FLAG_SECURE`，实行浏览/画笔模式分离、75% 半透明预览 + 二级确认移除 + 撤销/重做，并将 4 类高风险信号转为琥珀色高亮导览。
*   **不可逆像素压平、流式纯图 PDF 重建与零明文输出**：导出时将生效遮罩以 `#000000` 压平进像素并按白名单剥离图片元数据；PDF 铺白底后按 `≤ 200 DPI` 重建为 `200–400 KB/页` 的无文本层、零 `/Info` 与 `/Metadata` 纯图像 PDF；输出统一命名 `TM_YYYYMMDD_HHMMSS.<ext>`，通过 Tier A（纯 Dart 离线单测）与 Tier B（飞行模式真机 `AC-1` ~ `AC-6`）验收门禁。
*   **输入零明文落盘与三出口零相册污染流转**：支持系统「分享菜单」（`ACTION_SEND` / `ACTION_SEND_MULTIPLE`）与系统文件选择器直读只读 FD（不可 `seek` PDF 走 `Os.memfd_create` 纯内存匿名 FD）；提供「分享（排除自身）」「复制图片（标记敏感）」「保存到本地」三出口，默认分享走私有 `cacheDir` 有界缓存，不自动污染系统相册。
*   **硬件密钥库加密词库与离线性能守门**：内置敏感词/白名单双表，使用 Android Keystore 封装随机 DEK（数据加密密钥，不绑定生物识别变更）、强制 `android:allowBackup="false"`、禁输入法云学习、解密失败 Fail-Closed 阻断；Snapdragon 778G / 7 Gen 2 或同级机型 12 MP 单图推理 `≤ 3.0 s`，15 屏长截图与 20 页 PDF 预览画布内存 `< 30 MB` 且零 OOM。

## Non-Goals

*   **v0.1 明确延后至 v0.2（保持首版零危险权限与最小闭环）**：
    *   不内置 `CameraX` 拍照页（避免引入 `CAMERA` 危险权限与多机型预览兼容面；用户可用系统相机拍完后经分享菜单导入）；
    *   不做 `.piivault` 便携加密备份文件与独立口令/生物识别双层 UI 锁（v0.1 仅用硬件 Keystore 静态加密词库，v0.2 随桌面互通一并落地）；
    *   不内置运行时合成图「离线自检」渲染器与落盘任务级诊断日志 / `ApplicationExitInfo` 采集（v0.1 不写任务日志即天然零明文外泄，由 Release 禁 `debugPrint`、CI 门禁与系统权限页核验指南覆盖）。
*   **Phase 1 不引入 `Rust` / `flutter_rust_bridge` 工具链**，也不捆绑 `PDFium`、`libheif` 或全量 `libopencv_java4.so`。
*   **Phase 1 不移植桌面端倾斜手写旋转边界框（OBB）射线延伸与复杂聊天壁纸像素统计分类器**（边缘场景由手绘画布手动补涂覆盖）。
*   **Phase 1 不改动已定型的桌面端 v1.2 仓库**（不做跨仓 `policy_spec.json` 静态规则共享改造）。
*   **Phase 1 不上架国内应用商店与 Google Play**，也不交付 iOS IPA 安装包。
*   **输出 PDF 不保留可选中/可复制的矢量文本层**；不支持 32 位 `armeabi-v7a` 或 `x86_64` 合包，不支持音视频或 Office 文档直接脱敏，不提供任何云同步或联网功能。

## Open Questions

以下 3 项均作为 **Phase 0（编码前 1–2 天技术探针）** 的强制实测门禁，结果直接决定是否进入全量开发或触发预置回退：

*   **Phase 0 探针 1（纯 Dart 无 OpenCV 后处理精度与耗时基线）**：在移动仓动态生成的 22 类退化合成语料（覆盖倾斜、模糊、低对比、长截图、混合 PDF）上实测纯 Dart DBNet 凸包 + 旋转卡壳 OBB 正交外扩方案，硬门禁：强格式 PII 与条码召回率 `100%`、对比桌面基线框重合度 IoU `≥ 0.90`。若未达标，立即触发逃生舱：通过 `dart:ffi` 引入极简纯 C `clipper2`（`< 50 KB`，零 OpenCV）替换多边形外扩步骤。
*   **Phase 0 探针 2（中端 `arm64-v8a` 真机 XNNPACK 耗时与 APK 字节数 / 16 KB 对齐实测）**：在 Snapdragon 778G / 7 Gen 2 或同级真机上实测 `onnxruntime-android:1.23.2` + `io.github.zxing-cpp:android:3.0.2` 的 Release APK 体积（预期 `38–52 MB`，硬上限 `≤ 65 MB`）、`zipalign -c -P 16 4` 与 ELF 16 KB 对齐，以及大核 2 vs 4 线程下 12 MP 单图推理耗时（硬目标 `≤ 3.0 s`）。
*   **Phase 0 探针 3（国产 ROM 侧载与系统分享实测）**：在 HyperOS / ColorOS / HarmonyOS 兼容环境 / OriginOS 真机抽测零权限签名 APK 侧载提示，以及向豆包、Kimi、微信执行「分享」与「复制图片」的端到端可用性。

## Critical User Journeys (CUJs)

### CUJ 1: 经系统「分享菜单」甩入体检单照片，取消误涂后转发或复制给 AI 应用

*   **Given**: 用户在无网络的 Android `arm64-v8a` 手机上侧载安装了零权限 `pii-redactor-mobile`，在微信或系统相册中打开一张 12 MP 体检报告照片（含姓名、身份证号、二维码、EXIF GPS 与多行检验数值）。
*   **When**: 用户点系统「分享」选择 `PII Redactor`，本地识别完成（`≤ 3.0 s`）进入全局 `FLAG_SECURE` 的预览画布；发现某检验参考数值被误判，单击该 75% 半透明遮罩选中后点浮层「移除遮罩」救回；点击「分享」转发给豆包/Kimi；若目标 AI 应用未注册分享接收，会话保持存活，用户直接点「复制图片」切回 AI 对话框粘贴。
*   **Then**: 原图全程零明文落盘；切后台时最近任务卡片无法截获原图；分享面板自动排除 `PII Redactor` 自身；输出文件名为 `TM_YYYYMMDD_HHMMSS.jpg`，保留遮罩以 100% `#000000` 压平、元数据按白名单清零；「复制图片」在 API 33+ 标 `EXTRA_IS_SENSITIVE`；系统相册未新增任何副本；退出画布后源句柄与内存识别文本立即释放。

### CUJ 2: 15 屏微信群聊长截图与模糊表头门诊单的风险高亮导览与手指补涂

*   **Given**: 用户相册中有一张 15 屏（`1080×27000`）微信群聊长截图与一张顶部姓名栏模糊的门诊单实拍照。
*   **When**: 用户在 App 内选取长截图，系统依据零相机 EXIF + 截屏宽 + 长宽比自动激活「聊天模式」并置顶一键撤销条 `「已自动启用聊天模式 · [切回文档]」`，用户在虚拟切片画布中上下滚动缩放检查；随后打开门诊单，顶栏弹出琥珀色高风险提示条并在模糊表头绘制虚线高亮，用户点 `[跳转核对]` 自动居中放大，切「涂黑画笔」手指框选补涂手写姓名（测试撤销/重做），最后点「保存到本地」。
*   **Then**: 15 屏长截图预览画布内存 `< 30 MB`、不触发 GPU 纹理黑屏，导出走流式 PNG 编码不触发 OOM；默认「浏览/缩放」模式下单指拖动不会误删自动遮罩；显式保存后产物落入 `Pictures/PII-Redactor/TM_YYYYMMDD_HHMMSS.png`（零元数据），且原图内存立即释放。

### CUJ 3: 20 页混合合同 PDF 渐进式脱敏重建纯图像 PDF 与加密 PDF Fail-Closed 拦截

*   **Given**: 用户手机文件管理器中存有一份 20 页电子/扫描混合租房合同 PDF（含隐形文本层、无背景矩形透明底页、书签、XMP 作者元数据与手写签名页），以及一份加密银行流水 PDF。
*   **When**: 用户先导入 20 页合同 PDF，第 1 页识别完（约 `2 s`）立即进入画布，其余页在后台流式推进（支持点击缩略条任意页插队或随时点击「取消」返回首页）；核对后点「分享」导出；随后尝试导入加密银行流水 PDF。
*   **Then**: 20 页合同 PDF 经系统 `PdfRenderer` 铺白底渲染并由纯 Dart 流式 `PdfImageWriter` 重建为无文本层纯图像 PDF `TM_YYYYMMDD_HHMMSS.pdf`，透明底页正常呈白底而非纯黑，单页 `200–400 KB/页`，底层零文本流、零书签、零 `/Info` 与 `/Metadata`；加密 PDF 触发 `ERR_PDF_ENCRYPTED` Fail-Closed 拦截，不产出半成品且提示不含原始文件名。

### CUJ 4: 本地硬件加密私有词库录入、新增指纹抗损毁与防误删联动

*   **Given**: 用户在加密词库中录入了家人姓名、孩子学校名（敏感词表）与常见学科术语（白名单）。
*   **When**: 用户在词库页批量录入新词条后切后台；随后在系统设置新增一枚指纹并重新打开 App；在某份体检单画布上将误判文本遮罩点击「加入白名单」；最后模拟词库密文损坏后尝试脱敏。
*   **Then**: 词库输入框禁第三方输入法云学习与联想，切后台隐藏明文；因 Keystore 包装 DEK 不绑定生物识别变更，新增指纹后词库完好可读；画布「加入白名单」仅对文本类遮罩展示，确认后即时写入白名单并刷新当前会话遮罩；模拟词库文件损坏时触发 `ERR_VAULT_DECRYPT_FAILED` Fail-Closed 阻断，严禁静默回退空词库漏涂。

### CUJ 5: 断网侧载安装后的零权限验真与纯净缓存清理

*   **Given**: 用户从 GitHub Releases 下载签名 APK 与 `SHA256SUMS.txt` 并完成哈希校验与断网侧载安装。
*   **When**: 用户按设置页「零联网核验指南」进入 Android 系统应用权限页核对权限，连续完成多份脱敏分享后在设置页点击「清空临时缓存」。
*   **Then**: 系统应用信息页确认该应用未申请任何联网、相机或存储权限；点击「清空临时缓存」后 `cacheDir/exports/` 立即归零，若系统剪贴板当前持有本应用分享出的图片 URI 则同步清空剪贴板防止悬空死链。

--------------------------------------------------------------------------------

## Technical Plan (Architecture)

### 1. 总体分层架构与双端共享边界（Flutter + 单一 ONNX Runtime + `MPL-2.0`）

项目在独立仓库 `D:\Projects\pii-redactor-mobile` 下以 **`MPL-2.0`** 协议组织，Android 基线锁定 `minSdk = 29`（Android 10+）、`targetSdk = 35`（Android 15）、仅打包 `abiFilters = ["arm64-v8a"]`。整体划分为三层：

```text
+------------------------------------------------------------------------------+
|  Flutter UI Layer (Main Isolate · Android & iOS 100% Shared)                 |
|  - Global FLAG_SECURE & Edge-to-Edge SafeArea                                |
|  - Virtualized Mask Canvas (Pan/Draw separated, 75% tint, 4 Risk Spotlights) |
|  - Home / Batch Filmstrip / 3-Way Export Bar / Encrypted Vault & Settings    |
+--------------------------------------+---------------------------------------+
                                       | SendPort / ReceivePort (Normalized Boxes)
+--------------------------------------v---------------------------------------+
|  Dart Core Engine Layer (Background Compute Isolate · 100% Shared AOT)       |
|  - RuntimePaths (modelsDir / dataDir / cacheDir)                             |
|  - Pure-Dart Geometry Post-Proc (DBNet OBB unclip, CTC dedup, YuNet NMS)     |
|  - Phase 1 Core Detectors (Regex+Merge, Wordlist, FormAnchor, ChatLayout)    |
|  - Pure-Dart Streaming PdfImageWriter (O(1) RAM) & Streaming PNG Encoder     |
+--------------------------------------+---------------------------------------+
                                       | Pigeon Generated Async Channel
                                       | (BackgroundIsolateBinaryMessenger +
                                       |  Android TaskQueue / CoroutineDispatcher)
+--------------------------------------v---------------------------------------+
|  Native Host Bridge Layer (Phase 1: Android Kotlin / Phase 2: iOS Swift)     |
|  - Opaque Native Frame Pool (frameHandle -> zero raw-bitmap bridge copies)   |
|  - Single OrtEnvironment(FATAL) + XNNPACK (2..4 big cores) + In-Place argmax |
|  - Native Poly-to-Poly Crop (Matrix.setPolyToPoly) + 16KB zxing-cpp 3.0.2    |
|  - Zero-Byte OS Decoders: ImageDecoder (EXIF/HEIC) + PdfRenderer (White BG)  |
|  - Zero-Disk Ingest: ContentResolver FD / Os.memfd_create + Keystore Vault   |
+------------------------------------------------------------------------------+
```

#### 1.1 跨桥零拷贝与线程模型契约（消除 OOM 与 ANR）

*   **通信协议锁定 `Pigeon`**：使用构建期代码生成的强类型异步接口（零运行时额外体积与网络依赖），将原生桥接方法收口至 **≤ 12 个粗粒度方法**。
*   **后台 Isolate 通道初始化**：主 Isolate 启动 `pipeline_isolate` 时传入 `RootIsolateToken.instance!`，后台 Isolate 入口首行调用 `BackgroundIsolateBinaryMessenger.ensureInitialized(token)`；后台 Isolate 仅发起 Dart → Native 单向调用，原生入站事件（如冷/热启动 `ACTION_SEND` Intent）经主 Isolate 监听 `EventChannel` 后通过 `SendPort` 路由。
*   **Android 后台执行线程**：`NativeBridgePlugin` 全部重计算/解码/推理/导出接口绑定 `BinaryMessenger.makeBackgroundTaskQueue()` 或单一有界 `CoroutineDispatcher`，严禁阻塞 Android 主 UI 线程；仅 `startActivity`（分享）与 `ClipboardManager` 切回 `Dispatchers.Main`。
*   **不透明帧句柄 `frameHandle` 与原地 `argmax` 降维**：
    *   原生解码推理帧后留在原生内存池，仅返回 `frameHandle` 与宽高（**零 `11.3 MB` 原图跨桥拷贝**）。
    *   `runOcrDet(frameHandle)` 仅返回量化为 `Uint8List`（`0..255`，约 `0.6 MB`）的概率图；Dart 计算完 DBNet 四点框（约 `2 KB`）后将 `quads` 传回原生。
    *   原生侧利用 0 MB 系统几何变换（Android `Matrix.setPolyToPoly` + `Canvas` / Phase 2 iOS `vImage`）从 `frameHandle` 原地完成透视裁剪、竖排文本（`h / w >= 1.5`）逆时针 90° 旋转，并串行执行 `cls` 与 `rec`。
    *   Kotlin 跑完 `rec` 后原地对每时间步执行 `argmax`（仅 10 行循环），跨桥仅回传 `int32[] tokenIds` 与 `float32[] maxProbs`（**单批载荷从 `33.9 MB` 降至 `~5 KB`，压缩 6,625×**），由 Dart 执行 CTC 贪婪去重与查表。
    *   单帧推理结束在 `try/finally` 中立即调用 `releaseFrame(frameHandle)` 释放原生位图。

#### 1.2 ONNX 4 模型 I/O 数值契约与纯 Dart 轻量后处理

> **相对 `concepts_brief_mobile.md` L93 的正式演进说明**：概念简报初稿建议直接调用上游移动端 `RapidOCR` 原生封装；经详细设计审查，上游封装存在 C++ CMake/NDK 交叉编译债与 Android 15 `16 KB` 页对齐风险。本文档正式覆盖该决议，改用官方预编译 `16 KB` 对齐的 `onnxruntime-android:1.23.2` + 原生原地透视裁剪与 `argmax` + 共享纯 Dart 几何/CTC/YuNet 后处理，并设 **Phase 0 22 份语料 IoU ≥ 0.90** 为首位 Go/No-Go 门禁（未达标即接入 `< 50 KB` 纯 C `clipper2` FFI 逃生舱）。

4 个离线 ONNX 模型的预处理均在原生侧原地对 `frameHandle` 执行，严格锁定以下 I/O 契约：

| 模型文件名 | 输入张量布局与尺寸 | 通道与归一化 | 原生输出 / Dart 后处理契约 |
| :--- | :--- | :--- | :--- |
| `ch_PP-OCRv4_det_infer.onnx` | NCHW Float32，长边缩至 `limit_side_len = 960`（32 倍数右下零填充） | BGR，`(x/255 - mean) / std`（ImageNet `[0.485,0.456,0.406]` / `[0.229,0.224,0.225]`） | 原生返 `Uint8List` 量化概率图 → Dart：`thresh=0.3` 二值化 → 8 连通域轮廓 → Andrew 凸包 → 旋转卡壳 OBB → **沿正交双轴解析外扩 `d = area * 1.5 / perimeter`**（过滤均值 `<0.6`、短边 `<3 px`）→ 顺时针 4 点框 |
| `ch_ppocr_mobile_v2.0_cls_infer.onnx` | NCHW Float32，固定 `48 × 192`（等比缩高至 48，右侧零填充） | BGR，`(x/255 - 0.5) / 0.5` | 仅对宽高比 `< 2.5` 或疑倒置行执行 `cls`；若 `label==1 && score>=0.9` 原地旋转 180° |
| `ch_PP-OCRv4_rec_infer.onnx` | NCHW Float32，高 `48`，按宽分桶批处理（`batch 8..16`，最大宽 `1024 px` 右侧零填充） | BGR，`(x/255 - 0.5) / 0.5` | 原生原地 `argmax` 返 `tokenIds + maxProbs` → Dart CTC 去重：`idx==0` 为 blank，`1..N` 映射 `ppocr_keys_v1.txt`，`N+1` 为空格符（`use_space_char=true`）；按 CTC 时间步插值生成 `charBoxesPx` |
| `face_detection_yunet_2023mar.onnx` | NCHW Float32，长边缩至 `≤ 960 px`（与桌面 v1.2 一致） | **BGR，原始 `[0.0, 255.0]` 浮点值**（不做 `[0,1]` 归一化） | 原生返 12 路输出（`cls/obj/bbox/kps` × stride `8/16/32`）→ Dart 解码 `score = sqrt(cls * obj)`、`cx = (col + dx)*s`、`w = exp(dw)*s`，对齐桌面基线 **`score >= 0.75`**、`nms <= 0.3` |

*   **单一 `OrtEnvironment` 与模型加载锁定**：Kotlin 通过单例工厂 `OrtEnvironment.getEnvironment(OrtLoggingLevel.ORT_LOGGING_LEVEL_FATAL)` 初始化，启用 XNNPACK 并通过 `SessionOptions.addXnnpack(mapOf("intra_op_num_threads" to clamp(bigCores, 2, 4).toString()))` 绑定大核。模型在 APK 内保持压缩，首次启动按 `sha256(manifest.json)` 前 8 位命名空间原子解压至 `noBackupFilesDir/models/<hash8>/`（写 `.tmp` 后 `renameTo` 并删旧目录），`OrtSession` 直接传本地文件路径加载。

#### 1.3 Phase 1 核心检测器（严格对齐桌面基线）

*   **`RegexDetector`（6 类强格式 + 跨 Token 拼接 + 上下文标签 PII）**：
    *   对齐桌面 `regex_detector.py`：先按同行 y 重叠合并 `buildMergedLines`，剥离空格/`-`/`\u3000`/`\u00a0` 并建立字符回映表后再匹配，确保 `6222 0210 ...` 分组银行卡与 `138-1234-5678` 手机号 100% 召回。
    *   6 类强格式：18 位身份证（Mod 11-2 + 出生日期校验）、**16–19 位**银行卡（Luhn 校验 + 排除全同数字，杜绝 13 位条码误杀）、大陆手机号、固话、邮箱、18 位统一社会信用代码（Mod 31），均采用线性时间正则 + 显式左右字符边界函数。
    *   补充桌面同源上下文标签 PII：紧邻 `医保号/社保号/微信号/病案号/门诊号/住院号/体检号/条码号/卡号` 右侧的 `[A-Za-z0-9_-]{6,24}`。
*   **`WordlistDetector`**：对内存中解密后的 `custom_words`（`min_len = 2`）执行最长优先匹配并扣除 `allowlist`（`min_len = 1`）。
*   **`FormAnchorDetector`（两阶段对齐桌面 `label_obb_detector.py`）**：
    *   **Stage A（单 Token 冒号内切分）**：当 OCR 将 `姓名：李四` 合并为单 Token 时，按中英文冒号切分并直接精准遮罩右侧值区间。
    *   **Stage B（轴对齐向右延伸）**：先过左侧汉字语境门控（排除长句内嵌词），再向右延伸，遇预设停用表头词（**不设 `conf >= 0.80` 门控**，避免模糊 `性别/年龄` 失效）、纯检验数值（`_PURE_LAB_VALUE_RE`）或字高相对上限（通用 `min(8*charH, 0.28*W)`，住址/学校 `min(18*charH, 0.55*W)`）截断。词表对齐桌面 `_ALL_ANCHORS` / `STRONG_ANCHORS`（移动端新增 `就诊人`）。
*   **`ChatLayoutDetector`（防漏涂默认安全 + 一键撤销）**：
    *   对齐桌面 `chat_ui_detector.py`：顶栏覆盖联系人标题带 `0.06*W .. 0.23*W`（无文本兜底 `0.20*W`，不遮状态栏）、左头像列 `0.015*W .. 0.148*W`、右头像列 `0.85*W .. 0.985*W`、保护底部输入栏（`H - 0.24*W` 以下）以及文本内 `@[^\s\u2005]+` 昵称。
    *   **自动触发与一键撤销**：在 `auto` 模式下，当输入同时满足「无相机 EXIF（无 `Make/Model/FocalLength`）+ 宽度命中常见手机屏宽 + `H/W >= 1.8` + 顶栏存在标题文本」时，自动启用 `chat` 模式并置顶可撤销条 `「已自动启用聊天模式 · [切回文档]」`（`< 200 ms` 重算），将失败模式从“默认漏涂真 PII”翻转为“0.2 秒可逆误涂”；若仅命中弱聊天特征则输出 `CHAT_UI_SUSPECTED_UNROUTED` 提醒。
*   **`BoxNormalizer` & 4 类高风险信号对照表**：
    统一将 6 类自动检测框（`regex`/`wordlist`/`formAnchor`/`chatUi`/`face`/`barcode`）与手动框（`manual`）叠加 `padPx = 3` 投影为归一化 `[0.0, 1.0]` `MaskRegion`，并计算 4 类高风险信号：

| 枚举名 (`ReviewReason`) | 中文含义 | 触发条件 / 阈值（对齐桌面 `config.py`） | 画布高亮区域与 `[跳转核对]` 行为 |
| :--- | :--- | :--- | :--- |
| `DOC_ZERO_CONTENT` | 页面疑似无可读文字 | 非空白页但 OCR 识别有效字符数为 `0` | 仅置顶琥珀色提示条，不绘制虚线框、不触发缩放 |
| `HEADER_OR_PAGE_LOW_OCR_CONF` | 表头或整页识别清晰度低 | 顶栏（`y <= 0.28*H`）平均置信度 `< 0.70`，或整页低置信框（`< 0.65`）占比 `> 20%` | 在顶部 `0..0.28*H` 区域或低置信词集群外接框绘琥珀色虚线，点 `[跳转核对]` 居中放大 |
| `ANCHOR_WITHOUT_REDACTION` | 发现强表单标签但右侧未遮罩 | 命中 `STRONG_ANCHORS`（如姓名/身份证/病案号）但同行右侧无任何生效遮罩 | 在该锚点右侧延伸预期区域绘琥珀色虚线，点 `[跳转核对]` 居中放大 |
| `CHAT_UI_SUSPECTED_UNROUTED` | 疑似聊天截图未启用聊天模式 | 命中弱聊天布局特征且当前未处于 `chat` 模式 | 置顶提示条附 `[一键开启聊天模式]` 按钮，在顶栏绘琥珀色虚线 |

#### 1.4 纯 Dart 流式 `PdfImageWriter` 与流式 PNG 编码器

*   **`PdfImageWriter`（O(1) 内存流式写盘）**：接口为 `open(tmpFile) -> addJpegPage(jpegBytes, pageWidthPt, pageHeightPt) -> finishAndAtomicReplace(targetFile)`。
    *   **JPEG 白名单段清洗**：校验 `0xFFD8` 开头，仅保留解码必需段（`SOI`/`DQT`/`DHT`/`DRI`/`SOF0`/`SOF2`/`SOS` + 熵数据 + `EOI` 及可选 `APP0`），丢弃全部 `APP1..APP15`（含 EXIF/XMP/ICC/IPTC）与 `COM` 段。
    *   **流式 PDF 1.4 布局**：逐页直写 `Image XObject (/DCTDecode /DeviceRGB)`、`Contents` 绘制流（`q wPt 0 0 hPt 0 0 cm /Im0 Do Q`）与 `Page` 对象，**`MediaBox [0 0 pageWidthPt pageHeightPt]` 直接取原始 PDF 页点尺寸**；全部页面写完后在文件尾部集中写入 `Pages`、`Catalog`、20 字节定长 `xref` 与不含 `/Info`/`/Metadata` 的 `trailer`。30 页写入常驻内存 `< 2 MB`，单页体积稳定在 `200–400 KB/页`。
*   **超长图流式 PNG 编码器（防 `Bitmap.compress` 184 MB 堆 OOM）**：对高度 `> 4096 px` 的长图导出，在 Dart 后台 Isolate 中逐片从原生获取烧死后的 RGB 切片，通过 `dart:io` 内置 `ZLibEncoder` 流式写入标准 `IHDR` + 连续 `IDAT` + `IEND` 块（物理上无任何 `tEXt`/`iTXt`/`zTXt`/`eXIf` 块），全程内存 `< 15 MB`。

### 2. 会话状态机、硬配额、三流解耦与多文件批量契约

单次脱敏会话由脱离 Flutter Widget 树的 `RedactionSessionController` 驱动，层级结构为 `RedactionSession -> List<DocumentEntry> -> List<PageEntry>`（撤销/重做栈按当前 `PageEntry` 独立维护）：

```text
  [IDLE] --(Share/Pick)--> [INGESTING] --(Quota & Header OK)--> [DETECTING]
                                |                                 |   |   |
                           (Fail-Closed)                       (Cancel)(Err)(Page1 Ready)
                                v                                 |   |   v
                            [FAILED] <----------------------------+---+ [EDITING] <---+
                                                                          |  ^        |
                                                                (Share/Copy/Save) (Re-edit /
                                                                          v  |    Other Export)
                                                                     [COMMITTING]     |
                                                                          |           |
                                                                     (Success)        |
                                                                          v           |
                                                                      [EXPORTED] -----+
                                                                          |
                                                                   (Exit / New Session)
                                                                          v
                                                                      [DISPOSED]
```

*   **关键状态转换约束**：
    *   **第 1 页优先渐进式进入画布**：多页 PDF 在第 1 页识别完成后（约 `2 s`）即进入 `[EDITING]`，第 2..N 页在后台 Isolate 流式推进，用户点缩略条某页立即插队；提前点击导出仅阻塞等待未就绪页。
    *   **导出后保持会话存活**：`[EXPORTED]` 允许直接执行其他出口（如 CUJ 1「分享」失败后立即点「复制图片」）或返回 `[EDITING]` 继续微调；`[COMMITTING]` 遇可恢复写盘失败回退 `[EDITING]` 并保留全部手绘栈；仅在用户显式退出或启动新会话时进入 `[DISPOSED]`，释放全部原生 FD、清空内存中 `OcrTextToken` 原文引用。
    *   **批量部分失败策略**：单次导入最多 9 份文件（图片与 PDF 混合批次）时，对单份损坏/加密/超限文件实行**单件 Fail-Closed 隔离标红**（附错误码提示，不可编辑或导出），其余校验通过的文件可继续编辑与批量导出；导出动作默认作用于整批通过校验的文件（按钮带数量如 `分享 (3)`，混合批次 MIME 用 `*/*`）；「复制图片」仅在单图会话显示。
*   **Fail-Closed 硬配额与 10 项零明文 `ErrorCode`**：
    *   单文件原始体积上限：`≤ 50 MB`（防异常巨型 PDF/图片管道 OOM）；单图最大总像素：`64,000,000`（`64 MP`，与桌面端防解码炸弹上限一致）；长截图最大单边：`32,000 px`；单份 PDF 最大页数：`30 页`；单次批量最大文件数：`9 份`。
    *   **10 项 `ErrorCode` 完整枚举**：`ERR_PDF_ENCRYPTED`、`ERR_PDF_PAGE_LIMIT`、`ERR_BATCH_LIMIT`、`ERR_FILE_TOO_LARGE`、`ERR_IMAGE_TOO_LARGE`、`ERR_ANIMATED_UNSUPPORTED`、`ERR_MEDIA_CORRUPT`、`ERR_UNSUPPORTED_MIME`、`ERR_VAULT_DECRYPT_FAILED`、`ERR_EXPORT_WRITE_FAILED`（界面仅展示预设中文错误说明，绝不拼接原始文件名或 `content://` URI）。
*   **三流解耦内存机制（坐标单一真相源）**：
    1.  **输入零落盘**：通过薄 Kotlin `ContentResolver` 获取只读 `ParcelFileDescriptor`（复用时统一 `ParcelFileDescriptor.dup()` + `Os.lseek(0)`）。若第三方 App 传入不可 `seek` 一次性管道流：PDF 通过 Android API 29+ 原生 **`Os.memfd_create("pii_pdf", 0)`** 写入纯内存匿名 FD（`≤ 50 MB`，零磁盘落盘，进程退出即销毁）；图片直接读入有界内存缓冲（`≤ 25 MB`），超限返回 `ERR_FILE_TOO_LARGE`。
    2.  **推理流**：
        *   常规图片（`H/W ≤ 2.5`）：`ImageDecoder` 解码并一次性烘焙 EXIF 旋转与 sRGB，推理副本缩至长边 `≤ 2240 px`（取自简报 `1920–2400 px` 区间内的 32 像素对齐定值）。
        *   长截图（`H/W > 2.5`）：先经 `ExifInterface` 检查方向，仅当格式为 `JPEG/PNG/WebP` 且 `ORIENTATION_NORMAL` 时使用 `BitmapRegionDecoder`（API 31+ 签名）按高 `≤ 2048 px`、重叠 `256 px` 切片；含非正常旋转或 `HEIC/BMP` 长图统一使用 `ImageDecoder` + `OnHeaderDecodedListener.setCrop(Rect)` 在旋正坐标系内切片，保证坐标单一真相源。
        *   多页 PDF（`≤ 30 页`）：`PdfRenderer` 逐页打开前强制 **`bitmap.eraseColor(Color.WHITE)`** 铺白底防透明页变纯黑；单页渲染受硬上限保护（长边 `≤ 4096 px` 且总像素 `≤ 12 MP`，动态计算 `effectiveDpi = min(200, maxDpiForPage)`），推理完仅留归一化 `[0.0, 1.0]` `MaskRegion[]` 与 `360 px` 缩略图（约 `40 KB`）并立即关闭页句柄。
    3.  **预览流（画布常驻 `< 30 MB`）**：常规图/PDF 页仅上传长边 `≤ 2048 px` 显示代理纹理；超长截图（`H > 4096 px`）采用虚拟化垂直切片画布（每片 `≤ 2048 px`，GPU 纹理缓存最多常驻 3 片），Flutter 仅做纯视口 `Matrix4` 变换。
    4.  **导出压平流（确定性格式映射）**：
        *   常规图片按原分辨率导出，长边超过 `4096 px` 时等比限幅至 `4096 px`（`exportMaxLongEdge = 4096`）防高像素 OOM；超长图（`H > 4096 px`）由后台 Isolate 流式 PNG 编码器逐片输出；格式映射锁定为：**`PNG` 或超长图 → `.png`（无损零文本块），`JPG/JPEG/HEIC/HEIF/BMP/WebP` → `.jpg`（sRGB，质量 `90`，白名单清零元数据）**。
        *   PDF 逐页铺白底渲染、烧死 `#000000` 并压缩无元数据 JPEG（质量 `82`）喂入流式 `PdfImageWriter`。
        *   全部导出先写同目录 `.tmp` 再原子重命名为 `cacheDir/exports/<session_uuid>/TM_YYYYMMDD_HHMMSS.<ext>`（多文件追加 `_01`/`_02`；`MediaStore` 同秒保存冲突自动追加 `_01` 序号）。

### 3. 防误删交互画布、视觉与动效标准（定稿：方案 A）与三出口流转

*   **定稿视觉与动效规范（方案 A · Warm Mineral × Swiss Minimalism，原型见 [PII脱敏移动端_界面原型设计_20261214.html](../../reports/PII脱敏移动端_界面原型设计_20261214.html)）**：
    *   **品牌与色板 Token（`lib/ui/theme.dart`）**：沿用桌面端 v1.2 定稿矢量图标 **`C · 黑匣隐私快门`** 与单一暖矿石浅色体系——外壳/顶底栏 `#F4F3EE`、卡片 `#FFFFFF`、内凹槽 `#ECEAE2`、画布底板 `#E6E4DC`、主字 `#161816`、次字 `#3D423D`、弱字 `#6A706A`、赤陶橙主 CTA `#D94E18`、安全翠绿 `#127E51`（浅底 `#E5F3EC`）、高风险琥珀 `#8C5000`（浅底 `#FBF0DC` / 描边 `#E5BD7B`）；卡片圆角 `14dp`、按钮 `12dp`、分段胶囊 `10dp`。
    *   **移动端规范门禁**：全界面采用纯矢量 SVG 图标（**零 Emoji 作结构图标**）、全部可点控件满足 Android `≥ 48dp` 触控热区、正文对比度 `≥ 4.5:1`、遵循 `4/8dp` 间距节奏与零辅助副标题极简原则。
    *   **原生动效规范（尊重系统 `MediaQuery.disableAnimations` / `reduced-motion`）**：
        *   **识别扫描与交错盖章**：单图/首页识别完成瞬间展示扫描光带扫过 + 自动遮罩按空间顺序交错弹簧盖章弹出（`cubic-bezier(0.34, 1.42, 0.64, 1)`），顶栏计数同步递增；
        *   **滑动胶囊与快出慢进**：模式切换（`自动/聊天/表单`）与工具切换（`浏览/缩放 ↔ 涂黑画笔`）使用 `240ms` 弹簧滑块；遮罩操作浮层与 Toast 实行「进场 `240ms` 弹簧上浮、退场 `130ms` 快速收起」；
        *   **触控与风险反馈**：全部按钮提供 `90ms` 微缩按压 + 涟漪反馈；高风险琥珀虚线框带温和呼吸脉冲，点 `[跳转核对]` 平滑缩放聚焦。
*   **全局 `FLAG_SECURE` 与 Edge-to-Edge 安全区**：Android `MainActivity` 全局默认常驻 `WindowManager.LayoutParams.FLAG_SECURE`（彻底消除路由切页动画期间的系统截屏窗口）；针对 `targetSdk 35` 强制 Edge-to-Edge，预览画布顶栏与底部出口栏显式适配 `SafeArea` / `WindowInsets`。
*   **防误触手势与可视化复核契约**：
    *   顶部显式分离 **「浏览/缩放（默认）」** 与 **「涂黑画笔」** 模式：默认单指平移、双指缩放，单击已有遮罩选中后弹浮层（`移除遮罩` / 仅对 `regex`/`wordlist`/`formAnchor` 文本类遮罩显示 `加入白名单`）；画笔模式单指新增手绘框，全程提供 `撤销 / 重做` 与 `按住对比`。
    *   自动遮罩压平前以 `75%` 半透明碳黑着色 + 类别标签渲染；当识别正常且自动命中 `0` 处敏感项时，顶栏展示温和状态条（`未检测到自动敏感项 · 可直接导出或切换「涂黑画笔」手动补涂`）。
    *   顶栏 1 键模式芯片（`自动 / 聊天模式 / 文档表单`）切换时仅重算自动规则层（`< 200 ms`），**保留全部 `manual` 手绘框与用户已显式移除的自动框记录**，且该切换入撤销栈。
    *   导出前若存在尚未核对的高风险 `SuspectRegion`，弹出 1 步轻量确认条防盲发。
*   **三出口动作栏与零 `WorkManager` 有界缓存清理**：
    *   ① **「分享」**：经 `FileProvider`（`authorities="${applicationId}.fileprovider"`、`exported="false"`、`grantUriPermissions="true"`）授予临时只读 URI，附 `Intent.EXTRA_EXCLUDE_COMPONENTS` 排除自身；
    *   ② **「复制图片」**（单图场景）：经 `FileProvider.getUriForFile()` + `ClipData.newUri()` 写入 `ClipboardManager`，API 33+ 设 `ClipDescription.EXTRA_IS_SENSITIVE = true`（API 29–32 写 `"android.content.extra.IS_SENSITIVE"`）；
    *   ③ **「保存到本地」**：经 Scoped Storage `MediaStore` 写入 `Pictures/PII-Redactor/` 或 `Documents/PII-Redactor/`（零存储权限）。
    *   **有界缓存清理（移除 `WorkManager`，彻底避开 `ACCESS_NETWORK_STATE` 权限崩溃）**：`cacheDir/exports/` 采用 **「≥ 5 分钟宽限期优先 + 最多 5 个会话 / 总量 100 MB 硬上限」** 策略；清理在 **App 冷启动、前台恢复、每次新导出开始（排除当前活跃 `session_uuid` 与 `.tmp`）及设置页「清空临时缓存」按钮** 时同步执行；点击「清空临时缓存」时若系统剪贴板主条目属于本应用 `FileProvider` authority，同步调用 `ClipboardManager.clearPrimaryClip()` 清除悬空 URI。

### 4. 本地硬件加密私有词库（v0.1 精简安全实现）

*   **纯原生硬件加密（零第三方 Dart 密码学依赖）**：
    *   明文载荷为 UTF-8 JSON：`{"schema_version": 1, "custom_words": [...], "allowlist": [...]}`（批量录入按 `\n , ， ; ； 、` 切分并保留词内空格，`custom_words` `min_len = 2`，`allowlist` `min_len = 1`）。
    *   全部加解密在 Kotlin 侧经 Android 标准库 `javax.crypto` 与 `AndroidKeyStore` 完成：主密钥 KEK（`AES/GCM/NoPadding` 256-bit，alias `pii_vault_kek_v1`）强制 **`setUserAuthenticationRequired(false)`**（在 Android 规范中，不开启用户认证即天然不随指纹/人脸注册变更而失效，且避免 `setInvalidatedByBiometricEnrollment(false)` 的 No-Op 警告），包装 32 字节随机 DEK。
    *   **固化 `noBackupFilesDir/vault.enc` JSON Schema**：
        ```json
        {
          "schema_version": 1,
          "keystore_alias": "pii_vault_kek_v1",
          "kek_iv_b64": "<12-byte Keystore GCM IV>",
          "wrapped_dek_b64": "<32-byte wrapped DEK + 16-byte GCM tag>",
          "dek_iv_b64": "<12-byte random IV refreshed on EVERY write>",
          "ciphertext_b64": "<AES-256-GCM ciphertext + 16-byte tag over payload JSON>"
        }
        ```
        每次写盘强制重新生成全新 12 字节随机 `dek_iv`，先写 `.tmp` 再原子替换，使用完毕立即对内存 DEK 字节数组清零（`fill(0)`）。
    *   **防旁路与 Fail-Closed**：`AndroidManifest.xml` 强制 `android:allowBackup="false"` 与全排除的 `data_extraction_rules.xml`；词库录入框强制 `enableIMEPersonalizedLearning: false`、`enableSuggestions: false`、`autocorrect: false`，默认掩码显示、切后台立即隐藏明文；若 `vault.enc` 存在但解密或认证标签校验失败，强制抛出 `ERR_VAULT_DECRYPT_FAILED` 阻断自动脱敏并引导用户显式确认重置（严禁静默回退空词库）。

### 5. 零明文合规、发布构建门禁与 Phase 2 iOS 预埋

*   **天然零明文日志策略**：v0.1 不落盘任何任务级日志或诊断文件；Release 构建静默 `debugPrint`，将 ONNX Runtime 锁定为 `ORT_LOGGING_LEVEL_FATAL`，严禁把 `OpenableColumns.DISPLAY_NAME` 或 `content://` 字符串写入异常栈或 `logcat`。
*   **开源合规与零联网核验页**：应用「设置 → 零联网权限核验指南」引导用户在系统设置应用权限页亲自确认零联网/零危险权限；「设置 → 关于与开源许可」展示 `MPL-2.0` 正文、`THIRD_PARTY_LICENSES.txt` 及当前 Release Tag 公开源码仓库链接，履行 `MPL-2.0 §3.2` 义务。
*   **发布清单与 CI 自动化门禁**：
    *   `android/app/src/release/AndroidManifest.xml` 显式移除 `INTERNET` 与 `ACCESS_NETWORK_STATE`。
    *   CI `verify_apk_gates.py` 执行 5 项阻断门禁：① `aapt2 dump permissions` **权限白名单断言**（v0.1 仅允许 AndroidX 内部 `DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION`，零网络/零相机/零存储权限）；② `aapt2 dump xmltree` 断言 `android:allowBackup == false`；③ 纯 Python `struct` 解析 `lib/arm64-v8a/*.so` 全部 ELF64 `PT_LOAD` 段满足 `p_align >= 16384` + `zipalign -c -P 16 4 <apk>`（免 CI 下载数百 MB NDK）；④ Release APK 体积 `≤ 65 MB`；⑤ 校验 `assets/flutter_assets/` 内含 `LICENSE`、`THIRD_PARTY_LICENSES.txt` 且 5 个模型 SHA-256 与 `manifest.json` 一致。
*   **Phase 2 iOS 预埋**：`RuntimePaths` 精简为 `modelsDir / dataDir / cacheDir` 3 个宿主注入目录，Phase 2 直接映射至 `App Group` 共享容器；iOS Share Extension 锁定为 `< 30 MB` 纯原生 Swift 轻转交壳（写加密临时槽后唤起主 App 导入并即刻删除）。

## Alternatives Considered

### Alternative A: 使用手机系统相册自带涂鸦或马赛克功能手动打码
*   **Pros**: 零安装成本，随手可用。
*   **Cons**: 人工逐处涂抹效率低，易漏小字、二维码、EXIF 与文件名，无法处理多页 PDF，部分马赛克可逆。
*   **Reason for Rejection**: 手工打码效率过低且无法清零元数据、文件名及多页 PDF 隐私残留。

### Alternative B: 构建纯本地离线单页 PWA（WebAssembly）跨端应用
*   **Pros**: 一套前端代码跨端运行，免安装包签名。
*   **Cons**: 无法稳定注册为系统「分享菜单」多文件/PDF 接收目标，缺原生 `FLAG_SECURE`，受浏览器 WASM 内存配额限制。
*   **Reason for Rejection**: 离线 PWA 在系统分享流转、隐私防截屏与本地推理体验上显著弱于原生 App。

### Alternative C: 借助 Chaquopy / Briefcase 打包 Python 运行时与 `PyMuPDF`
*   **Pros**: 表面可复用桌面 Python 代码。
*   **Cons**: 运行时过重易被 LMK 查杀；`PyMuPDF` 的 `AGPL-3.0-only` 协议阻断 Phase 2 iOS App Store 分发。
*   **Reason for Rejection**: 运行时过重且 `AGPL-3.0` 协议堵死 iOS 合规分发。

### Alternative D: 在现有桌面仓库 `D:\Projects\pii-redactor\mobile/` 同仓开发
*   **Pros**: 便于在同仓对照桌面源码。
*   **Cons**: 桌面仓根目录为 `AGPL-3.0-only`，同仓易引发协议传染争议及异构 CI/Tag 互相干扰。
*   **Reason for Rejection**: 独立建仓物理隔离协议与构建流水线。

### Alternative E: 核心规则采用 `Flutter + Rust (flutter_rust_bridge)` 混合底座
*   **Pros**: 理论上未来桌面端可经 `PyO3` 反向复用 Rust 规则库。
*   **Cons**: Flutter 的 Dart 已 AOT 编译为双端 ARM64 机器码，主要计算耗时集中在原生 ONNX / ZXing 推理层；引入 Rust 会额外增加四语言交叉编译链维护成本，且 Rust 标准 `regex` crate 不支持桌面端原有前瞻/后顾断言。
*   **Reason for Rejection**: 采用纯 Dart AOT 统一双端界面、规则与轻量几何后处理，避免四语言编译链负担。

### Alternative F: 原生层用 NDK / CMake 自编译 C++ `libpii_native`（集成 `RapidOCR C++` + `opencv-mobile`）
*   **Pros**: 可直接复用上游 C++ 轮廓与透视代码。
*   **Cons**: 移动仓与 CI 需长期维护 NDK/CMake 交叉编译链，APK 额外增重 `2.5–3.5 MB`，且上游依赖升级易破坏 16 KB 对齐。
*   **Reason for Rejection**: 采用官方预编译 `16 KB` 对齐的 `onnxruntime-android` + 原生原地透视裁剪/argmax + 共享纯 Dart 几何后处理，并由 Phase 0 22 份语料门禁兜底。

### Alternative G: 移动端捆绑 `PDFium` 原生库提取电子 PDF 字符坐标
*   **Pros**: 纯电子 PDF 提字耗时更低。
*   **Cons**: 单架构 `libpdfium.so` 未压缩增重 `12–18 MB`（压缩后 `6–8 MB`），而输出已定为 200 DPI 纯图像 PDF；Android `PdfRenderer` 与 iOS `PDFKit` 为 0 MB 体积系统自带能力。
*   **Reason for Rejection**: 砍掉 `PDFium` 守住 `38–52 MB` 预期体积预算（硬上限 `≤ 65 MB`）。

### Alternative H: 使用 Android `PdfDocument.Canvas.drawBitmap()` 生成输出 PDF
*   **Pros**: 调用系统内置类，免写 PDF 封装逻辑。
*   **Cons**: 按 Flate 裸位图写入导致单页膨胀至 `3–8 MB/页`（超出预算 10 倍）。
*   **Reason for Rejection**: 改用 `< 50 KB` 纯 Dart 流式 JPEG-in-PDF 写入器直嵌 `/DCTDecode` 流，稳守 `200–400 KB/页` 与零元数据。

### Alternative I: Phase 1 全量移植桌面倾斜手写 OBB 射线与自动壁纸像素分类器
*   **Pros**: 极端倾斜手写与花色壁纸聊天截图可尝试全自动覆盖。
*   **Cons**: 移植调试成本高且小屏误涂反而增加移除负担；移动端每份文件均经过交互画布。
*   **Reason for Rejection**: Phase 1 聚焦高精准核心检测集配自动/可撤销「聊天模式」，边缘倾斜手写由画布手动框选补涂兜底。

### Alternative J: Phase 1 同步改造桌面端 v1.2 仓库共享 `policy_spec.json` 与 `.piivault`
*   **Pros**: 首版实现桌面与手机词库直接互导。
*   **Cons**: 桌面端 v1.2 已完成全量验收，强改桌面仓会引入不必要回归风险。
*   **Reason for Rejection**: 桌面端 v1.2 保持零改动，移动仓以独立 Tier A/B 黄金测试集对齐基线，词库跨端互通延至 v0.2。

### Alternative K: 移动端沿用桌面词干清洗命名 `<cleaned>_TM.<ext>`
*   **Pros**: 保留部分原文件名词干。
*   **Cons**: 手机输入多为 `IMG_` 或无名 `content://` URI，词干清洗无收益且存在未入词库陌生人名侧漏风险。
*   **Reason for Rejection**: 统一采用固定零明文时间戳模板 `TM_YYYYMMDD_HHMMSS.<ext>`。

### Alternative L: 采用 `Apache-2.0` 或沿用 `AGPL-3.0-only`
*   **Pros**: `Apache-2.0` 合规最简；`AGPL-3.0-only` 防闭源最严。
*   **Cons**: `AGPL-3.0-only` 阻断 iOS App Store 上架；`Apache-2.0` 无法要求修改本仓源码的衍生 App 保持开源。
*   **Reason for Rejection**: 选定文件级弱著佐权协议 `MPL-2.0`，兼顾双端商店上架与核心源码开源约束。

--------------------------------------------------------------------------------

## Non-Functional Requirements

*   **Security & Privacy**：
    *   Release APK 清单移除 `INTERNET` 与 `ACCESS_NETWORK_STATE`，CI 权限白名单门禁断言 v0.1 零网络/零相机/零存储权限。
    *   输入原图全程零明文落盘（只读 FD、不可 `seek` PDF 走 `Os.memfd_create`、不可 `seek` 图片走 `≤ 25 MB` 内存缓冲）；`MainActivity` 全局常驻 `FLAG_SECURE`。
    *   词库强制 `android:allowBackup="false"` 与 `data_extraction_rules.xml` 全排除，Keystore 包装 DEK 不绑定生物识别变更，每次写盘刷新随机 `dek_iv`，解密异常 Fail-Closed 阻断。
    *   v0.1 不落盘任务级日志，Release 禁用 `debugPrint` 与 ORT 非致命日志；输出文件名固定 `TM_YYYYMMDD_HHMMSS.<ext>`；内置 `MPL-2.0` 许可与 Release Tag 源码链接。
*   **Performance & Footprint**：
    *   Android `arm64-v8a` Release APK 预期 `38–52 MB`、硬上限 `≤ 65 MB`；全部 `.so` 满足 ELF 16 KB 与 `zipalign -c -P 16 4` 对齐。
    *   Snapdragon 778G / 7 Gen 2 或同级 ARM64 机型 12 MP（`3000×4000`）单图本地推理 `≤ 3.0 s`；15 屏长图（`1080×27000`）与 20 页 PDF 预览画布常驻内存 `< 30 MB`、单纹理切片 `≤ 2048 px`；流式长图 PNG 导出与流式 PDF 封装内存 `< 15 MB`；重建纯图 PDF 体积 `200–400 KB/页`；硬配额 `50 MB / 64 MP / 30 页 PDF / 9 份批量`。
*   **Rollout & Rollback**：
    *   GitHub Actions 锁定精确版本（Flutter / AGP `>= 8.5.1` / Gradle / Maven 依赖零 `+` 通配符）公开可复现构建签名 APK 与 `SHA256SUMS.txt`；严格保管发布签名密钥与单调递增 `versionCode`。
    *   `vault.enc` 带 `schema_version: 1` 仅向下兼容演进；模型解压目录按 `sha256(manifest.json)` 前 8 位命名空间原子切换并自动清理旧目录。

## Risks & Mitigations

| 风险项 | 影响 | 缓解措施 |
| :--- | :--- | :--- |
| 纯 Dart DBNet OBB 外扩在极端倾斜小字上与桌面 `RapidOCR` 存在偏差 | 倾斜小字召回下降 | Phase 0 首位 Go/No-Go 门禁跑 22 类退化语料（强格式 100% 召回、IoU `≥ 0.90`）；不达标即切 `< 50 KB` 纯 C `clipper2` FFI 逃生舱 |
| 国产 ROM 对未备案侧载签名 APK 弹出安全警告 | 影响普通用户信任 | v0.1 零危险权限 + 公开 CI 构建日志 + `SHA256SUMS.txt` + 设置页「系统权限核验指南」 |
| 目标 AI 应用未注册 `ACTION_SEND` 或异步慢速读取 `FileProvider` URI | 分享中断或上传空文件 | 提供「分享 / 复制图片 / 保存到本地」三出口；导出后保持会话存活可随时改走复制；缓存采用 `≥ 5 分钟` 宽限 + 5 会话 / 100 MB 有界同步清扫 |
| 第三方 App 传入不可 `seek` 一次性管道流或无白底透明 PDF | 重读失败或输出全黑页 | PDF 走 `Os.memfd_create` 纯内存匿名 FD，图片走 `≤ 25 MB` 内存缓冲；`PdfRenderer` 渲染前强制 `bitmap.eraseColor(Color.WHITE)` |
| 传递依赖悄悄混入网络/存储权限或 4 KB 对齐 `.so` | 破坏零权限承诺或 Android 15 闪退 | Release Manifest 显式移除网络权限；CI 执行权限白名单 + 纯 Python ELF64 + `zipalign -c -P 16 4` 阻断门禁 |

## Additional Resources

*   移动端概念简报 RFC：[docs/designs/pii-redactor-mobile-rfc.md](./pii-redactor-mobile-rfc.md)
*   移动端概念简报基线：[concepts_brief_mobile.md](../../concepts_brief_mobile.md)
*   桌面端基线设计：[docs/designs/pii-redactor.md](./pii-redactor.md)、[docs/designs/pii-redactor-v1.1.md](./pii-redactor-v1.1.md)、[docs/designs/pii-redactor-v1.2-installer.md](./pii-redactor-v1.2-installer.md)

## Future Improvements

*   **v0.2 隐私增强与可观测性**：
    *   内置 `CameraX` 隐私拍照页（`PlatformView (PreviewView)`，先按 `image.imageInfo.rotationDegrees` 旋正像素再剥离 EXIF，绝不写 `DCIM/`，拒授权限降级提示）；
    *   独立 `.piivault` v1 便携加密备份/恢复（锁定 `pointycastle`，`scrypt N=32768, r=8, p=1` 后台 Isolate 执行，确定性管道分隔 ASCII AAD，SAF `ACTION_CREATE_DOCUMENT` 导出）与可选生物识别/口令 UI 锁（含忘记口令二次确认重置）及桌面端 v1.2.x 词库互通；
    *   按需补充 Android API 30+ `ApplicationExitInfo` 崩溃原因采集（严禁记录 `description` 原文，仅值域白名单 JSON 导出）。
*   **Phase 2 iOS 客户端与 `< 30 MB` Swift Share Extension**：复用 `Flutter / Dart AOT` 核心与 `RuntimePaths`（映射 `App Group`），对接 `onnxruntime-objc`、`PDFKit`（含纯电子页原生文本快路径）、`ImageIO` 与 `Keychain`，上架 Apple App Store。
*   **电子 PDF 原生文本快路径（Android 15 `SdkExtensions >= 13` / iOS `PDFKit`）**：对纯电子无嵌入大图页面跳过光栅 OCR，单页提字降至 `< 20 ms`（输出仍为纯图 PDF）。
*   **F-Droid 可复现构建收录与按需补齐倾斜手写 OBB / 印章检测**。

--------------------------------------------------------------------------------

## Detailed Implementation Plan

### Execution Phases & Gate Ordering

为避免大范围返工，独立仓 `D:\Projects\pii-redactor-mobile/` 按以下两阶段严格顺序推进：
1.  **Phase 0（技术探针门禁，1–2 天）**：先落地最小 Android 工程壳、`assets/models/manifest.json`、`fetch_models.py`、`verify_apk_gates.py`、`OrtInferenceManager.kt` 与纯 Dart `dbnet_postproc.dart` / `ctc_decoder.dart` / `yunet_postproc.dart`；实测 **① Release APK 体积 `≤ 65 MB` 与 `16 KB`（ELF + ZIP）全绿、② 12 MP 单图 XNNPACK 耗时 `≤ 3.0 s`、③ 22 类退化语料强格式 100% 召回与 IoU `≥ 0.90`**。全部通过后方进入 v0.1 全量开发；若 ③ 不达标立即启用 `< 50 KB` `clipper2` FFI 逃生舱。
2.  **Phase 1（v0.1 零危险权限核心闭环）**：按「桥接与核心规则 → 导出与词库 → 防误删画布 UI → CI 与真机 Tier B 验收」顺序完成全部 19 组目标文件；既有桌面仓库 `D:\Projects\pii-redactor/` 保持零改动。

### Target Files to Create/Modify（v0.1 精简至 19 组）

#### 1. `LICENSE`, `THIRD_PARTY_LICENSES.txt`, `.gitignore`, `analysis_options.yaml` & `README.md` (Create)
*   **Scope**: 开源合规、仓库卫生与用户核验指南。
*   **Changes**: `LICENSE` 写入官方 `MPL-2.0`；`THIRD_PARTY_LICENSES.txt` 列出 Flutter、Microsoft `onnxruntime-android`、`zxing-cpp`、`PP-OCRv4`、`YuNet` 协议并打入资产；`.gitignore` 屏蔽 `*.jks`/`*.keystore`/`key.properties`/`samples/`/`assets/models/*.onnx`；`analysis_options.yaml` 启用严格 Dart 类型分析；`README.md` 说明独立构建、`SHA256SUMS.txt` 校验与系统设置零权限核验路径。

#### 2. `pubspec.yaml` & `assets/models/manifest.json` (Create)
*   **Scope**: 零联网纯离线依赖锁定与模型校验契约。
*   **Changes**:
    *   `pubspec.yaml` 锁定精确 Flutter SDK 约束、`dev_dependencies: pigeon`（构建期代码生成）、`flutter_lints`、`test`、`integration_test`，**严禁引入任何网络请求、加密冗余库或遥测包**；注册 `LICENSE`、`THIRD_PARTY_LICENSES.txt` 与 `assets/models/`。
    *   `assets/models/manifest.json` 内联固定 Schema：
        ```json
        {
          "schema_version": 1,
          "models": [
            { "name": "ch_PP-OCRv4_det_infer.onnx", "sha256": "<64-hex>", "bytes": 0 },
            { "name": "ch_PP-OCRv4_rec_infer.onnx", "sha256": "<64-hex>", "bytes": 0 },
            { "name": "ch_ppocr_mobile_v2.0_cls_infer.onnx", "sha256": "<64-hex>", "bytes": 0 },
            { "name": "ppocr_keys_v1.txt", "sha256": "<64-hex>", "bytes": 0 },
            { "name": "face_detection_yunet_2023mar.onnx", "sha256": "<64-hex>", "bytes": 0 }
          ]
        }
        ```

#### 3. `pigeons/native_bridge.dart` & `lib/bridge/native_bridge.dart` (Create)
*   **Scope**: `Pigeon` 强类型粗粒度跨端契约与测试替身。
*   **Changes**: 定义 ≤ 12 个粗粒度异步宿主方法与无明文 `PlatformException(code)` 映射：
    *   **路径与输入**：`getRuntimePaths()`、`pickMediaSources(allowMultiple)`、`consumePendingShareHandles()`（配合主 Isolate `EventChannel` 热启动流）、`probeMediaHeader(sourceHandle)`、`disposeSourceHandle(sourceHandle)`；
    *   **帧解码与原地推理**：`decodeInferenceFrame(sourceHandle, spec) -> FrameInfo(frameHandle, w, h)`、`runOcrDet(frameHandle) -> DetProbMap`、`cropAndRunOcrClsRec(frameHandle, quads) -> List<RecTokenRaw>`（原生原地透视裁剪 + 竖排旋转 + `cls` + `rec` 原地 `argmax`）、`runYunetFace(frameHandle) -> List<Float32List>`、`scanBarcodes(frameHandle) -> List<NormalizedPolygon>`、`releaseFrame(frameHandle)`；
    *   **预览与导出**：`decodePreviewTile(sourceHandle, spec) -> Uint8List`、`commitImageBurnIn(sourceHandle, masks, outPath)`、`renderBurnedTileRgb(sourceHandle, tileSpec, masks) -> Uint8List`（供超长图流式 PNG）、`renderPdfPageJpegWithMasks(sourceHandle, pageIndex, masks, maxDpi, quality) -> PageJpegResult`；
    *   **词库与三出口**：`loadEncryptedVaultJson()` / `saveEncryptedVaultJson(json)`、`shareExportFiles(paths, mimeType)`、`copyImageSensitive(path)`、`saveToPublicStorage(path, mimeType)`、`sweepExpiredCache(activeSessionId, forceAll)`。
    *   同步提供 `FakeNativeHostBridge` 供桌面无 NDK 单测与 Widget 测试使用。

#### 4. `lib/core/types.dart`, `lib/core/runtime_paths.dart` & `lib/core/policy_constants.dart` (Create)
*   **Scope**: 领域模型、3 目录路径注入与集中策略常量。
*   **Changes**:
    *   `runtime_paths.dart`：`RuntimePaths(modelsDir, dataDir, cacheDir)` 不可变 3 字段宿主注入。
    *   `types.dart`：`NormalizedPoint`、`NormalizedPolygon`、`MaskSource`（7 项：`regex`/`wordlist`/`formAnchor`/`chatUi`/`face`/`barcode`/`manual`）、`MaskRegion`、`ReviewReason`（4 项）、`SuspectRegion`、`RedactionMode`（`auto`/`chat`/`document`）、10 项 `ErrorCode` 枚举、`RedactionException`、`SessionState` 与 `RedactionSession -> DocumentEntry -> PageEntry` 层次模型。
    *   `policy_constants.dart`：硬配额（`maxFileBytes = 50MB`、`maxMemoryPipeImageBytes = 25MB`、`maxImagePixels = 64MP`、`maxLongEdgePx = 32000`、`maxPdfPages = 30`、`maxBatchFiles = 9`）、推理与导出参数（`standardInferenceMaxSide = 2240`、`exportMaxLongEdge = 4096`、`pdfMaxPagePixels = 12MP`、`pdfMaxPageSide = 4096`、`tileMaxHeight = 2048`、`tileOverlap = 256`、`pdfRasterDpi = 200`、`pdfJpegQuality = 82`、`jpegExportQuality = 90`）、风险阈值（`headerYRatio = 0.28`、`headerOcrConfMin = 0.70`、`pageLowConfThreshold = 0.65`、`pageLowConfRatioMax = 0.20`、`yunetScoreThresh = 0.75`）、缓存参数（`exportRingBufferMax = 5`、`exportCacheMaxBytes = 100MB`、`exportGraceMinutes = 5`）、表单锚点与聊天布局比例（`0.06..0.23*W` 等）。

#### 5. `lib/core/inference_postproc/{dbnet_postproc,ctc_decoder,yunet_postproc}.dart` (Create)
*   **Scope**: 共享纯 Dart 几何、CTC 与人脸张量后处理（Phase 0 核心）。
*   **Changes**:
    *   `dbnet_postproc.dart`：对原生返回的量化概率图执行二值化（`0.3`）、8 连通域外轮廓提取、Andrew 单调链凸包、旋转卡壳最小外接 OBB、正交双轴外扩 `d = area * 1.5 / perimeter`（过滤均值 `<0.6`、短边 `<3 px`）与左上起顺时针 4 点排序。
    *   `ctc_decoder.dart`：消费原生 `argmax` 输出的 `tokenIds + maxProbs`，按 `idx==0` blank、`1..N` 查 `ppocr_keys_v1.txt`、`N+1` 空格符执行贪婪去重并按时间步插值生成 `charBoxesPx`。
    *   `yunet_postproc.dart`：解码 12 路多尺度张量（`score = sqrt(cls * obj)`），执行 `score >= 0.75` 与 `nms <= 0.3` 过滤，还原归一化 `[0.0, 1.0]` 人脸框。

#### 6. `lib/core/detectors/{regex_detector,wordlist_detector,form_anchor_detector,chat_layout_detector}.dart` (Create)
*   **Scope**: 严格对齐桌面基线的 Phase 1 核心检测器。
*   **Changes**: 实现含跨 Token 合并与空格/连字符回映的 6 类强正则（16–19 位银行卡含全同排除）+ 上下文标签 PII；最长优先词库与白名单扣除；含 Stage A 单 Token 冒号切分、左侧汉字语境门控与纯检验数值截断的轴对齐表单锚点检测（停用表头词无 `0.80` 门控）；对齐 `0.06..0.23*W` 顶栏、左右头像列、底部输入栏保护及无相机 EXIF 截屏自动激活的聊天布局检测器。

#### 7. `lib/core/{box_normalizer,tiler_merger,filename_generator}.dart` (Create)
*   **Scope**: 归一化合并、长图切片去重、4 类风险评估与零明文命名。
*   **Changes**: `box_normalizer.dart` 统一合并 6 类自动框与手动框（含 `padPx = 3`）；`tiler_merger.dart` 执行 `256 px` 重叠区 `IoU >= 0.55` 去重并按 4 类风险表输出 `SuspectRegion`；`filename_generator.dart` 输出 `TM_YYYYMMDD_HHMMSS.<ext>`（批量/同秒冲突追加 `_01`/`_02`）。

#### 8. `lib/core/export/{pdf_image_writer,streaming_png_encoder}.dart` (Create)
*   **Scope**: O(1) 内存流式纯图 PDF 写入器与超长图流式 PNG 编码器。
*   **Changes**: `pdf_image_writer.dart` 执行 JPEG 白名单段清洗（仅留解码必需段），逐页直写 `RandomAccessFile` 并按原始 `pageWidthPt/pageHeightPt` 写 `MediaBox`，尾部生成 `Pages`、`Catalog` 与 20 字节定长 `xref`（零 `/Info`/`/Metadata`）；`streaming_png_encoder.dart` 逐片压缩 RGB 扫描线为无元数据 `IDAT` 流，保障 15–30 屏长图导出常驻内存 `< 15 MB`。

#### 9. `lib/core/vault/vault_repository.dart` (Create)
*   **Scope**: 本地加密词库仓储（委托原生 Keystore 加解密）。
*   **Changes**: 管理敏感词/白名单双表切词（`\n , ， ; ； 、` 保留词内空格，`custom_words` `min_len = 2`，`allowlist` `min_len = 1`）、去重合并及 `ERR_VAULT_DECRYPT_FAILED` Fail-Closed 拦截与显式重置。

#### 10. `lib/core/{pipeline_isolate,session_controller}.dart` (Create)
*   **Scope**: 后台推理 Isolate（含 `BackgroundIsolateBinaryMessenger`）与会话状态机。
*   **Changes**: `pipeline_isolate.dart` 首行初始化 `BackgroundIsolateBinaryMessenger.ensureInitialized(rootIsolateToken)`，支持第 1 页优先出图 + 其余页后台流式/点击插队 + 每片/每页取消位检查；`session_controller.dart` 实现修正后的状态机（`EXPORTED <--> EDITING`、批次单件隔离、模式切换保留手动框与已移除记录、`dispose()` 立即清空内存 `OcrTextToken` 引用与释放原生句柄）。

#### 11. `lib/main.dart`, `lib/ui/theme.dart` & `lib/ui/home_screen.dart` (Create)
*   **Scope**: 应用入口、方案 A 暖矿石主题/动效 Token、生命周期钩子与主界面。
*   **Changes**: `theme.dart` 固化方案 A（Warm Mineral × Swiss Minimalism）全部色板、圆角、矢量图标（Logo C，零 Emoji）与共享弹簧/快出慢进动效曲线（自动响应 `MediaQuery.disableAnimations`）；`main.dart` 在 Release 模式静默 `debugPrint`、监听 `AppLifecycleListener`（切后台隐藏词库明文、前台恢复清理过期导出缓存）并接收冷/热启动 `ACTION_SEND` 流；`home_screen.dart` 提供零权限状态徽章、「选取图片 / PDF」「加密词库」「零权限验真/设置」入口及零明文错误码提示。

#### 12. `lib/ui/canvas/{redaction_preview_screen,virtualized_mask_canvas}.dart` (Create)
*   **Scope**: 虚拟化防误删交互画布与三出口栏。
*   **Changes**: 适配 Android 15 Edge-to-Edge `SafeArea`；常规图加载 `≤ 2048 px` 代理纹理，长图按 `≤ 2048 px` 虚拟切片（GPU 缓存最多 3 片）；显式「浏览/缩放」与「涂黑画笔」模式切换、75% 半透明碳黑着色与类别标签、二级移除浮层（仅文本类遮罩显示「加入白名单」）、撤销/重做、按住对比、0 命中温和提示条、自动聊天模式一键 `[切回文档]`、琥珀色高风险高亮与 `[跳转核对]`、导出前未核对高风险 1 步确认条、带风险角标的页码/批次缩略条及「分享 / 复制图片 / 保存到本地」三出口栏。

#### 13. `lib/ui/{vault/vault_screen,settings/settings_screen}.dart` (Create)
*   **Scope**: 加密词库页与设置/开源许可页。
*   **Changes**: `vault_screen.dart` 提供敏感词/白名单双标签页、默认掩码展示、强制禁用 `enableIMEPersonalizedLearning`/`enableSuggestions`/`autocorrect` 的输入框与 `ERR_VAULT_DECRYPT_FAILED` 拦截重置弹窗；`settings_screen.dart` 提供「临时缓存（N 份）— 立即清空」、「系统零权限核验指南」卡片与「关于与开源许可」页（展示 `MPL-2.0`、`THIRD_PARTY_LICENSES.txt` 与 Release Tag 公开源码链接）。

#### 14. `android/app/build.gradle.kts` & `android/gradle.properties` (Create)
*   **Scope**: Android 精确依赖锁定、ABI 与 `16 KB` 页对齐构建配置。
*   **Changes**: 锁定精确版本 AGP（`>= 8.5.1`）、Gradle（`>= 8.7`）、`minSdk = 29`、`targetSdk = 35`、`abiFilters = setOf("arm64-v8a")`、`packaging.jniLibs.useLegacyPackaging = false`；**无 `+` 通配符**锁定 `com.microsoft.onnxruntime:onnxruntime-android:1.23.2`、`io.github.zxing-cpp:android:3.0.2`、`androidx.exifinterface:exifinterface:1.3.7`；签名策略：CI 缺签名环境变量硬失败，本地无 `key.properties` 允许 debug 签名并打印明确警告。

#### 15. `android/app/src/{main,release}/AndroidManifest.xml` & `res/xml/{file_paths,backup_rules,data_extraction_rules}.xml` (Create)
*   **Scope**: 零权限清单、`FileProvider` 与备份全排除。
*   **Changes**: 主清单声明 `ACTION_SEND` / `ACTION_SEND_MULTIPLE`（`image/*` 与 `application/pdf`）、`FileProvider`（`authorities="${applicationId}.fileprovider"`、`exported="false"`、`grantUriPermissions="true"`，仅暴露 `cache-path name="exports" path="exports/"`）、强制 `android:allowBackup="false"` 与全排除规则、**不申请任何网络、相机或存储权限**；Release 清单显式 `tools:node="remove"` 移除 `INTERNET` 与 `ACCESS_NETWORK_STATE`。

#### 16. `android/app/src/main/kotlin/com/potongyou/piiredactor/{MainActivity,NativeBridgePlugin}.kt` (Create)
*   **Scope**: 全局 `FLAG_SECURE`、零落盘输入、三出口与有界缓存清理。
*   **Changes**: `MainActivity` 全局常驻 `FLAG_SECURE`；`NativeBridgePlugin` 绑定后台 `TaskQueue` / `CoroutineDispatcher`；输入优先持只读 `ParcelFileDescriptor`（复用 `dup()` + `lseek(0)`），不可 `seek` PDF 走 `Os.memfd_create`（`≤ 50 MB`），不可 `seek` 图片走 `≤ 25 MB` 内存缓冲；实现 `FileProvider` 分享（`EXTRA_EXCLUDE_COMPONENTS` 排除自身）、`ClipData.newUri` + `EXTRA_IS_SENSITIVE` 复制、Scoped Storage `MediaStore` 保存，以及有界缓存同步清理（主动清空时同步清除归属本应用的剪贴板 URI）。

#### 17. `android/app/src/main/kotlin/com/potongyou/piiredactor/{OrtInferenceManager,MediaCodecBridge,VaultKeystoreBridge}.kt` (Create)
*   **Scope**: 原生帧池推理、零体积 OS 解码与硬件 Keystore 词库加解密。
*   **Changes**:
    *   `OrtInferenceManager.kt`：`OrtEnvironment.getEnvironment(OrtLoggingLevel.ORT_LOGGING_LEVEL_FATAL)`、按 `sha256(manifest.json)` 前 8 位原子解压模型、XNNPACK `SessionOptions.addXnnpack(mapOf("intra_op_num_threads" to ...))`、维护 `frameHandle` 原生帧池、原地 `Matrix.setPolyToPoly` 透视裁剪 + 竖排旋转 + `rec` 10 行 `argmax`、封装 `zxing-cpp` 灰度条码扫描；
    *   `MediaCodecBridge.kt`：`ExifInterface` 方向探测 + `ImageDecoder`（含 `setCrop(Rect)` 旋正切片）与安全受限的 `BitmapRegionDecoder`、`PdfRenderer` 渲染前强制 `bitmap.eraseColor(Color.WHITE)` 与单页像素上限动态 DPI；
    *   `VaultKeystoreBridge.kt`：在 `AndroidKeyStore` 中创建 `pii_vault_kek_v1`（`AES/GCM/NoPadding`，`setUserAuthenticationRequired(false)`），实现 `vault.enc` 精确 JSON Schema 原子读写、每次写入刷新随机 `dek_iv` 与内存 DEK 清零。

#### 18. `scripts/{fetch_models,verify_apk_gates,run_tier_b_device_test}.py` & `.github/workflows/release-android.yml` (Create)
*   **Scope**: 离线模型拉取、APK 硬门禁、真机宿主测试驱动与可复现 CI。
*   **Changes**:
    *   `fetch_models.py`：支持 `--local-zip <path>` 离线导入或从新仓 `assets-models-v1` Release Tag 拉取 `models-v1.zip`，强校验 5 个文件 SHA-256；
    *   `verify_apk_gates.py`：自动定位 `$ANDROID_HOME/build-tools/*/aapt2` 与 `zipalign`，执行 ① `aapt2 dump permissions` 权限白名单断言；② `aapt2 dump xmltree` 校验 `allowBackup=false`；③ 纯 Python `struct` 校验全部 `.so` ELF64 `PT_LOAD` `p_align >= 16384` + `zipalign -c -P 16 4`；④ APK 体积 `≤ 65 MB`；⑤ 校验 `assets/flutter_assets/` 内 `LICENSE`/`THIRD_PARTY_LICENSES.txt` 与 5 个模型哈希；
    *   `run_tier_b_device_test.py`：宿主侧清空 `adb logcat -c` → 切飞行模式（API 30+ `cmd connectivity airplane-mode enable`，API 29 回退 `settings put global airplane_mode_on 1`）→ 以 `--profile` 驱动运行 `integration_test` → 宿主拉取 `adb logcat -d` 审计 `AC-4` 零明文（含原始文件名与 URI 反查）；
    *   `release-android.yml`：Ubuntu Runner 锁定精确 Flutter / JDK 17 / Android SDK（无需安装数百 MB NDK），执行拉模型、格式化、静态分析、Tier A 单测与覆盖率门禁、签名构建、`verify_apk_gates.py` 与 `SHA256SUMS.txt` 发布。

#### 19. `test/{fixtures/tier_a_golden.json,*_test.dart}` & `integration_test/{corpus_factory,e2e_acceptance_test}.dart` (Create)
*   **Scope**: Tier A 纯 Dart 离线单测/Widget 测试 + Tier B 飞行模式真机验收（`AC-1` ~ `AC-6`）。
*   **Changes**:
    *   Tier A 独立存放合成黄金夹具 `test/fixtures/tier_a_golden.json`（不跨仓读桌面目录），覆盖 DBNet/CTC/YuNet 数学断言、流式 `PdfImageWriter` 与流式 PNG 编码器二进制零元数据断言、三大检测器桌面逻辑对齐、硬配额与状态机、词库 Fail-Closed 及基于 `FakeNativeHostBridge` 的画布手势防误删 Widget 测试。
    *   Tier B `corpus_factory.dart` 动态合成 22 类退化移动语料（含无白底透明电子 PDF、15 屏 `1080×27000` 长截图、20 页混合 PDF、旋转 EXIF 图与 1 份故意漏涂负例），全链路验证 `AC-1` ~ `AC-6`：

| 验收项 | 量化通过标准（对齐桌面基线并覆盖移动端红线） |
| :--- | :--- |
| **AC-1** | 强格式 PII 与条码/二维码召回 `100%`；表单锚点、词库、人脸、聊天模式核心框覆盖率 `≥ 95%` |
| **AC-2** | 输出图片零 EXIF/XMP/ICC/IPTC/PNG 文本块；输出 PDF 零文本流/书签/`/Info`/`/Metadata` 且透明底页呈白底；文件名严格符合 `TM_YYYYMMDD_HHMMSS.<ext>` |
| **AC-3** | 加密 PDF / 损坏图 / 动画图 / 超 30 页 / 超 50 MB / 损坏词库 100% 触发对应 `ErrorCode` Fail-Closed 拦截 |
| **AC-4** | 宿主拉取的 `adb logcat -d` 对测试集全部原始 PII、词库词、原始 `DISPLAY_NAME` 与 `content://` URI 命中为 `0` |
| **AC-5** | 飞行模式 `--profile` 实测：12 MP 单图 `≤ 3.0 s`，15 屏长截图与 20 页 PDF 预览画布常驻 `< 30 MB` 且导出零 OOM |
| **AC-6** | 受保护非敏感区域（体检数值、作业题干、聊天正文）误涂（单框重叠 `> 0.15`）占比 `≤ 5%`，且二级移除 100% 可恢复 |

### Verification Plan

*   **Phase 0 & Release Build**：
    ```text
    python3 scripts/fetch_models.py --local-zip <path_or_default> && flutter pub get && dart run pigeon --input pigeons/native_bridge.dart && flutter build apk --release --target-platform android-arm64
    ```
    退出码必须为 `0`，产出 `build/app/outputs/flutter-apk/app-release.apk`。
*   **Static Analysis & Linting**：
    ```text
    dart format --output=none --set-exit-if-changed lib test integration_test
    flutter analyze --fatal-infos --fatal-warnings
    ```
    返回 `0` 警告、`0` 错误。
*   **Unit & Widget Tests（Tier A）与行覆盖率门禁**：
    ```text
    flutter test --coverage
    python3 scripts/check_lcov_threshold.py coverage/lcov.info --include lib/core/ --min-line-rate 0.85
    ```
    全部单测与 Widget 测试 100% 通过，`lib/core/` 行覆盖率 `≥ 85%`。
*   **APK Security, Footprint & `16 KB` Alignment Gate**：
    ```text
    python3 scripts/verify_apk_gates.py build/app/outputs/flutter-apk/app-release.apk
    ```
    退出码必须为 `0`（零危险权限白名单、`allowBackup=false`、ELF64 + `zipalign -c -P 16 4` 全绿、APK `≤ 65 MB`、`MPL-2.0` 与 5 模型哈希完整）。
*   **Air-Gapped On-Device E2E Acceptance（Tier B：`AC-1` ~ `AC-6`）**：
    ```text
    python3 scripts/run_tier_b_device_test.py --device <arm64_device> --mode profile
    ```
    飞行模式下 22/22 合成语料 + 1 份负例审计全部通过 `AC-1` ~ `AC-6` 断言，且在主流国产 ROM 真机完成 5 条 CUJ 手工验收。

--------------------------------------------------------------------------------

*Drafted & Resolved with EGM*
