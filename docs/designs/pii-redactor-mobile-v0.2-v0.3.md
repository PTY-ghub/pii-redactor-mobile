# pii-redactor-mobile v0.2–v0.3 需求评审与技术设计文档

- **Status**: Approved（2026-12-15 用户确认推进开发）
- **基线版本**: Android v0.1（16 KB Android 15 模拟器实测通过，Release APK `57.68 MB`，5 项硬门禁全绿）
- **关联权威文档**: [docs/designs/pii-redactor-mobile.md](pii-redactor-mobile.md)（v0.1 唯一权威基线）
- **协议与红线约束**: `MPL-2.0` 独立仓库；严禁引入 `PyMuPDF`/`PDFium`/`libheif`/全量 OpenCV；严禁网络权限；原图全程零明文落盘；APK 体积 `≤ 65 MB`；Android 15 `16 KB` 页对齐硬门禁不变。
- **范围边界**: 本设计覆盖双端比对评审中选定的 **9 项需求（4 项 P0 + 5 项 P1）**，明确**不包含**「加密词库跨端导入导出（`.piivault`）」及已否决的桌面专属能力（悬浮灵动岛、全局录屏截屏、后台扫盘/CLI）。

---

## 1. 需求评审总览与准入判定

| 编号 | 需求名称 | 目标版本 | 评审结论 | 权限变化 | 预估 APK 增量 | 核心风险与防线 |
|---|---|---|---|---|---|---|
| **P0-1** | 剪贴板读图一键导入 | v0.2 | **通过（高优）** | 无新增权限 | `< 0.1 MB` | 严禁后台监听剪贴板；仅用户显式点击首页入口时前台读取，支持 25 MB 内存上限 Fail-Closed |
| **P0-2** | 遮罩自适应外扩 + 分类一键开关 | v0.2 | **通过（高优）** | 无新增权限 | `< 0.1 MB` | 水平外扩按字高比例 `max(6px, 0.22×h)` 消除实测 1–2 px 露边；分类开关仅作用于视图/导出，不破坏单框手动删除记忆 |
| **P0-3** | 词库生物识别锁 + 多选删除/检索 | v0.2 | **有条件通过** | `USE_BIOMETRIC`（普通 install 权限，无弹窗） | `~0.3 MB` | 需同步更新 `verify_apk_gates.py` 白名单仅放行 `USE_BIOMETRIC`；无生物硬件设备自动降级为设备 PIN/图案 |
| **P0-4** | 多图 / 多页批量队列缩略图看板 | v0.2 | **通过（高优）** | 无新增权限 | `< 0.1 MB` | 缩略图限制 `160px` 短边 + LRU 缓存（≤ 9 张），避免多图并发解码引发 OOM |
| **P1-1** | 纸质单据拍照直脱（CameraX） | v0.3 | **有条件通过** | `CAMERA`（按需运行时权限） | `+1.8 ~ 2.5 MB` | 严禁使用系统拍照 Intent（会写明文原图到磁盘）；必须用 CameraX `ImageProxy` 纯内存直入 `Os.memfd_create`；门禁增加 `--allow-camera` 分级档位 |
| **P1-2** | 风险区域画布虚线高亮定位 | v0.3 | **通过** | 无新增权限 | `< 0.1 MB` | 低置信度 OCR 框仅作为琥珀色虚线预警层，单击可一键转正为黑色 `MaskRegion` |
| **P1-3** | PDF 清晰度档位与选页导出 | v0.3 | **通过** | 无新增权限 | `< 0.1 MB` | 保持纯光栅化零底层文本流底线；提供 `150 DPI / 220 DPI` 两档与页码勾选，防止大体积 PDF 微信发送失败 |
| **P1-4** | 零明文脱敏统计卡片 | v0.3 | **通过** | 无新增权限 | `< 0.1 MB` | 仅持久化整型累加器（文档数 / 各类敏感项数），**零文件名、零原文、零时间戳明细**，提供一键清零 |
| **P1-5** | 倾斜文档 OBB 四点多边形烧录 | v0.3 | **通过（渐进）** | 无新增权限 | `< 0.1 MB` | 仅对倾斜角 `> 5°` 的 OCR 文本行保留归一化 4 点 `quad`；手绘框仍保持矩形，向后兼容 |

