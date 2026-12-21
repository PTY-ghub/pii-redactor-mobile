# pii-redactor-mobile — 跨端离线隐私脱敏移动端（Android 先行 + iOS 共享底座）概念简报

* **Author:** potongyou
* **Date:** 2026-12-14
* **Status:** Finalized（7/7 Goldfish 压力测试 + 全部开放议题已拍板收口；正式设计 [docs/designs/pii-redactor-mobile.md](docs/designs/pii-redactor-mobile.md) 已完成 8/8 EGM 评审并定稿 `Approved`，其中开源协议锁定 `MPL-2.0`，OCR 后处理演进为「官方 16 KB 对齐 `onnxruntime-android` + 原生原地透视裁剪/`argmax` + 纯 Dart 轻量几何后处理（Phase 0 门禁兜底）」，且 v0.1 收敛为零危险权限最小闭环）
* **Baseline:** 桌面端 v1.2.0 Approved（`D:\Projects\pii-redactor\concepts_brief.md`、`concepts_brief_v1.1.md` 与 `docs/designs/` 均保持不动）
* **目标独立仓库:** `D:\Projects\pii-redactor-mobile`（与桌面仓 `AGPL-3.0-only` 物理隔离，正式锁定兼容 Apple App Store 的 `MPL-2.0` 协议）
* **评审状态:** 7/7 Goldfish 视角完成

| Reviewer Lens | Agent | Status |
| :--- | :--- | :--- |
| 架构与资源预算 | `egm-design` | completed |
| 观测性、零明文审计与排障 | `egm-codebase-details` | completed |
| 极简与 YAGNI 反方质询 | `egm-zoom-out` | completed |
| 交互体验与开发者易用性 | `egm-comprehension` | completed |
| 迁移兼容与发布安全 | `egm-implementation-readiness` | completed |
| 长期技术债与可维护性 | `egm-structural` | completed |
| TRIZ 矛盾消解 | `egm-inventive-catalyst` | completed |

---

## Overview

`pii-redactor-mobile` 是面向个人手机用户的全离线隐私脱敏客户端，与现有 Windows 桌面端 `pii-redactor` v1.2.0 形成姊妹项目。目标是在用户把体检单、医院门诊单、检查报告、合同扫描件、银行/缴费凭证、微信/IM 聊天长截图、孩子作业与证件发给手机端 AI 应用（豆包、Kimi、ChatGPT、Claude 等）或即时通讯软件之前，在本地自动完成敏感信息识别、不可逆纯黑涂黑、元数据清零与零明文命名处理。

项目分两阶段交付：第一阶段以个人开源身份直接发布 **Android `arm64-v8a` 直装 APK**（GitHub Releases 分发，APK 体积预算 `45–65 MB`，中低端手机常规单图本地推理目标 `1.5–3 s`），在 `AndroidManifest.xml` 中彻底移除 `android.permission.INTERNET` 权限以自证纯离线；第二阶段复用同一跨端底座扩展 **iOS 版本**。

技术栈锁定为**路线 A（Flutter / Dart 跨端一体 + 现成原生离线识别组件，Phase 1 不引入 Rust）**：界面、手绘遮罩画布、脱敏判断与几何规则、零明文审计门禁以及纯图像 PDF 封装器全部使用 Flutter 的 Dart AOT（Android 与 iOS 100% 共用，直接编译为双端 ARM64 原生机器码）；底层的看图认字、人脸检测、条码识别与图片/PDF 解码通过薄原生平台通道（Android Kotlin / Phase 2 iOS Swift）调用成熟的离线原生组件（`RapidOCR` 移动端 ONNX 组件 + 单例 ONNX Runtime 跑 `YuNet` + `ZXing`）与 0 MB 额外体积的系统原生解码器（Android `PdfRenderer` + `ImageDecoder` / iOS `PDFKit` + `ImageIO`）。

为隔离桌面仓因依赖 `PyMuPDF` 引入的 `AGPL-3.0-only` 协议限制（该协议与 iOS App Store 条款冲突），移动端独立建仓并完全剔除 MuPDF：PDF 输入在本地统一采用**栅格化涂黑后由纯 Dart JPEG-in-PDF 写入器重建无文本层纯图像 PDF** 的方式输出（作者已接受输出 PDF 不可框选复制文字及约 `200–400 KB/页` 的体积代价）。交互上同时支持系统「分享菜单」直入与 App 内选文件/拍照，提供开启 `FLAG_SECURE` 的压平前可编辑遮罩画布（支持二级移除误涂与手指补涂），内置硬件密钥库保护的本地加密私有词库（独立支持 `.piivault` 便携备份/恢复），输出统一采用固定零明文时间戳文件名 `TM_YYYYMMDD_HHMMSS.<ext>`，默认「脱敏并转发」仅经应用私有 `cacheDir` + `FileProvider` 临时授权流转，不自动写入系统相册或公共下载目录。

---

## Analysis

本节汇总并去重了 7 个独立 Goldfish 视角对锚定假设与桌面基线代码（`src/pii_redactor/`、`models/manifest.json`）交叉核验后的压力测试结论，并已融入作者拍板的全部最终决策。

### 1. 必须先解决的 🔴 Blocker（多视角独立命中，已全部收口）