> **总体体积与门禁预估**：v0.2 全部 4 项落地后 APK 约 `58.2 MB`（远低于 `65 MB` 上限）；v0.3 叠加 CameraX 后约 `60.5 MB`（若同步开启 R8 混淆压缩，可回落至 `~54 MB`）。

---

## 2. P0 详细设计（v0.2 · 零危险权限体验闭环）

### 2.1 P0-1：剪贴板读图一键导入

#### 问题与目标
- 手机端最高频链路是「微信/浏览器截屏 → 打开 PII Redactor 立即脱敏」。当前需点击「选取图片 / PDF」再在系统 SAF 文件夹中翻找最新截图，多出 3–4 步操作。
- 本需求在首页增加「从剪贴板导入」快捷操作，**仅在用户主动点击时前台读取剪贴板**，绝不在 `onResume` 后台偷窥剪贴板（避免 Android 12+ 频繁弹出“已粘贴自剪贴板”系统 Toast 引发隐私恐慌）。

#### 接口与数据流设计
1. **Pigeon 桥接新增**（[pigeons/native_bridge.dart](../../pigeons/native_bridge.dart)）：
   ```dart
   @async
   int? importImageFromClipboard();
   ```
   - 返回新注册的 `sourceHandle`（`int`）；若剪贴板无图片内容则返回 `null`；若图片超限（`> 25 MB`）或无法解码则抛出标准错误码 `ERR_FILE_TOO_LARGE` / `ERR_MEDIA_CORRUPT`。
2. **Android 原生实现**（[NativeBridgePlugin.kt](../../android/app/src/main/kotlin/com/potongyou/piiredactor/NativeBridgePlugin.kt) + [MediaCodecBridge.kt](../../android/app/src/main/kotlin/com/potongyou/piiredactor/MediaCodecBridge.kt)）：
   - 在主线程检查 `ClipboardManager.primaryClip`：
     - 优先读取 `item.uri`（检查 `clip.description.hasMimeType("image/*")`），转交 `worker` 线程调用既有 `mediaBridge.registerUri(uri)`（走只读 FD / `memfd`，原图不落盘）。
     - 若为自己 App 通过 `FileProvider` 刚写入的脱敏图（`uri.authority == fileProviderAuthority()`），同样允许重新导入或友好提示“当前剪贴板已是脱敏结果”。
     - 若 `primaryClip` 为空或仅为纯文本，返回 `null`，Flutter 层弹出轻量提示“剪贴板暂无图片，可先截屏或复制图片后再试”。
3. **UI 布局**（[home_screen.dart](../../lib/ui/home_screen.dart)）：
   - 在主按钮「选取图片 / PDF」下方增加并列快捷胶囊「从剪贴板导入」（与「加密词库」「零权限验真」保持 Warm Mineral 卡片风格）。

#### 验收标准
- 截屏或复制图片后，前台点击「从剪贴板导入」1 步直达预览画布；
- 切前后台不自动读取剪贴板，无“应用读取了您的剪贴板”意外系统提示；
- 剪贴板为纯文本或空时优雅提示，不崩溃、不记录任何剪贴板原文到日志。

---

### 2.2 P0-2：遮罩自适应外扩 + 分类一键开关

#### 问题与目标
- 虚拟机真机实测（`TM_20261215_024558.png`）发现：固定 `maskPadPx = 3.0` 对 40px 字高的 CTC 字符切片水平边缘偏紧，首尾字符最外侧笔画存在 1–2 px 极轻微露边。
- 此外，当用户只需要遮挡手机号/姓名、希望保留证件照人脸或商品条码时，当前只能逐个点击删除，缺少按类别一键显隐控制。