| # | 问题 | 实证与失效模式 | 拍板方案 |
| :--- | :--- | :--- | :--- |
| **B1** | **移动端内存上限、GPU 最大纹理限制与 Phase 2 iOS Share Extension 120 MB 红线**（`design` / `structural` / `inventive-catalyst`） | 桌面单 ONNX Worker 私有工作集达 320–480 MB；手机上叠加 Flutter 引擎（60–90 MB）+ ONNX Arena（180–280 MB）+ 原图 RGBA（12 MP 约 48 MB，10 屏长图 `1080×18000` 约 78 MB，15 页 200 DPI PDF 约 230 MB）会在 4–6 GB 手机触发 LMK/Jetsam 杀进程；长图超 GPU `GL_MAX_TEXTURE_SIZE (4096–8192 px)` 导致画布黑屏/崩溃；iOS Share Extension 硬限 ~120 MB，绝对无法在扩展进程内拉起 Flutter + ONNX。 | **三流解耦 + 归一化坐标**：推理阶段逐页/逐片（`≤2048 px` 高）流式执行并输出分辨率无关的归一化 `[0.0, 1.0]` 多边形，推理完立即释放原图块与收缩 ONNX Arena；预览层仅显示降采样代理图或虚拟化垂直切片；导出时通过 Dart Isolate + 原生流桥接重读源字节流式烧死 `#000000`。**锁定 Phase 2 iOS Share Extension 契约**：仅为 `<30 MB` 纯原生 Swift 转交壳（写入 App Group 临时槽 → 唤起主 App 导入并即刻清除），绝不在扩展内跑推理。 |
| **B2** | **45–65 MB APK 体积与隐性 C++/编解码/PDF 体积陷阱**（`design` / `zoom-out` / `structural` / `inventive-catalyst`） | ① 捆绑 `PDFium` 增重 12–18 MB 未压缩，而输出已定为纯图像 PDF，投入产出比倒挂；② 引入 `libheif` 会带入 LGPL/GPL 协议风险；③ 若打包全量 `libopencv_java4.so` 会多占 15–25 MB 直接击穿预算；④ Android 原生 `PdfDocument.Canvas.drawBitmap()` 嵌 Flate 裸位图，单页 200 DPI A4 膨胀至 **3–8 MB/页**（超出 200–400 KB/页预算 10 倍）；⑤ ORT-Mobile 极简构建要求 `.ort` 扁平缓冲格式而非原始 `.onnx`。 | ① **Phase 1 砍掉 `PDFium`、`libheif` 与全量 OpenCV**：改用 0 MB 体积的系统原生解码器（Android `PdfRenderer` + `ImageDecoder`，iOS `PDFKit` + `ImageIO`）解码为正向 RGB 位图；OCR 后处理直接复用现成移动端 `RapidOCR` 原生组件（避免从零重写 DBNet/Clipper/CTC）；② **输出端弃用 `PdfDocument` 封装位图**：改用**极简纯 Dart JPEG-in-PDF 写入器**（`/DCTDecode` 品质 80–85，零 `/Info` 与 `/Metadata` 对象，代码 `<50 KB`，Android/iOS 100% 共用），严格守住 `200–400 KB/页` 与零文本流残留；③ Phase 0 先做包体积实测探针（核实 ORT/`.ort` 量化与原生插件实际体积）。 |
| **B3** | **多语言桥接复杂度分歧与正则方言冲突**（`zoom-out` / `structural` / `comprehension` / `implementation-readiness` / `inventive-catalyst`） | ① 桌面 `src/pii_redactor/detectors/regex_detector.py`（L19–28）全部 6 条核心正则均含前瞻/后顾断言 `(?<!...)`/`(?!...)`，Rust 标准 `regex` crate 编译直接报错；② 在 Flutter 内再引入 `Rust + flutter_rust_bridge` 会叠加四语言交叉编译链，且必须从零重写 `RapidOCR`（DBNet/Clipper/CTC）与 `YuNet` 图像后处理，显著拉长首版周期并放大切框漂移风险。 | **已拍板路线 A（不引入 Rust）**：Phase 1 砍掉 `Rust / flutter_rust_bridge` 与跨仓 `policy_spec.json` 改造，保持已定型的桌面 v1.2 仓库零改动。全部 Phase 1 脱敏规则层直接用 **Dart AOT** 编写（Android/iOS 100% 共用），6 条带校验和的强正则改用显式字符边界校验（线性时间、无方言隐患），并在移动仓内建立两层黄金测试集：**Tier A（`TextToken[] → RawBox[]` 确定性逻辑断言）** 与 **Tier B（图像端到端 IoU 回归）** 对齐桌面基线。 |
| **B4** | **交互式预览画布的手势冲突、盲目误删与多页/批量复核盲区**（`comprehension` / `design` / `inventive-catalyst` / `codebase-details`） | ① 单指同时承担平移、画框与单击删黑框，在密集体检单和长截图上极易误触静默暴露真 PII；② 预览直接盖死纯黑 `#000000` 导致用户看不到底下是否误涂了检验数值；③ 取消桌面 `_review_needed/` 后，多页 PDF 或 `ACTION_SEND_MULTIPLE` 多图导入易产生自动化偏见或逐页检查疲劳，漏掉后页模糊表头。 | ① **显式模式分离**：默认「浏览/缩放」模式（单指平移、双指缩放），切到显式「涂黑画笔」工具才允许手指画框；② **半透明预览 + 二级移除**：压平前显示约 75% 不透明着色遮罩 + 短类别标签（`身份证`/`人脸`/`手动`），单击选中后点浮层「移除遮罩」才取消（带撤销/重做栈），导出瞬间统一烧死 100% `#000000`；③ **保留桌面 4 类高风险信号**：在画布可疑区域绘琥珀色虚线高亮与顶部风险条（「跳转可疑处」自动居中放大），多页/多图底部提供带风险角标的页码缩略条。 |
| **B5** | **分享出口死胡同、`FileProvider` 清理竞态与原图静默落盘泄漏**（`comprehension` / `design` / `codebase-details` / `structural` / `inventive-catalyst`） | ① 部分国产 AI App（豆包/Kimi/元宝等）或微信流程不注册特定 MIME 的 `ACTION_SEND` 接收器，仅靠分享面板会卡死闭环；②「下次任务立即清空 `cacheDir`」会打断目标 App 异步上传；国产 OEM 后台查杀会使内存 15 分钟定时器永不触发；③ 常用第三方 Flutter 选图/分享插件会静默将 `content://` 原图拷贝到 `cacheDir` 落盘，系统相机 `ACTION_IMAGE_CAPTURE` 也会往 `DCIM/` 留原图。 | ① **三出口动作栏**：「分享（`EXTRA_EXCLUDE_COMPONENTS` 排除自身）」+「复制图片（单图直写剪贴板，Android 13+ 标 `EXTRA_IS_SENSITIVE`）」+「保存到本地（显式写入专用相册/文档目录）」；② **输入零落盘**：自写薄 Kotlin `ContentResolver.openInputStream` / `ParcelFileDescriptor` 桥接直读进内存，拍照采用 CameraX 直写私有内存/加密临时区绝不入 `DCIM`；③ **有界环形缓存 + `WorkManager`**：已脱敏分享产物保留最近 3–5 份且给 ≥5 分钟宽限期，靠 Android `WorkManager` 15 分钟延迟任务 + 冷启动清扫 + 手动「清空临时缓存」按钮兜底。 |
| **B6** | **本地加密词库三重数据丢失、跨端同步断层与输入法云联想泄密**（`implementation-readiness` / `comprehension` / `structural` / `codebase-details`） | ① Flutter 模板默认 `android:allowBackup="true"`，会把 `vault.enc` 备份到云端并在新机恢复，而硬件 Keystore 密钥不随备份迁移，导致启动 `AEADBadTagException` 崩溃或数据永久不可读；② Keystore 密钥若开启 `setInvalidatedByBiometricEnrollment(true)`，用户新增指纹即永久销毁词库；③ 桌面 `vault.dpapi` 绑定 Windows 账号无法在手机解密；④ 普通 `TextField` 会被第三方输入法云端学习家庭姓名与证件号；⑤ 词库解密失败若静默回退空列表会造成漏涂。 | ① 强制 `android:allowBackup="false"` 与 `dataExtractionRules` 排除词库/缓存/配置；② **存储密钥与 UI 锁解耦**：Keystore 包装本地随机 DEK 时设 `setInvalidatedByBiometricEnrollment(false)`，生物识别/密码仅控制 UI 解锁；③ 词库加载异常强制 **Fail-Closed** 阻断自动脱敏并引导恢复/重置；④ 词库输入框强制关闭 `enableIMEPersonalizedLearning`、`enableSuggestions`、`autocorrect`，默认掩码、切后台自动上锁，支持敏感词与白名单双表；⑤ **Phase 1 移动端独立实现**便携加密备份/恢复格式 `.piivault`（`scrypt` + `AES-256-GCM`，仅含 `custom_words` 与 `allowlist`，剥离本机锁哈希），不联动改动桌面端 v1.2.x。 |
| **B7** | **零 `INTERNET` 权限下的原生崩溃黑盒与 AC-4 零明文日志泄漏口**（`codebase-details`） | 禁网后无云端 Crashlytics，而 `Flutter (Dart Isolate) ↔ PlatformChannel/FFI ↔ 原生 C++ 推理（ONNX Runtime / ZXing）` 边界的原生崩溃与 Android LMK OOM 会绕过 Dart 异常捕获；同时 C++ 库默认写 `logcat`、Android `content://` 原始文件名（如 `张三_体检单.pdf`）常随插件异常栈明文打印。 | ① 内置「设置 → 导出离线诊断报告」（用户可审阅的零明文 JSON，环形缓冲最近任务），冷启动采集 Android API 30+ `ApplicationExitInfo`（捕获 `REASON_LOW_MEMORY`/`REASON_CRASH_NATIVE`/RSS）与 Dart `PlatformDispatcher.onError`/Isolate 错误钩子，记录运行时指纹（`app_version`/`ort_ep`/`VmHWM`）及画布增删统计；② 在 Dart 核心层移植桌面 `AuditLogger._assert_no_plaintext()` 作为持久化硬门禁；③ 严禁把原始 `DISPLAY_NAME` 或 `content://` 字符串写入任何日志/诊断记录，发布版禁用 `debugPrint` 并关闭 C++ INFO 日志。 |

---

### 2. 🟡 Major 与 🟢 Nit 工程约束（已锁定）

1. **移动端推理耗时达标策略（`1.5–3 s` 预算，`egm-design` / `egm-comprehension`）**
   - 对非长图（`H/W ≤ 2.5`）的**推理副本**等比缩至长边 `1920–2400 px`（单次推理，避免手机 12 MP 照片触发 2×2=4 片推理拖慢至 5–12 s），仅长截图（`H/W > 2.5`）走垂直切片，并将归一化坐标映射回全分辨率导出图。
   - ONNX Runtime 默认启用 ARM64 NEON **XNNPACK**（避开碎片化 OEM NNAPI 驱动），线程数锁定大核数（2–4，避免大小核同步拖慢），`rec` 按宽高比批量推理；多页 PDF/长图必须提供分阶段进度（`正在识别第 3/10 页`）与可响应的「取消」按钮。
2. **Phase 1 检测能力边界收敛（高精准核心 80% + 手绘画布兜底，`egm-zoom-out` / `egm-comprehension`）**
   - Phase 1 锁定以下高精准自动检测集合：`PP-OCRv4` 中文文字识别 + 6 类带校验和强正则（身份证 Mod 11-2、银行卡 Luhn、手机号、座机、邮箱、统一社会信用代码 Mod 31）+ 加密私有词库/白名单匹配 + `YuNet` 人脸检测 + `ZXing` 二维码/条码 + 轴对齐表单强锚点右侧延伸 + 显式一键「聊天模式」（顶栏与左右头像列盲涂）。
   - 预览顶栏提供 1 键模式切换（`自动` / `聊天模式` / `文档表单`）；桌面端近 920 行倾斜手写 OBB 射线与自动聊天壁纸分类器明确移出 Phase 1，边缘倾斜手写与自定义壁纸聊天截图由交互画布手绘补涂兜底。