#### 算法与状态设计
1. **自适应水平/垂直外扩**（[policy_constants.dart](../../lib/core/policy_constants.dart) & [box_normalizer.dart](../../lib/core/box_normalizer.dart)）：
   - 新增常量：
     ```dart
     static const double maskMinPadXPx = 6.0;
     static const double maskMinPadYPx = 3.0;
     static const double maskTextPadXRatio = 0.22; // 按文字行高 22% 水平外扩
     static const double maskTextPadYRatio = 0.08; // 按文字行高 8% 垂直外扩
     ```
   - `BoxNormalizer.normalize()` 对文本类 `RawDetectionBox` 计算：
     ```dart
     final double boxH = math.max(1.0, raw.y1 - raw.y0);
     final double padX = math.max(PolicyConstants.maskMinPadXPx, boxH * PolicyConstants.maskTextPadXRatio);
     final double padY = math.max(PolicyConstants.maskMinPadYPx, boxH * PolicyConstants.maskTextPadYRatio);
     ```
   - `stableKey()` 仍基于归一化后的量化网格生成，不影响单框删除记忆；同时更新 `detectors_test.dart` 与 `phase0_postproc_test.dart` 断言并重跑 22 类合成语料精度基线确认零误覆盖。
2. **分类一键开关**（[session_controller.dart](../../lib/core/session_controller.dart) & [redaction_preview_screen.dart](../../lib/ui/canvas/redaction_preview_screen.dart)）：
   - 在 `PageEntry` 或 `RedactionSessionController` 维护当前会话级 `Set<MaskSource> disabledSources`（默认空集合，全部开启；`MaskSource.manual` 不可被分类开关关闭）。
   - 有效导出/渲染遮罩过滤条件更新为：
     `!m.removed && !disabledSources.contains(m.source)`。
   - UI 在预览页顶部模式栏下方（或底部折叠条）展示仅包含**当前页有命中**的分类胶囊，例如：`证件/号 (3)`、`表单 (1)`、`词库 (2)`、`人脸 (1)`、`条码 (1)`；点击切换启用/暂停态（高亮炭黑 / 灰底删除线），并支持撤销栈记录。

#### 验收标准
- 复测 `synth_pii_sample.png` 导出图，首尾字符笔画 0 像素露边且相邻标签（如 `姓名：`、`手机号：`）不被误吞；
- 点击关闭「人脸」胶囊后，当前页所有人脸遮罩立即隐藏且导出时不再烧录，再次点击恢复；单框手动删除记忆不受影响。

---

### 2.3 P0-3：词库生物识别锁 + 多选批量删除与检索

#### 问题与目标
- 当前 [vault_screen.dart](../../lib/ui/vault/vault_screen.dart) 仅通过本地状态 `_revealWords` 切换明文，他人拿到已解锁手机打开 App 即可一键看到全部敏感词；同时词条较多时只能逐条点击删除，缺少检索与批量管理。

#### 架构与安全设计
1. **原生认证通道**（[pigeons/native_bridge.dart](../../pigeons/native_bridge.dart) & [VaultKeystoreBridge.kt](../../android/app/src/main/kotlin/com/potongyou/piiredactor/VaultKeystoreBridge.kt)）：
   - 新增 Pigeon 方法：
     ```dart
     @async
     bool authenticateForVaultReveal(String reason);
     ```
   - Android 引入精确版本 `androidx.biometric:biometric:1.1.0`（Apache-2.0，无 `.so` 文件，零 16 KB 风险），调用 `BiometricPrompt` 并配置 `BIOMETRIC_STRONG or DEVICE_CREDENTIAL`：
     - 有指纹/面容 → 弹系统生物识别；
     - 无生物识别但设了锁屏密码 → 自动降级为系统 PIN/图案；
     - 模拟器/设备未设置任何锁屏密码 → 返回 `true` 并展示轻提示“建议为设备开启锁屏密码以增强词库保护”（不阻塞可用性）。
   - **门禁调整评审**：`androidx.biometric:biometric` 会声明普通安装权限 `android.permission.USE_BIOMETRIC`（**非危险权限、无运行时授权弹窗、非网络/存储/相机权限**）。在 [scripts/verify_apk_gates.py](../../scripts/verify_apk_gates.py) 中明确将 `USE_BIOMETRIC` 加入 v0.2 权限白名单，并在设置页「零权限验真」卡片如实公示。
   - 延续已有安全机制：一旦 App 进入 `inactive` / `paused`（切后台或息屏），`_revealWords` 立即重置为 `false`，返回后须重新认证。