3. **离线零权限硬门禁、模型升级隔离与侧载回滚安全（`egm-design` / `egm-implementation-readiness` / `egm-codebase-details`）**
   - Release `AndroidManifest.xml` 显式加 `<uses-permission android:name="android.permission.INTERNET" tools:node="remove" />`，CI 用 `aapt2 dump permissions` 断言零网络权限并校验 Android 15 强制的 16 KB ELF 页对齐；App 内提供「离线自检」（SHA-256 核对模型 + 合成图冒烟 + Keystore 读写环回）与「如何在系统设置核对无联网权限」说明卡片。
   - 沿用桌面 v1.2 `RuntimePaths` 路径注入契约（宿主向 Dart 核心传入 `models_dir`/`vault_path`/`cache_dir`，避免 Phase 2 iOS App Group 迁移重写接口）；模型要么直接从 APK 未压缩资产流读取，要么按 `manifest` SHA-256 分目录原子解压防升级残留旧模型；严格保管发布签名密钥与单调递增 `versionCode`（Android 禁止原位降级，配合 `.piivault` 备份兜底）。
4. **坐标单一真相源与固定零明文文件名（`egm-structural` / `egm-zoom-out` / `egm-implementation-readiness`）**
   - 像素坐标以解码边界为唯一真相源（原生 `ImageDecoder`/`PdfRenderer` 一次性按 EXIF/PDF `/Rotate` 旋正后交给 Dart 核心与画布，画布仅做纯视口矩阵变换，不重复做旋转计算）。
   - 输出文件名锁定为**固定零明文时间戳模板 `TM_YYYYMMDD_HHMMSS.<ext>`**（批量多文件追加 `_01`/`_02`），既保留 `_TM` 脱敏辨识习惯，又彻底杜绝手机相册或 `content://` 文件名中未入词库陌生人名外泄，且省去词干清洗面。

---

### 3. TRIZ 矛盾消解与理想最终结果（`egm-inventive-catalyst`）

| # | 技术矛盾 | 应用模式 | 方案要点 | 次生运维代价（Secondary Trade-offs） | 理想最终结果（IFR） |
| :--- | :--- | :--- | :--- | :--- | :--- |
| 1 | 全分辨率无损交互编辑 vs 移动内存/GPU 纹理上限与原图不落盘 | **分割（Segmentation）+ 廉价一次性件（Cheap Dispensables）** | 推理（分片流式出归一化框后即刻释放）、预览（降采样/虚拟切片代理）、导出（重读源流逐片烧死像素）三流分离 | 导出重读源 URI 增约 100–400 ms 延迟；需处理一次性 `content://` 管道的短时内存/加密缓存回退；长图需自绘虚拟切片控件 | 15 屏长图与 20 页 PDF 预览内存 `<30 MB`、不触 GPU 纹理上限，同时输出全分辨率零明文落盘成品 |
| 2 | 移动端跨平台复用与快速交付 vs 桌面 `AGPL-3.0` 协议隔离与四语言工具链膨胀 | **分割（Segmentation）+ 抽取（Extraction）** | 在独立 `Apache-2.0` 移动仓内用 Dart AOT 统一 Android/iOS 界面与核心 80% 规则（彻底砍掉 Rust 与四语言桥接），不触碰已定型的桌面 v1.2 仓库，靠移动仓 Tier A/B 黄金测试集与桌面基线对齐 | 未来若新增证件正则，需在桌面 Python 仓与移动 Dart 仓分别同步修改几百行规则代码 | 移动端 Android/iOS 共享一套简洁可控的 `Apache-2.0` 底座且快速交付首版 APK，零 AGPL 协议传染 |
| 3 | 电子 PDF 快速提字 vs 45–65 MB APK 体积与 C++ 编译债 | **自服务（Self-Service）+ 分割** | Phase 1 弃用捆绑 `PDFium`，改用宿主系统零体积 `PdfRenderer`（Android 15+ 附带原生提字 API）/ `PDFKit`（iOS 自带提字+渲染），输出端用纯 Dart JPEG-in-PDF 封装 | Android < 15 上纯电子 PDF 走 PP-OCRv4（约 0.8–1.5 s/页），需维护薄 Kotlin/Swift 解码适配层 | APK 稳守 45–65 MB 预算内、零 PDFium 交叉编译负担，输出严格控制在 200–400 KB/页 |
| 4 | 临时共享缓存即刻清零 vs 第三方 App 异步读取 `FileProvider` 稳定性 | **变害为利（Blessing in Disguise）+ 动态化 + 预先缓冲** | 利用写入 `cacheDir` 的副本**已不可逆脱敏**的事实，改用有界环形缓冲（3–5 份、≥5 分钟宽限）+ `WorkManager` 延迟 GC + 冷启动清扫 | 私有 `cacheDir` 内最多留存 3–5 份已脱敏副本 15–30 分钟；引入轻量 `WorkManager` 调度 | 连续多图分享永不因 URI 提前失效中断，同时缓存严格有界自清理且零污染相册 |
| 5 | 一键秒传效率 vs 6 寸小屏人工复核防漏 | **变害为利 + 动态化** | 复用桌面 4 类高风险信号作为画布上的琥珀色高亮光环 +「跳转可疑处」自动居中缩放，无风险件保持一键直发 | 需在 Dart 核心与画布间传递 `SuspectRegion` 坐标并维护聚焦状态 | 常规文档保持一键秒发，高风险/模糊区域主动高亮引导 1 秒补刀 |
| 6 | 纯离线硬件绑定密钥 vs 换机迁移与侧载回滚备份 | **中介（Intermediary）+ 预先缓冲** | 解耦本地 Keystore 封装与便携 `.piivault`（`scrypt + AES-256-GCM`）封装，Phase 1 先在移动端独立落地加密备份/恢复，预留未来与桌面端文件或加密二维码互通的同构 Schema | 换机或回滚前需用户手动导出并保管 `.piivault` 口令 | 硬件密钥失效、换机或侧载降级重装时私有词库零丢失，且全程 100% 离线 |

---

## Goals vs. Non-Goals

* **In-Scope Goals（v0.1 Android 直装 APK + 跨端共享底座契约）**：
  * 独立开源仓库（`D:\Projects\pii-redactor-mobile`，`Apache-2.0` 或 `MPL-2.0`），彻底移除 `android.permission.INTERNET` 权限并在 CI 用 `aapt2` 门禁强校验。
  * 首期交付 `arm64-v8a` Android 直装 APK（目标 `45–65 MB`，中低端机常规单图推理目标 `1.5–3 s`），采用 **路线 A（Flutter / Dart AOT 跨端界面、规则、审计与纯 Dart JPEG-in-PDF 封装 + 薄原生平台通道调用现成 `RapidOCR`/`YuNet`/`ZXing` 与系统原生解码器）**，同步锁定可复用到 Phase 2 iOS 的 `RuntimePaths` 路径注入、归一化坐标、`App Group` 轻转交壳与加密词库契约。
  * 聚焦高精准核心 80% 自动检测（PP-OCRv4 + 6 类带校验和强正则 + 加密私有词库/白名单 + YuNet 人脸 + ZXing 条码 + 轴对齐表单强锚点右侧延伸 + 显式一键「聊天模式」顶栏/头像列盲涂），覆盖 7 类高频文档/图片场景（含系统 `ImageDecoder` 解码 HEIC/WebP 并旋正、多页 PDF 统一 200 DPI 压平纯图像 PDF 出，严格控制在 `200–400 KB/页`）。
  * 全入口与安全流转：支持系统「分享菜单」（`ACTION_SEND` / `ACTION_SEND_MULTIPLE`）、App 内选文件与不落 `DCIM` 的 CameraX 隐私拍照；提供开启 `FLAG_SECURE` 的可编辑遮罩预览画布（显式模式分离、半透明遮罩二级移除、手指补涂、4 类高风险高亮）；导出提供「分享 / 复制图片 / 保存到本地」三出口，输出统一命名 `TM_YYYYMMDD_HHMMSS.<ext>`，默认不写入系统相册。
  * 本地加密私有词库（敏感词 + 白名单双表）：硬件 Keystore 封装 DEK（与生物识别/密码 UI 锁解耦、`allowBackup="false"`、禁输入法云学习、Fail-Closed 加载）+ 移动端独立实现的 `.piivault`（`scrypt + AES-256-GCM`）加密备份/恢复。
  * 零明文可观测性：离线本地诊断包导出（含 Android `ApplicationExitInfo` OOM/崩溃记录与运行时指纹）、应用内「离线自检」、Tier A/B 黄金测试集与 CI 移植桌面 `AC-1` ~ `AC-6` 零残留断言。