2. **多选批量删除与本地检索**（[vault_screen.dart](../../lib/ui/vault/vault_screen.dart) & [vault_repository.dart](../../lib/core/vault/vault_repository.dart)）：
   - `VaultRepository` 新增 `removeCustomWordsBatch(Set<String> words)` 与 `removeAllowlistBatch(Set<String> words)`，一次原子加密写盘，避免循环 N 次加解密。
   - 词条列表顶部增加实时搜索输入框（仅在内存过滤，不记日志）；长按任意词条或点击右上角「多选」进入多选模式，支持全选/反选与一键批量删除。

#### 验收标准
- 点击「显示明文」触发系统生物识别/锁屏验证；切后台返回自动恢复掩码；
- 批量选中 5 个词条删除仅触发 1 次 `saveEncryptedVaultJson` 原子写入；
- `verify_apk_gates.py` 权限白名单、16 KB 与体积门禁全部 PASS。

---

### 2.4 P0-4：多图 / 多页批量队列缩略图看板

#### 问题与目标
- 当前支持最多 9 份文件或 30 页 PDF 批量导入，但顶部仅有简单下拉/文字切换，用户难以直观分辨哪张图命中了多少敏感项、哪一页存在风险提示，也无法跳过某张误选的图。

#### 设计方案
1. **轻量缩略图按需解码**：
   - 复用现有 `decodePreviewTile(sourceHandle, pageIndex: pIdx, maxLongEdge: 180)`，仅在用户展开队列条或滑动到可见区域时异步加载，配合 `Map<String, Uint8List>` 内存 LRU 缓存（上限 30 项，约 `< 3 MB`），退出会话统一释放。
2. **队列看板交互**（[redaction_preview_screen.dart](../../lib/ui/canvas/redaction_preview_screen.dart)）：
   - 当会话总页数 `> 1` 时，预览页顶部展示可点击展开的队列状态胶囊（如 `第 1 / 5 页 · 共涂黑 14 处 · 1 页待复核`）。
   - 展开为底部/顶部横向缩略图条，每张卡片显示：
     - 缩略图 + 页码角标
     - 命中数量徽标（如 `4 处`）或 4 类风险琥珀色角标（`!`）
     - 右上角「跳过/剔除」按钮（`PageEntry.excludedFromExport = true`，灰显但可随时撤销恢复，导出时自动跳过）
     - 解码失败文档显示错误码并支持「移出队列」。
3. **批量导出结果反馈**：
   - 导出多图/多页完成后，弹出明确的结果 BottomSheet（“已保存 4 份，跳过 1 份，零元数据已校验”）及快捷「立即分享」按钮。

---

## 3. P1 详细设计（v0.3+ · 场景扩展与形态改造）

### 3.1 P1-1：纸质单据拍照直脱（CameraX 纯内存管道）

#### 核心隐私红线与方案对比
| 方案 | 权限要求 | 原图是否落盘 | 结论 |
|---|---|---|---|
| 系统相机 Intent (`ACTION_IMAGE_CAPTURE`) | 零权限 | **是**（必须提供磁盘文件 URI，且第三方相机可能留缓存） | **否决**（违反原图零落盘红线） |
| **应用内 CameraX `ImageProxy` 内存直拍** | 按需申请 `CAMERA` | **否**（JPEG 字节直接写入 `Os.memfd_create` / 内存帧池） | **采用（v0.3）** |