* **Out-of-Scope Non-Goals（v0.1 明确不做）**：
  * Phase 1 不引入 `Rust` / `flutter_rust_bridge` 工具链，不从零重写 `RapidOCR`（DBNet/Clipper/CTC）与 `YuNet` 底层图像后处理。
  * Phase 1 不移植桌面近 920 行倾斜手写 OBB 射线与复杂自动聊天壁纸分类器（由交互画布手绘补涂兜底）。
  * Phase 1 不改动已定型的桌面端 v1.2 仓库（不做跨仓 `policy_spec.json` 改造、不做桌面端 `.piivault` 导出或跨设备加密二维码互扫）。
  * Phase 1 不上架国内应用商店（不走 ICP App 备案/软著流程）与 Google Play 商店，仅通过 GitHub Releases 分发签名直装 APK + `SHA256SUMS.txt`。
  * 不保留输出 PDF 的可选中矢量文本层，不捆绑 `PDFium`、`libopencv_java4.so`、`libheif`。
  * 不提供云端词库同步、云端崩溃上报、账号体系或任何联网功能。
  * 不支持 32 位 `armeabi-v7a` / x86 模拟器合包（首期仅打主流 `arm64-v8a`），不支持音视频脱敏，Phase 1 不要求同步完成 iOS 上架打包（但必须锁定 iOS 兼容底座契约）。

---

## Alternatives Weighed

* **手机系统相册自带涂鸦/马赛克打码**：*Rejected by author* — 完全依赖人工逐处涂抹，多图/多页报告效率过低，且容易遗漏小字、二维码、EXIF 元数据与敏感文件名，部分马赛克可逆。
* **纯本地离线单页 PWA（WebAssembly）**：*Rejected by author* — 移动端交互体验不如原生 App，无法稳定接入 Android/iOS 系统「分享菜单」双向流转与隐私拍照，且受浏览器 WASM 内存与 SIMD 上限约束。
* **打包 Python（Chaquopy/Briefcase）+ `PyMuPDF` 移植桌面管线**：*Rejected by author* — 运行时体积庞大、内存占用高，`PyMuPDF` 的 `AGPL-3.0` 协议会直接堵死后续 iOS App Store 合规分发，且在 iOS 平台缺乏可行性。
* **将移动端放入桌面仓库 `D:\Projects\pii-redactor\mobile/` 子目录**：*Rejected by author* — 桌面仓根目录为 `AGPL-3.0-only`，同仓子目录会带来许可证传染争议以及构建链、CI、版本号互相干扰；改用独立仓库并隔离协议。
* **核心规则层采用 `Flutter + Rust (flutter_rust_bridge)` 混合底座**：*Rejected by author* — Dart 在 Flutter 下已原生 AOT 编译为 Android/iOS ARM64 机器码，95% 算力位于原生 ONNX/ZXing 推理层；Phase 1 引入 Rust 需额外维护四语言交叉编译链并从零重写 `RapidOCR`（DBNet/Clipper/CTC）与 `YuNet` 图像后处理，显著拉长首版 APK 交付周期并放大切框偏差风险。
* **移动端捆绑 `PDFium` 做电子 PDF 原生提字**：*Rejected during Goldfish review (confirmed by author)* — 仅加速非扫描电子 PDF 提字，却增加 12–18 MB 未压缩包体与额外 C++ NDK 交叉编译债，且输出已定为 200 DPI 纯图像 PDF；改用系统零体积 `PdfRenderer`/`PDFKit` 更贴合 45–65 MB 预算。
* **使用 Android `PdfDocument.Canvas.drawBitmap()` 生成输出 PDF**：*Rejected during Goldfish review (confirmed by author)* — 实测会将位图按 Flate 裸流封装导致单页膨胀至 3–8 MB，超出 `200–400 KB/页` 预算 10 倍；改为极简纯 Dart JPEG-in-PDF 写入器（`/DCTDecode` + 零元数据）。
* **Phase 1 全量移植桌面倾斜手写 OBB 射线与自动聊天壁纸分类器（~920 行启发式）**：*Rejected by author* — 桌面端因无预览批处理才需重度启发式兜底；移动端每份文档均经过交互式手绘画布，Phase 1 聚焦高精准 80% 核心检测并配显式「聊天模式」开关，边缘手写与花色壁纸由手指补涂覆盖。
* **Phase 1 同步改造桌面端 v1.2 实现跨端词库互导与共享 `policy_spec.json`**：*Rejected by author* — 桌面端 v1.2 已验收定型，移动端 Phase 1 先独立落地 `.piivault` 加密备份/恢复与移动仓 Tier A/B 黄金测试集，避免过早跨仓耦合。
* **移动端沿用原文件名词干清洗 `<cleaned>_TM.<ext>`**：*Rejected by author* — 手机端输入多为 `IMG_` 编号或无名 `content://` URI，词干清洗既无业务收益又存在未入词库陌生人名外泄风险；统一采用固定零明文模板 `TM_YYYYMMDD_HHMMSS.<ext>`。