#### 技术实现要点
1. **依赖锁定**：
   - `androidx.camera:camera-core:1.4.2`
   - `androidx.camera:camera-camera2:1.4.2`
   - `androidx.camera:camera-lifecycle:1.4.2`
   - `androidx.camera:camera-view:1.4.2`
   - 全部为 Apache-2.0，纯 Java/Kotlin + 极少量 16 KB 对齐原生依赖，**需在 `verify_apk_gates.py` 实测所有新增 `.so` 的 ELF64 `p_align >= 16384`**。
2. **按需权限与零相册残留**：
   - `AndroidManifest.xml` 声明 `<uses-permission android:name="android.permission.CAMERA"/>` 与 `<uses-feature android:name="android.hardware.camera" android:required="false"/>`。
   - 仅当用户点击首页「拍照直脱」按钮时才动态申请 `CAMERA`；拒绝权限时仅提示“需要相机权限以拍摄纸质单据”，完全不影响既有 SAF/分享/剪贴板功能。
   - 拍照使用 `ImageCapture.takePicture(executor, OnImageCapturedCallback)` 获取内存 `ImageProxy`，提取 JPEG 字节与旋转角，直接注册到 `MediaCodecBridge` 的 `memfd` 句柄池（复用既有 `25 MB` 上限与 EXIF 旋转纠偏），`imageProxy.close()` 后立即进入常规检测管线。
3. **门禁脚本分级**：
   - `scripts/verify_apk_gates.py` 增加 `--profile v0.2|v0.3` 参数：`v0.2` 保持零相机权限，`v0.3` 仅额外允许 `android.permission.CAMERA`，仍然严格封杀任何网络与存储权限。

---

### 3.2 P1-2：风险区域画布虚线高亮定位

#### 设计方案
- 现状：`DetectionPipeline` 已经产出了 `PageEntry.suspects`（含 `ReviewReason` 与对应坐标框），但 UI 仅在顶部显示静态文字横幅。
- 改造：
  1. 在 `VirtualizedMaskCanvas` 新增 `suspects` 与 `highlightSuspects` 渲染层：用琥珀色（`#D97706`）2px 虚线框绘制可疑低置信区域，附小标签「待确认」。
  2. 点击顶部风险横幅时，自动开启 `highlightSuspects = true` 并通过 `TransformationController` 平滑缩放平移视口至首个可疑框中心。
  3. 用户在「浏览/缩放」模式下轻点任意虚线框，弹出 2 选 1 悬浮条：「一键涂黑」（转为 `MaskSource.manual` 黑色遮罩）或「忽略此提示」。

---

### 3.3 P1-3：PDF 分辨率档位与选页导出

#### 设计方案
- **安全底线**：继续坚持纯光栅化图片型 PDF（[pdf_image_writer.dart](../../lib/core/export/pdf_image_writer.dart)），确保底层文本流、书签、注释、`/Info` 与 `/Metadata` 100% 物理清零。
- **导出前选项 BottomSheet**（仅当当前会话含 PDF 时弹出）：
  - **清晰度档位**：
    - `轻享模式（150 DPI · JPEG Q78）`：默认推荐用于微信/企微传输，单页 A4 约 `180–300 KB`。
    - `高清留档（220 DPI · JPEG Q86）`：适合合同/病历清晰留存，单页 A4 约 `450–700 KB`。
  - **页码选择**：默认全选未跳过的页面，支持勾选具体页码（如仅导出体检报告第 1、3 页）。
- 接口影响：仅需把 [session_controller.dart](../../lib/core/session_controller.dart) 导出方法的 `maxDpi`、`jpegQuality` 与 `selectedPageIndices` 参数化，无需改动 Pigeon 协议。

---

### 3.4 P1-4：零明文脱敏统计卡片