---

## Key Decisions & Staging for Next Steps

以下 9 项架构与边界决策已全部锁定，无遗留未决分歧，可直接作为 `/egm-draft` 起草正式设计文档的输入基线：

1. **仓库与协议隔离**：独立新建 `D:\Projects\pii-redactor-mobile`，采用 `Apache-2.0`（或 `MPL-2.0`），彻底不引入 MuPDF / `PDFium` / `libheif` / 全量 OpenCV。
2. **跨端底座（路线 A）**：`Flutter / Dart AOT` 统一双端界面、交互画布、核心 80% 脱敏规则、零明文审计与纯 Dart JPEG-in-PDF 封装器；薄原生平台通道（Kotlin / Phase 2 Swift）对接现成离线 `RapidOCR` / `YuNet` / `ZXing` 与系统原生解码器，Phase 1 不引入 Rust。
3. **零联网硬契约**：Release `AndroidManifest.xml` 强制移除 `INTERNET` 权限，CI `aapt2 dump permissions` 零网络断言 + `android:allowBackup="false"` + 16 KB ELF 页对齐检验。
4. **PDF 与内存三流解耦**：PDF 统一走系统原生解码 + 200 DPI 纯图像 PDF 重建（`200–400 KB/页`、零文本流与零元数据）；推理/预览/导出三流分离（归一化 `[0.0, 1.0]` 坐标 + 降采样/虚拟切片代理 + 导出流式烧死），常规照片推理副本缩至长边 `1920–2400 px` 配合 XNNPACK 与大核绑核守住 `1.5–3 s`。
5. **Phase 1 检测边界**：交付高精准核心 80% 自动检测 + 显式「聊天模式」一键开关，倾斜手写 OBB 与复杂壁纸分类延后，由交互画布手绘补涂兜底；移动仓自建 Tier A（`TextToken[] → RawBox[]`）与 Tier B（端到端图像）黄金测试集。
6. **防误删画布与三出口流转**：`FLAG_SECURE` + 默认「浏览/缩放」与显式「涂黑画笔」模式分离 + 75% 半透明着色遮罩与二级移除 + 4 类高风险琥珀色高亮；输入走薄 Kotlin `ContentResolver` 流与私有 CameraX 零落盘；导出提供「分享（排除自身）/ 复制图片（`EXTRA_IS_SENSITIVE`）/ 保存到本地」三出口 + `FileProvider` 有界环形缓存（3–5 份、≥5 分钟宽限）+ `WorkManager` 延迟清理。
7. **固定零明文文件名**：全部输出统一命名为 `TM_YYYYMMDD_HHMMSS.<ext>`（批量追加 `_01`/`_02`）。
8. **本地加密词库（Phase 1 独立实现）**：敏感词 + 白名单双表，Keystore 封装 DEK 与生物识别/密码 UI 锁解耦（`setInvalidatedByBiometricEnrollment(false)`），Fail-Closed 加载，禁用输入法云学习；移动端独立提供 `.piivault`（`scrypt + AES-256-GCM`）加密备份与恢复。
9. **离线可观测性与 Phase 2 iOS 预埋**：内置零明文离线诊断报告导出（含 `ApplicationExitInfo` OOM/崩溃记录与画布增删计数）与应用内「离线自检」；Phase 1 即按 `RuntimePaths` 路径注入模式设计，并锁定 Phase 2 iOS Share Extension 为 `<30 MB` 纯原生 Swift 轻转交壳。