#### 设计方案
- **严格零隐私数据结构**：
  - 仅在 `noBackupFilesDir/stats.json` 保存纯整型累计值：
    ```json
    {
      "schema_version": 1,
      "redacted_docs": 12,
      "redacted_pages": 19,
      "total_masks": 68,
      "by_source": {
        "regex": 34,
        "formAnchor": 12,
        "wordlist": 8,
        "face": 6,
        "barcode": 5,
        "manual": 3
      }
    }
    ```
  - **严禁写入**任何文件名、路径、原文、时间戳序列或文档哈希。
- **UI 呈现**：在 [settings_screen.dart](../../lib/ui/settings/settings_screen.dart) 顶部新增「本地保护概览」暖纸白卡，展示累计文档数、累计涂黑项数与「清空计数」按钮。

---

### 3.5 P1-5：倾斜文档 OBB 四点多边形烧录

#### 设计方案
- **数据模型平滑扩展**（[types.dart](../../lib/core/types.dart)）：
  - `MaskRegion` 增加可选字段 `final List<NormalizedPoint>? polygon;`（4 个归一化顶点，顺时针 TL→TR→BR→BL；为 `null` 时按既有 `rect` 处理）。
  - `BoxNormalizer` 计算原 OCR `quad` 的主轴倾角 $\theta = |\text{atan2}(y_1 - y_0, x_1 - x_0)|$：
    - 当 $\theta \le 5^\circ$ 时保持 `polygon = null`（继续走高效轴对齐矩形）；
    - 当 $\theta > 5^\circ$ 时沿主轴与法轴各自按自适应 padding 外扩后写入 4 点 `polygon`。
- **渲染与烧录同步**：
  - Flutter 画布（`VirtualizedMaskCanvas`）：若 `mask.polygon != null`，用 `Canvas.drawPath` 绘制闭合四边形，命中检测改用射线法点在多边形内判定。
  - 原生烧录（`MediaCodecBridge.kt` & Pigeon `NormalizedBoxDto`）：`NormalizedBoxDto` 增加可选 `Float64List? polygonPoints`（8 个归一化坐标），非空时使用 `android.graphics.Path` + `Canvas.drawPath` 精确烧录，与桌面端 OBB 涂黑体验对齐。

---

## 4. 关键架构变更与验证门禁清单

### 4.1 协议与接口变更汇总
| 变更位置 | v0.2（P0） | v0.3（P1） |
|---|---|---|
| `pigeons/native_bridge.dart` | 新增 `importImageFromClipboard()`、`authenticateForVaultReveal(reason)` | 新增 `capturePaperDocumentInMemory()`；`NormalizedBoxDto` 扩展可选 `polygonPoints` |
| `android/app/build.gradle.kts` | 新增 `androidx.biometric:biometric:1.1.0` | 新增 `androidx.camera:camera-{core,camera2,lifecycle,view}:1.4.2`；评估开启 R8 |
| `scripts/verify_apk_gates.py` | 白名单放行 `USE_BIOMETRIC`（普通权限） | 增加 `--profile v0.3` 档位放行按需 `CAMERA`；16 KB ELF + `≤ 65 MB` + 零网络/零存储红线不变 |

### 4.2 自动化验收门禁
1. **单测与覆盖率**：`lib/core/` LCOV 行覆盖率继续维持 `≥ 85%`（新增自适应外扩、分类开关、批量删词、OBB 射线命中、PDF 档位参数单测）。
2. **22 类合成语料回归**：P0-2 自适应外扩上线后重跑 `scripts/run_phase0_accuracy_probe.py`，确认强格式 PII 召回率保持 `100%` 且相邻标签误覆盖率为 `0%`。
3. **16 KB Android 15 模拟器实测**：
   - 验证剪贴板导入、遮罩零露边成图复检、生物识别/设备锁降级、多图缩略图跳过导出；
   - 验证 `logcat` 零明文泄露、导出 PNG/PDF 零 EXIF/零文本流、`verify_apk_gates.py` 全绿。
