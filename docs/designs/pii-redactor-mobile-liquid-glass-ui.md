# pii-redactor-mobile v1.3 清透冰玻 UI 重构（Android 先行）

*   **Author:** potongyou
*   **Status:** Approved (Revised per 5-Stage EGM Goldfish Review)
*   **Date:** 2026-12-23

--------------------------------------------------------------------------------

## Overview

本设计文档定义 `pii-redactor-mobile`（目标版本 `0.4.0+11`）从旧版 Warm Mineral（暖岩陶土）视觉体系迁移至桌面端 v1.3 清透冰玻（Clear Liquid Glass）规范的工程方案，并率先完成 Android 端原生资源适配、冷启动修复、Edge-to-Edge 系统栏协同与 Release APK 门禁验收。

为保证独立回滚边界，本次交付拆分为**两个独立提交工作流**：
1. **工作流 1 · 安全与导出门禁加固**：修补加密词库无障碍树明文泄漏与切后台输入清理缺陷，以及多页批次高风险项导出漏检与 PDF 预设弹窗绕过漏洞。
2. **工作流 2 · 清透冰玻 UI 与 Android 原生适配**：迁移全部共享 Flutter 页面（`HomeScreen`、`RedactionPreviewScreen`、`SettingsScreen`、`VaultScreen` 及画布绘制层 `VirtualizedMaskCanvas`），落地双冰玻色调持久化、矢量品牌标、Android Adaptive Icon、浅冰白冷启动页与 Edge-to-Edge 透明系统栏。

所有改动保持「原图零持久化落盘、会话即画布」的移动端核心交互模型与「零新增权限」安全底线。iOS 原生 `AppIcon`、`LaunchScreen.storyboard` 与 IPA 门禁留待后续 Phase 2b 单独交付。

## The Problem

桌面端 `pii-redactor` 已定稿 v1.3 清透冰玻 UI 规范与极简涂黑文档品牌标（简称「方案 4」），当前 `pii-redactor-mobile` 仍停留在旧版暖岩陶土界面与黑匣快门位图 Logo，同时存在以下体验与安全缺口：

1. **视觉与语义不统一**：首页与设置页仍使用暖灰陶土底色与营销/解释性副标题（如首屏绿色口号条与多处括号说明）；全 App 现有 3 处 `SegmentedButton`（画布工具栏、PDF 导出预设、词库 Tab）未锁定深墨激活态；画布选框与手涂画笔仍使用旧陶土色。
2. **白底文档在浅色画布下边界辨识度不足**：画布中的扫描件/PDF 预览无独立边框与阴影，迁移至浅冰色系后纸张边缘易与背景融为一体。
3. **Android 原生启动与图标断层**：当前 `ic_launcher.xml` 背景为纯色 `#EAE7DF` 无法呈现冰蓝渐变；`values-night/styles.xml` 使用黑底启动主题且缺少 Android 12–15 `values-v31/styles.xml`，系统深色模式下冷启动闪黑；`MainActivity.kt` 未启用 Edge-to-Edge 透明系统栏。
4. **两处实测安全与导出边界缺口**：
   - `VaultScreen` 在生物识别解锁显示明文期间（`_maskWord(w)` 在 `_revealWords == true` 时返回原文），词条 `Text` 未隔离系统无障碍语义树，敏感词原文可被无障碍服务读取；切后台未清空未提交输入框/搜索框，且既有 `&& _revealWords` 条件会阻断锁定态清理。
   - 多页/多文档批次导出时，`_triggerExport()` 仅校验当前激活页 `activePage` 的未复核高风险项（`unreviewedSuspects`，即待人工确认的低置信度或疑似敏感区），且在弹出 `_pickPdfExportPreset()` 之前执行检查，存在漏检非激活页及在 PDF 选页弹窗中重新勾选高风险页绕过校验的风险。

## Goals

*   **G1 · 安全与导出门禁闭环（工作流 1）**：`VaultScreen` 词条屏蔽系统无障碍明文读取，改用页面内独立 `AppLifecycleListener` 实现切后台自动上锁并清空未提交输入框/搜索框（同时避免 `onInactive` 误伤系统生物识别弹窗）；`_triggerExport()` 改为在选页完成后扫描全部待导出页（保留相机照片 `headerOrPageLowOcrConf` 豁免），防止高风险漏检与零可导出页误报 `errExportWriteFailed`。
*   **G2 · 共享 Flutter UI 迁移清透冰玻体系（工作流 2）**：统一 4 个页面与画布绘制层的色板、字阶、单层玻璃卡片（禁止多层卡片嵌套）、全局 `#0F172A` 分段控件、四色状态语义及 WCAG AA 对比度（浅琥珀底文字用 `#9A5700`，全端最弱字色不浅于 `#475569`）；画布视口采用冷灰蓝底色加文档 1px 描边与轻阴影。
*   **G3 · 双冰玻色调切换与零依赖本地持久化**：在 `SettingsScreen` 提供「清透冰白（默认）/ 晴空冰蓝」即时切换，原子持久化至 `${paths.dataDir}/ui_prefs.json`，不新增 Pub 依赖，重启保持且损坏时安全回退默认冰白。
*   **G4 · 品牌标与 Android 原生视觉闭环**：Flutter 端用纯 Dart 64×64 几何矢量 `BrandLogoV4` 替换旧位图并清理 `assets/icon/app_icon.png`；Android 端落地 Adaptive Icon（渐变背景 Drawable + 66% 安全区前景 VectorDrawable）、删除 `values-night/styles.xml` 并新增 `values-v31/styles.xml` 统一浅冰白冷启动、启用 API 29–35 Edge-to-Edge 透明系统栏，版本号升至 `0.4.0+11`。
*   **G5 · 排版收口与列表性能优化**：移除首屏绿色宣传条及各处多余副标题（保留设置页「零权限验真」权限状态键值表）；应用内顶部动态进度胶囊空闲隐藏、保留取消检测按钮且不与 Toast 重叠；Android 端禁用列表逐项实时 `BackdropFilter` 并将缩略图列表改为按需 `ListView.builder`，避免滚动与缩放掉帧。
*   **G6 · 工程与双端兼容门禁全部通过**：不破坏 iOS 既有组件（`IosPasteControlView` 及自签倒计时卡片）与测试 `Key`；全部通过 `dart format`、`flutter analyze --fatal-infos --fatal-warnings`、`flutter test --coverage` + `check_lcov_threshold.py`（`lib/core/ >= 85%`）、`./gradlew testDebugUnitTest` 与 `verify_apk_gates.py --profile v0.3`（`v0.3` 为当前生效的 Android 门禁配置档）。

## Non-Goals

*   **NG1 · 不重构为桌面式常驻批量队列**：不在 `HomeScreen` 引入 `QueueRow` 持久化列表或本地原图缓存，保持单次会话即画布流。
*   **NG2 · 不新增权限与第三方依赖**：不实现 Android 通知栏进度（不引入 `POST_NOTIFICATIONS`）、不申请悬浮窗权限（`SYSTEM_ALERT_WINDOW`）、不引入 `shared_preferences` 等新增 Pub/Gradle 包。
*   **NG3 · 本期不交付 iOS 原生资产与 IPA 门禁**：iOS 原生 `AppIcon`、`LaunchScreen.storyboard`、Live Activities、Share Extension 及 `verify_ipa_gates.py` 验收留待后续 Phase 2b。
*   **NG4 · 不改动底层推理与加密协议**：不修改 ONNX/Vision 推理管线、PDF/PNG 光栅烧录逻辑及 `.piivault` 加密格式。

## Open Questions

无未决阻塞项。前期头脑风暴已确认锁定 6 项核心边界决策（改造边界、双端代码切分、通知栏权限取舍、词库切后台清理深度、旧位图去留、版本号）；五阶段评审中关于高风险导出状态机收敛与工作流拆分的修订意见均已合入本稿。

## Critical User Journeys (CUJs)

### CUJ 1: 冷启动与无冗余首屏导入

*   **Given**: Android 10–15（API 29–35）设备处于系统深色或浅色模式，已安装 `0.4.0+11` APK，本地尚无 `ui_prefs.json`。
*   **When**: 用户从桌面点击极简涂黑文档 Adaptive Icon 启动 App。
*   **Then**: 冷启动过渡页呈现 `#F6FAFF` 浅冰白底色与居中方案 4 矢量标（深色模式下无黑屏闪屏）；进入首屏后状态栏与导航栏全透明且显示深色系统图标，背景渐变铺满 Edge-to-Edge 屏幕；首屏仅展示顶栏（矢量标 + 标题 + 设置按钮）、玻璃导入主卡（引导文案「选择文件或拍照开始」）与快捷双胶囊（剪贴板导入 / 拍照直脱），无宣传副标题与常驻进度条。

### CUJ 2: 双冰玻色调切换与重启持久化

*   **Given**: 用户位于首屏（默认「清透冰白」色调）。
*   **When**: 用户进入设置页，在外观深墨分段控件中点击「晴空冰蓝」，返回首屏，随后强制终止进程并重新冷启动 App。
*   **Then**: 点击切换后设置页与首屏渐变底色、玻璃卡片在 150ms 内同步过渡为晴空冰蓝（系统关闭动画时 0ms 瞬切），`${paths.dataDir}/ui_prefs.json` 原子写入成功；重启后 App 首帧不等待磁盘读取、直接渲染冰白，随后在 150ms 内平滑过渡至晴空冰蓝（关闭系统动画时 0ms 直接切换）。

### CUJ 3: 画布白底文档编辑与全批次高风险导出门禁

*   **Given**: 用户导入包含白底扫描件的多页 PDF（其中第 2 页存在非相机豁免的未复核高风险项）或单页高风险图片。
*   **When**: 后台检测运行中（可随时点击取消），检测完成后用户停留在第 1 页直接点击底栏导出按钮，或在 PDF 导出预设弹窗中调整页码勾选后确认导出。
*   **Then**: 检测中应用内顶部动态进度胶囊展开（带「取消」按钮且不与 Toast 重叠），完成后自动卸载；白底文档在冷灰蓝画布底色上具备清晰 1px 描边与轻阴影，选框与涂黑画笔为冰蓝色；队列条中含未复核高风险项的页面以 `#D97706` 琥珀边框与 `#9A5700` 徽标高亮；点击导出时先完成 PDF 页码选择，再对全部待导出页执行阻塞性风险检查——若待导出页为空则提示「请至少保留 1 页再导出」而不触发 `errExportWriteFailed`，若存在未复核高风险项则进入显式二次确认门禁。

### CUJ 4: 加密词库生物识别解锁、防无障碍泄密与切后台自动上锁

*   **Given**: 用户在设置页进入「加密词库」，在输入框或搜索框键入部分敏感词，点击生物识别解锁查看词条明文。
*   **When**: 系统弹出指纹/人脸验证弹窗（触发 `onInactive`）；随后开启 TalkBack/无障碍服务读取词条列表；最后用户切回桌面或进入多任务分屏（触发 `onPause`/`onHidden`）。
*   **Then**: 生物识别弹窗出现期间不误清当前搜索/草稿输入；解锁后无障碍服务仅读取到占位标签「已加密词条」，无法获取原文或掩码片段；切后台瞬间（无论此前是否已解锁）词条立即重新掩码，且输入框与搜索框内容被同步清空。

## Technical Plan (Architecture)

### 1. 整体分层与数据流

本次重构不改变底层推理与零落盘句柄链路。`PiiRedactorApp` 维护 `_themeMode` 并通过 `MaterialApp(theme: AppTokens.buildTheme(_themeMode))` 向下传播 `LiquidGlassTheme`；`VaultScreen` 自治管理本页 `AppLifecycleListener`：

```text
${paths.dataDir}/ui_prefs.json (noBackupFilesDir, atomic write)
        │
        ▼ (async load in initState, fail-safe -> clear)
UiPreferencesRepository (lib/core/preferences/)
        │
        ▼ (plain _themeMode + setState)
PiiRedactorApp (lib/main.dart)
  └─ MaterialApp(theme: AppTokens.buildTheme(_themeMode),
                 themeAnimationDuration: disableAnimations ? 0ms : 150ms)
       │  └─ extensions: [LiquidGlassTheme.fromMode(_themeMode)]
       ▼ (LiquidGlassTheme.of(context) ?? LiquidGlassTheme.clear)
┌─────────────────────────────────────────────────────────────────────────┐
│ Shared Flutter UI (package:material_ui/material_ui.dart)                │
│  ├─ GlassPageScaffold (DecoratedBox gradient + transparent Scaffold)    │
│  ├─ GlassCard / BrandLogoV4 (multi-screen primitives)                   │
│  ├─ HomeScreen (intake + IosPasteControlView outside GlassCard)         │
│  ├─ RedactionPreviewScreen + VirtualizedMaskCanvas (#E2ECF7 + 1px box)  │
│  ├─ SettingsScreen (reads LiquidGlassTheme.of(context).mode)            │
│  └─ VaultScreen (local AppLifecycleListener + Semantics isolation)      │
└─────────────────────────────────────────────────────────────────────────┘
        │
        ▼ (Android Native Shell, zero new Gradle deps & zero new perms)
MainActivity.kt (Edge-to-Edge API 29-35 transparent bars + dark icons)
  ├─ mipmap-anydpi-v26/ic_launcher.xml (gradient bg + 66% safe-zone v4)
  └─ values/styles.xml + values-v31/styles.xml (#F6FAFF splash, no -night)
```

### 2. Design Tokens、主题传播与单次同步动画

*   **导入与 Lint 约束**：仓库统一使用 `package:material_ui/material_ui.dart`（仓库在 `pubspec.yaml` 锁定的 Material 组件封装包，替代直接引入 `package:flutter/material.dart`）；所有透明度一律使用 `.withValues(alpha: ...)`（避免 `.withOpacity()` 在 `flutter_lints: 6.0.0` 下触发分析错误）。下文所有 8 位十六进制色值均采用 Flutter `ARGB`（`#AARRGGBB`）格式。
*   **单一静态命名空间（`AppTokens`）+ 模式扩展（`LiquidGlassTheme`）**：
    *   直接在 `AppTokens` 中原地替换旧 Warm Mineral 常量，不另建第二套静态类。
    *   `LiquidGlassTheme extends ThemeExtension<LiquidGlassTheme>` 仅承载随 `GlassThemeMode`（`clear` / `skyBlue`）变化的表面 Token，并提供 `LiquidGlassTheme.of(BuildContext)` 在独立 Widget 测试未注入扩展时静默回退 `LiquidGlassTheme.clear`。

| 分类 | Token 名称 | 色值（Hex / Flutter ARGB） | 适用场景 |
| :--- | :--- | :--- | :--- |
| 固定文字 | `inkPrimary` / `inkSecondary` / `inkMuted` | `#0F172A` / `#334155` / `#475569` | 主标题与分段激活底 / 次级正文 / 辅助文字下限 |
| 固定语义 | `accentBlue` / `accentCyan` | `#0A84FF` / `#38BDF8` | 进行中进度条、画布选框与手涂画笔、高亮边框 |
| 固定语义 | `accentEmerald` / `accentEmeraldLight` | `#0E8A57` / `#10B981` | 完成态、翠绿主导出按钮渐变 |
| 固定语义 | `accentAmber` / `accentAmberText` | `#D97706` / `#9A5700` | 高风险边框与图标 / 浅琥珀底文字（WCAG AA `>5.5:1`） |
| 固定语义 | `accentRed` | `#C81E1E` | 失败、加密拦截、错误提示 |
| 双色表面 | `pageGradient` | `clear`: `#F6FAFF → #EDF5FF`<br>`skyBlue`: `#E6F4FF → #DFF2FF` | 页面全屏背景渐变 |
| 双色表面 | `cardGradient` | `clear`: `#F2FFFFFF → #E6F1F8FF`<br>`skyBlue`: `#EBEDF7FF → #DECEE9FF` | 单层玻璃卡片内实外透渐变 |
| 双色表面 | `canvasBg` | `clear`: `#E2ECF7`<br>`skyBlue`: `#D4E7FA` | 画布视口对比底色（衬托白底扫描件/PDF） |
| 双色边框 | `cardBorder` / `cardTopHighlight` | `#170F172A` / `#D9FFFFFF` | 卡片 1px 描边与顶边镜面高光 |

*   **全局组件主题与单次动画**：
    *   `AppTokens.buildTheme([GlassThemeMode mode = GlassThemeMode.clear])` 统一配置 `segmentedButtonTheme`（选中底色 `#0F172A`、前景色纯白），覆盖全 App 全部 4 处 `SegmentedButton`（画布工具栏、PDF 预设、词库 Tab、新增外观色调）；同步配置 `appBarTheme`（透明底）、`dialogTheme`、`bottomSheetTheme`、`filledButtonTheme` 与 `outlinedButtonTheme`（最小热区 `48 × 48dp`）。
    *   在 `MaterialApp` 直接配置 `themeAnimationDuration`（通过 `View.of(context).platformDispatcher.accessibilityFeatures.disableAnimations` 判定：开启减动画时为 `Duration.zero`，否则 `Duration(milliseconds: 150)`），由 `LiquidGlassTheme.lerp` 在单次传递中同步过渡背景、卡片与画布；`GlassPageScaffold` 使用无状态 `DecoratedBox` 而非 `AnimatedContainer`，消除双重动画叠加。
*   **跨页共享原语（`lib/ui/widgets/liquid_glass_widgets.dart`）**：
    *   `GlassPageScaffold`：`AnnotatedRegion<SystemUiOverlayStyle>`（透明系统栏 + 深色图标）→ 全屏 `DecoratedBox`（渲染 `pageGradient`）→ `Scaffold(backgroundColor: Colors.transparent, appBar: ..., bottomNavigationBar: ..., body: SafeArea(...))`，保障 `AppBar` 与 `ScaffoldMessenger`（`SnackBar`）祖先链完整。
    *   `GlassCard`：单层 `radius 16` 玻璃容器，方向渐变 + 1px 描边 + 1px 顶边高光 + 单层柔影，支持 `highlighted` 与 `amberRisk` 变体；Android 端不调用 `BackdropFilter`。
    *   `BrandLogoV4`：纯 Dart `CustomPainter` 按 `64 × 64` 基准网格绘制方案 4 矢量标：底板 `Rect(4, 4, 56, 56)` `rx=16`（渐变 `#FFFFFF → #DCEEFF`，描边 `#93C5FD` `1.5px`）、上文档线 `Rect(15.5, 17.5, 22, 5.4)` `rx=2.7`（`#94A3B8 @ 62%`）、中央涂黑主条 `Rect(15.5, 28.0, 33, 8.6)` `rx=4.3`（`#0A84FF`）、下文档线 `Rect(15.5, 41.8, 18, 5.4)` `rx=2.7`（`#94A3B8 @ 62%`）、右下安全点 `Circle(44, 44.5, r=4.8)`（`#10B981`）。

### 3. 零依赖本地偏好持久化（`lib/core/preferences/ui_preferences_repository.dart`）

*   抽取共享轻量原子写工具 `writeFileAtomic(File target, String content)`（供 `UiPreferencesRepository` 与既有 `RedactionStatsRepository` 共用）：写入同目录 `.tmp` 并 `flush`，在 POSIX（Android/iOS）直接调用 `tmp.rename(target.path)` 保持原子替换，仅在 Windows 宿主测试环境下于重命名失败时降级先删后重命名。
*   `UiPreferencesRepository` 直接加载与保存 `GlassThemeMode`（不建单字段 DTO），路径固定 `${paths.dataDir}/ui_prefs.json`（Android `noBackupFilesDir` / iOS `isExcludedFromBackup`），JSON 格式 `{"schema_version": 1, "glass_theme": "clear" | "skyBlue"}`。
*   内部维护单通道串行写（latest-value-wins future chain），防止快速连点切换色调产生并发写 `.tmp` 竞争；文件缺失、IO 异常或 JSON 损坏时 Fail-Safe 回退 `GlassThemeMode.clear`。
*   冷启动连续性：首帧不等待 `ui_prefs.json` 磁盘读取、直接渲染 `clear`（与原生 `#F6FAFF` 启动页一致），`initState()` 异步读取完成后若为 `skyBlue` 则通过 `MaterialApp.themeAnimationDuration` 在 150ms 内平滑过渡。

### 4. 四大页面改造与隐私/导出不变量

#### 4.1 `HomeScreen`
*   外层切换为 `GlassPageScaffold`，顶栏图标替换为 `BrandLogoV4(size: 36)`；移除顶部绿色宣传条（`零联网 · 零危险权限 · 原图不落盘`）与多余副标题。
*   导入主卡改用 `GlassCard`，空态引导文案统一为「选择文件或拍照开始」；保留全部既有测试 `Key`（含 `btn_open_settings`、`btn_pick_media`、`btn_pick_photos`、`btn_pick_documents`、`btn_import_clipboard`、`btn_capture_paper`、`banner_signing_expiry_warn`）。
*   保留 iOS 专属 `IosPasteControlView`（系统剪贴板原生粘贴控件，为防点击劫持在推入新路由或加载态时条件卸载）位于 `GlassCard` 外部的独立非滚动区域，严格维持零裁剪、零阴影约束。

#### 4.2 `RedactionPreviewScreen`、`VirtualizedMaskCanvas` & `RedactionSessionController`
*   **画布对比度与配色**：`VirtualizedMaskCanvas` 视口背景改为 `theme.canvasBg`（`#E2ECF7` / `#D4E7FA`），文档预览外加 `1px` 淡墨描边与轻阴影；选框 `selectedStroke` 与手涂画笔 `draftFill` 迁移至 `accentBlue (#0A84FF)`；疑似高风险框描边对齐 `accentAmber (#D97706)`。
*   **全批次高风险导出门禁（不自动篡改 `excludedFromExport`）**：
    *   在 `RedactionSessionController` 中新增统一判定 `bool hasBlockingSuspectsForPage(DocumentEntry doc, PageEntry page)`，保留既有相机照片豁免逻辑（`!(doc.header?.hasCameraExif == true && s.reason == ReviewReason.headerOrPageLowOcrConf)`）。
    *   新增只读属性 `int get includedPageCount` 与 `bool get hasAnyUnreviewedIncludedSuspects`（扫描所有有效文档中 `!page.excludedFromExport` 的页面是否存在 `hasBlockingSuspectsForPage(doc, page)`）。
    *   `_triggerExport(String action)` 调整执行顺序：① 若需 PDF 导出预设则先弹出 `_pickPdfExportPreset()` 完成页码勾选与 DPI 选择；② 校验 `includedPageCount == 0` 时提示「请至少保留 1 页再导出」并中止（避免底层 `commitAllExports()` 因 `outPaths.isEmpty` 抛出 `errExportWriteFailed`）；③ 校验 `hasAnyUnreviewedIncludedSuspects` 为 `true` 且未确认时，进入既有 `_confirmingRiskExport` 二次确认门禁（单页/多页统一，杜绝 PDF 选页弹窗绕过风险检查）。
    *   队列卡片中 `hasBlockingSuspectsForPage == true` 的页面展示 `#D97706` 琥珀边框与 `#9A5700` 待复核徽标；单页高风险态在顶部风险提示条与底部确认条采用琥珀边框。
*   **页面内私有组件与列表性能**：
    *   `_DynamicProgressCapsule`（私有）与 `_statusToast` 放入画布顶部单一 `Column` 槽位消除坐标重叠；保留 `VoidCallback? onCancel` 绑定 `ctrl.cancelDetection`，空闲态卸载（零常驻动画）。
    *   `_EmeraldCtaButton`（私有）高度 `48dp`、`radius 14`，支持 `enabled`（翠绿渐变）、`warning`（琥珀复核门禁态）与 `disabled`（幽灵玻璃弱态）。
    *   将 `_buildThumbnailQueueCards` 与 `_buildFilmstripChips` 从全量 `ListView(children: ...)` 改为 `ListView.builder` 按需构建与解码。
    *   文案收口：精简「PDF 导出选项（纯光栅化 · 零底层文本残留）」→「PDF 导出选项」，「未检测到自动敏感项 · 可直接导出或切换「涂黑画笔」手动补涂」→「未检测到自动敏感项」。

#### 4.3 `SettingsScreen`
*   外层切换为 `GlassPageScaffold`，分区卡片改为单层 `GlassCard`；移除「本地保护概览」中 `_StatMetric` 的内部底盒，改用 `1px` 淡墨竖线分隔的三列排版。
*   新增「外观色调」`GlassCard`，内置 `SegmentedButton<GlassThemeMode>`（`Key('seg_glass_theme')`），选中值直接读取 `LiquidGlassTheme.of(context).mode`（避免 `MaterialPageRoute` 推入后传值冻结），回调 `ValueChanged<GlassThemeMode>? onThemeModeChanged` 设为可选以兼容既有测试。
*   保留「加密词库」入口、「临时导出缓存」、「零权限验真」（展示网络/存储/相机/生物识别权限状态的只读键值表）及 iOS `prov != null`（iOS 个人自签证书剩余有效期元数据）倒计时卡片；诊断标题精简为「离线运行诊断」；页脚版本号更新为 `io.piiredactor.mobile · v0.4.0 (11)`。

#### 4.4 `VaultScreen` & `lib/main.dart`
*   词条列表文本包裹 `Semantics(label: '已加密词条', excludeSemantics: true, child: Text(_maskWord(w)))`，隔离系统无障碍树与视觉明文展示；删除等操作按钮保留无障碍 `tooltip`。
*   `VaultScreen` 在 `_VaultScreenState` 内部直接注册 `AppLifecycleListener`（移除 `main.dart` 中跨树透传的 `_hideVaultPlaintext`，仅保留可选参数 `hidePlaintextNotifier` 以兼容既有 Widget 测试）；通过局部 `_biometricAuthInProgress` 标志区分系统生物识别弹窗与真正切后台：
    *   `onInactive`：无条件执行 `_revealWords = false`；仅当 `!_biometricAuthInProgress` 时清空 `_inputController`、`_searchController` 与 `_searchQuery` 并取消焦点。
    *   `onPause` / `onHidden`：无论当前是否已解锁（移除既有 `&& _revealWords` 守卫）也无论生物识别状态，无条件执行 `_revealWords = false` 并清空输入框、搜索框与焦点。

### 5. Android 原生适配（Adaptive Icon、冷启动与 Edge-to-Edge）

*   **Adaptive Icon（`minSdk = 29`）**：
    *   新建渐变背景 `@drawable/ic_launcher_background_gradient`（`#FFFFFF → #DCEEFF`）与 108dp 矢量前景 `@drawable/ic_launcher_foreground_v4`（将方案 4 的 3 条文档线与 `#10B981` 圆点按 `72/56` 比例映射至 `108 × 108` 画布的中心 `72dp` 安全区：`18..90`）。
    *   更新 `mipmap-anydpi-v26/ic_launcher.xml` 指向上述两个 Drawable；清理旧暖岩陶土孤儿资源 `drawable-xxxhdpi/ic_launcher_foreground.png`、低版本死资源 `values/ic_launcher_background.xml` 与过时 `mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher.png`（或以方案 4 PNG 覆盖）。
*   **统一浅冰白冷启动（修复 Android 12–15 深色模式优先级失效）**：
    *   **删除 `android/app/src/main/res/values-night/styles.xml`**（避免 `-night` 优先级覆盖 `-v31` 导致深色模式忽略 SplashScreen 配置）以及低版本冗余 `drawable-v21/launch_background.xml`。
    *   更新 `values/styles.xml` 中 `LaunchTheme` 与 `NormalTheme` 均为 `Theme.Light.NoTitleBar` + `#F6FAFF` 背景，更新 `drawable/launch_background.xml` 为 `#F6FAFF` 底色 + 居中 `@drawable/ic_launcher_foreground_v4`。
    *   新增 `values-v31/styles.xml` 配置 `android:windowSplashScreenBackground = #F6FAFF` 与 `android:windowSplashScreenAnimatedIcon = @drawable/ic_launcher_foreground_v4`（108dp / 72dp 安全区天然匹配 Android 12+ SplashScreen 圆形裁切）。
*   **Edge-to-Edge 透明系统栏（API 29–35 全覆盖）**：
    *   在 `MainActivity.kt` 的 `onCreate` 中调用 `WindowCompat.setDecorFitsSystemWindows(window, false)`，对 API 29–34 显式设置 `window.statusBarColor = Color.TRANSPARENT`、`window.navigationBarColor = Color.TRANSPARENT` 与 `window.isNavigationBarContrastEnforced = false`，并通过 `WindowInsetsControllerCompat` 设置 `isAppearanceLightStatusBars = true` 与 `isAppearanceLightNavigationBars = true`（复用既有 AndroidX Core，不新增 Gradle 依赖、不改 `AndroidManifest.xml` 权限）。

## Alternatives Considered

### Alternative A: 将首页重构为桌面式常驻批量队列（`QueueRow` 工作台）

*   **Pros**: 视觉形态与桌面端 v1.3 几乎 1:1 对齐，支持在首页直接勾选多文件并点击底栏批量导出。
*   **Cons**: 需要持久化保存输入原图/PDF 或长期持有跨页面句柄，直接违背移动端「原图不落盘、仅会话期持有只读 FD」的隐私红线；手机竖屏上多出一层列表到画布的来回跳转，增加状态机复杂度与回归面。
*   **Reason for Rejection**: Rejected by author: 保持现有「首屏纯导入 → 会话即画布」零落盘架构，将复核琥珀提示与翠绿导出 CTA 落在画布会话流内即可满足安全与视觉目标。

### Alternative B: Dart 层按平台分支维护两套主题（Android 清透冰玻、iOS 暂留暖岩陶土）

*   **Pros**: iOS 在补齐原生图标与启动页之前，Dart 界面与原生图标保持旧版一致。
*   **Cons**: 需要在 `theme.dart` 与全部 4 个页面中散落平台条件分支，维护双份色值与样式，待下一阶段改 iOS 时又必须全部拆除。
*   **Reason for Rejection**: Rejected by author: 共享 Dart UI 保持单一真相源，仅将平台原生资源与打包门禁验收按 Android 先行、iOS 后行的节奏切分。

### Alternative C: 通过页面构造函数逐层透传 `GlassThemeMode`

*   **Pros**: 数据依赖在构造函数签名上显式可见。
*   **Cons**: 所有 4 个页面、画布子组件、导出弹窗及 BottomSheet 均需修改构造函数签名，且 `MaterialPageRoute` 推入后的路由在父级重建时不会刷新传参，同时破坏现有独立 Widget 测试。
*   **Reason for Rejection**: Rejected by author: 采用 `ThemeExtension<LiquidGlassTheme>` 挂载至 `ThemeData`，弹窗、推入路由与子组件均可经 `BuildContext` 实时读取，未注入时回退默认冰白。

### Alternative D: 在 Android 端实现通知栏脱敏进度条

*   **Pros**: 用户切出 App 时仍可在系统下拉通知栏看到后台进度。
*   **Cons**: Android 13+（API 33+）必须声明并动态申请 `POST_NOTIFICATIONS` 权限，直接触发 `verify_apk_gates.py` 权限白名单拦截，同时引入首次使用权限弹窗。
*   **Reason for Rejection**: Rejected by author: 脱敏交互聚焦于画布页内，不实现通知栏进度，仅保留应用内顶部动态进度胶囊以维持零新增权限约束。

### Alternative E: 在 Android 卡片与列表项使用实时 `BackdropFilter(sigma: 18)`

*   **Pros**: 可呈现底层内容穿透卡片的实时高斯模糊效果。
*   **Cons**: 在中端 Android GPU 的长列表滚动和双指缩放画布中易掉帧，且在 Skia/Impeller 下存在离屏合成内存与边缘伪影风险。
*   **Reason for Rejection**: Rejected by author: Android 端按桌面端 v1.3 移动端 Handoff 规范采用半透明方向渐变 + 1px 顶边镜面高光 + 单层柔影方案，避免实时模糊导致的滚动与缩放掉帧。

### Alternative F: 检测完成后自动修改 `page.excludedFromExport = true` 隔离高风险页

*   **Pros**: 在多页队列中默认取消勾选高风险页，与桌面端勾选行为表面一致。
*   **Cons**: 混淆「用户手动排除页」与「系统风险隔离」两个正交状态，引发全页高风险死锁（`outPaths.isEmpty` 抛 `errExportWriteFailed`）、PDF 选页弹窗 `FilterChip` 绕过校验、`appendHandles()` 1→N 页状态不一致以及取消/放行后状态恢复歧义。
*   **Reason for Rejection**: Rejected by author (per Stage 8 Zoom Out convergence): 保持 `excludedFromExport` 纯粹由用户控制，对高风险页用琥珀边框高亮，并将全批次 `hasAnyUnreviewedIncludedSuspects` 校验放在选页之后统一走确认门禁。

--------------------------------------------------------------------------------

## Non-Functional Requirements

*   **Security & Privacy**:
    *   `ui_prefs.json` 仅存储 `schema_version` 与枚举字符串 `clear` / `skyBlue`，严禁写入文件名、路径、明文或统计信息；存放于 `noBackupFilesDir`（Android）/`isExcludedFromBackup`（iOS）。
    *   `VaultScreen` 词条文本强制包裹 `Semantics(label: '已加密词条', excludeSemantics: true)`，阻断解锁明文态通过无障碍节点树外泄；页面内 `AppLifecycleListener` 在 `onInactive` 强制重新掩码（非生物识别弹窗时清空输入），在 `onPause`/`onHidden` 无条件重新掩码并清空输入框与搜索框。
    *   `AndroidManifest.xml` 权限集合保持零新增（与基线完全一致，严禁引入 `POST_NOTIFICATIONS`、`INTERNET`、`SYSTEM_ALERT_WINDOW`）。
    *   日志与诊断面板延续零明文红线，不记录任何路径、URI、文件名或词条原文。
*   **Performance & Latency**:
    *   Android 列表与画布禁用逐项实时 `BackdropFilter`；画布缩略图队列与胶片条改为 `ListView.builder` 按需解码，避免多页 PDF 一次性解码峰值，以 60fps 流畅滚动为设计目标。
    *   空闲态不挂载 `_DynamicProgressCapsule`（零常驻动画帧消耗）；主题与界面过渡动画响应系统无障碍「移除动画」设置（`Duration.zero`）。
    *   冷启动首帧不等待 `ui_prefs.json` 磁盘 IO，保持零启动阻塞。
*   **Compatibility & Rollback**:
    *   `ui_prefs.json` 缺失、格式错误或未知枚举值时静默回退 `GlassThemeMode.clear`，不影响既有 `stats.json` 与 `.piivault` 词库数据。
    *   保留全部既有 Widget 测试 `Key` 及 iOS 专属组件（`IosPasteControlView`、自签倒计时卡片）行为契约。
    *   工作流 1（安全与导出门禁）与工作流 2（UI 与 Android 原生资源）独立提交，回滚 UI 提交不会连带回退词库隐私或高风险导出修复。

--------------------------------------------------------------------------------

## Additional Resources

*   前置评审 RFC：[./pii-redactor-mobile-liquid-glass-ui-rfc.md](./pii-redactor-mobile-liquid-glass-ui-rfc.md)
*   Android 基线设计文档：[./pii-redactor-mobile.md](./pii-redactor-mobile.md)
*   桌面端同级仓库视觉参考（仅作只读源参考）：`../pii-redactor/reports/20261223_pii-redactor_清透冰玻UI设计规范与移动端Handoff.md`、`../pii-redactor/assets/app_icon_c.png`

## Future Improvements

*   **iOS 原生清透冰玻收尾（Phase 2b）**：生成 1024×1024 不透明方案 4 `AppIcon`、更新 `LaunchScreen.storyboard` 冰白启动图、评估顶栏/底栏 `BackdropFilter(sigma: 18)` 与 `CupertinoContextMenu` 适配，并跑通 `verify_ipa_gates.py` 与无头 Simulator 测试。

--------------------------------------------------------------------------------

## Detailed Implementation Plan

### Target Files to Create/Modify

#### 工作流 1 · 安全与导出门禁加固（独立提交）

##### 1. `lib/core/session_controller.dart` (Modify)

*   **Type / Scope**: Core Session & Export State Machine (`lib/core/`)
*   **Proposed Changes**:
    *   新增 `bool hasBlockingSuspectsForPage(DocumentEntry doc, PageEntry page)`：复用现有相机照片豁免规则（`!(doc.header?.hasCameraExif == true && s.reason == ReviewReason.headerOrPageLowOcrConf)`）。
    *   新增只读属性 `int get includedPageCount`（统计全部有效文档中 `!page.excludedFromExport` 的页数）与 `bool get hasAnyUnreviewedIncludedSuspects`（扫描全部待导出页是否存在 `hasBlockingSuspectsForPage(doc, page)`）。
    *   保持 `_runProgressiveDetection(int gen)`（L501–600）与 `page.excludedFromExport` 语义纯粹，不自动篡改用户勾选状态。

##### 2. `lib/ui/canvas/redaction_preview_screen.dart` (Modify — 导出门禁部分)

*   **Type / Scope**: Export Pre-Flight Gate
*   **Proposed Changes**:
    *   调整 `_triggerExport(String action)` 顺序：对含 PDF 的非复制导出先执行 `_pickPdfExportPreset()`；返回后先检查 `controller.includedPageCount == 0`（弹出提示「请至少保留 1 页再导出」并中止），再检查 `controller.hasAnyUnreviewedIncludedSuspects` 触发既有 `_confirmingRiskExport` 二次确认门禁，修复仅查 `activePage` 与 PDF 选页弹窗绕过漏洞。

##### 3. `lib/ui/vault/vault_screen.dart` & `lib/main.dart` (Modify — 词库隐私部分)

*   **Type / Scope**: Encrypted Vault Privacy & Lifecycle Hardening
*   **Proposed Changes**:
    *   `vault_screen.dart`：词条文本包裹 `Semantics(label: '已加密词条', excludeSemantics: true, child: Text(_maskWord(w)))`，操作按钮保留无障碍 `tooltip`。
    *   `vault_screen.dart`：在 `_VaultScreenState` 注册页面内 `AppLifecycleListener`（保留可选 `hidePlaintextNotifier` 参数兼容旧测试）；增加 `_biometricAuthInProgress` 标志包裹 `_requireBiometricAuth`：`onInactive` 强制 `_revealWords = false`，仅在 `!_biometricAuthInProgress` 时清空输入框/搜索框；`onPause`/`onHidden` 无条件置 `_revealWords = false`、清空 `_inputController`/`_searchController`/`_searchQuery` 并失焦（移除既有 `&& _revealWords` 限制）。
    *   `main.dart`：移除冗余的 `_hideVaultPlaintext` 字段与跨树转发（若保留构造兼容则仅在测试注入）。

---

#### 工作流 2 · 清透冰玻 UI 与 Android 原生适配（独立提交）

##### 4. `lib/core/io/atomic_file_writer.dart` (Create) & `lib/core/stats/redaction_stats_repository.dart` (Modify)

*   **Type / Scope**: Core Persistence Helper (`lib/core/`)
*   **Proposed Changes**:
    *   提供 `Future<void> writeFileAtomic(File target, String content)`：创建父目录 → 写 `${target.path}.tmp` 并 `flush` → 直接 `tmp.rename(target.path)`（POSIX 原子替换），仅在 Windows 宿主测试抛出 `FileSystemException` 时降级先删目标再重命名。
    *   让 `RedactionStatsRepository._writeAtomic` 复用该工具。

##### 5. `lib/core/preferences/ui_preferences_repository.dart` (Create)

*   **Type / Scope**: Core Data Layer (`lib/core/`，计入 `>= 85%` 覆盖率门禁)
*   **Proposed Changes**:
    *   定义 `enum GlassThemeMode { clear, skyBlue }`。
    *   实现 `UiPreferencesRepository(NativeHostBridge bridge)`，提供 `Future<GlassThemeMode> load()` 与 `Future<void> save(GlassThemeMode mode)`；路径为 `${(await bridge.getRuntimePaths()).dataDir}/ui_prefs.json`，Schema 为 `{"schema_version": 1, "glass_theme": "clear" | "skyBlue"}`。
    *   通过 `writeFileAtomic` + 单通道串行写（latest-value-wins）落盘；文件缺失、IO 异常、JSON 损坏或未知枚举值时回退 `GlassThemeMode.clear`。

##### 6. `lib/ui/theme.dart` (Modify)

*   **Type / Scope**: Shared Flutter Design Tokens & Theme
*   **Proposed Changes**:
    *   导出 `GlassThemeMode`；原地将 `AppTokens` 中的旧 Warm Mineral 常量替换为清透冰玻固定语义色（见 Technical Plan §2 表格），不新增第二套静态 Token 类；透明度统一用 `.withValues(alpha: ...)`。
    *   新增 `LiquidGlassTheme extends ThemeExtension<LiquidGlassTheme>`（`copyWith`、`lerp`、`LiquidGlassTheme.of(BuildContext)` 回退 `LiquidGlassTheme.clear`），承载双色调 `mode`、`pageGradient`、`cardGradient`、`canvasBg`、`cardBorder`、`cardTopHighlight`。
    *   更新 `AppTokens.buildTheme([GlassThemeMode mode = GlassThemeMode.clear])`：挂载 `LiquidGlassTheme`，全局配置 `segmentedButtonTheme`（选中底色 `#0F172A`、前景色纯白）、透明 `appBarTheme`、`filledButtonTheme`、`outlinedButtonTheme`、`dialogTheme` 与 `bottomSheetTheme`。
    *   移除旧 `BrandShutterLogo` 与 `_ShutterLogoPainter`。

##### 7. `lib/ui/widgets/liquid_glass_widgets.dart` (Create)

*   **Type / Scope**: Multi-Screen Shared Flutter Primitives
*   **Proposed Changes**:
    *   `GlassPageScaffold`：`AnnotatedRegion<SystemUiOverlayStyle>`（透明状态栏/导航栏 + 深色图标 + `systemNavigationBarContrastEnforced: false`）→ 无状态全屏 `DecoratedBox(gradient: theme.pageGradient)` → `Scaffold(backgroundColor: Colors.transparent, appBar: ..., bottomNavigationBar: ..., body: SafeArea(...))`。
    *   `GlassCard`：单层 `radius 16` 玻璃容器，方向渐变 + 1px 描边 + 1px 顶边高光 + 单层柔影，支持 `highlighted` 与 `amberRisk` 变体（Android 不调用 `BackdropFilter`）。
    *   `BrandLogoV4`：纯 Dart `CustomPainter` 按 Technical Plan §2 精确 `64 × 64` 几何参数绘制方案 4 矢量标。

##### 8. `lib/main.dart` (Modify — 主题与 Edge-to-Edge 部分)

*   **Type / Scope**: App Root State & Window Mode
*   **Proposed Changes**:
    *   引入 `package:flutter/services.dart`，在 `initState()` 中调用 `SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge)` 并通过 `UiPreferencesRepository(widget.bridge).load()` 异步加载 `GlassThemeMode _themeMode`（初始 `GlassThemeMode.clear`，用 `setState` 更新，不建冗余 `ValueNotifier`）。
    *   在 `MaterialApp` 上设置 `theme: AppTokens.buildTheme(_themeMode)` 与 `themeAnimationDuration: disableAnimations ? Duration.zero : const Duration(milliseconds: 150)`；将 `onThemeModeChanged` 回调传给 `SettingsScreen`。

##### 9. `lib/ui/home_screen.dart` (Modify)

*   **Type / Scope**: Home Intake Screen
*   **Proposed Changes**:
    *   切换为 `GlassPageScaffold`，顶栏图标改为 `BrandLogoV4(size: 36)`；移除顶部绿色宣传条与多余副标题。
    *   主导入卡改用 `GlassCard`，空态引导统一为「选择文件或拍照开始」；保留全部 7 个既有 `Key`（含 `banner_signing_expiry_warn`）及位于 `GlassCard` 外部的 iOS `IosPasteControlView`；错误与提示横幅色值对齐 `accentRed` / `accentAmber` / `accentAmberText (#9A5700)`。

##### 10. `lib/ui/canvas/virtualized_mask_canvas.dart` (Modify)

*   **Type / Scope**: Interactive Canvas Renderer
*   **Proposed Changes**:
    *   画布视口底色改为 `LiquidGlassTheme.of(context).canvasBg`（`#E2ECF7` / `#D4E7FA`）；白底文档预览外加 `1px` 淡墨描边与轻阴影。
    *   选框 `selectedStroke` 与手涂画笔 `draftFill` 改为 `AppTokens.accentBlue (#0A84FF)`；疑似框描边对齐 `AppTokens.accentAmber (#D97706)`。

##### 11. `lib/ui/canvas/redaction_preview_screen.dart` (Modify — 视觉与性能部分)

*   **Type / Scope**: Redaction Preview UI & List Performance
*   **Proposed Changes**:
    *   切换为 `GlassPageScaffold`，内嵌私有 `_DynamicProgressCapsule`（含 `VoidCallback? onCancel` 绑定 `ctrl.cancelDetection`，空闲卸载，与 `_statusToast` 放入顶部单一 `Column` 槽位消除重叠）与私有 `_EmeraldCtaButton`（支持 `enabled` / `warning` / `disabled` 三态）。
    *   `_buildThumbnailQueueCards` 与 `_buildFilmstripChips` 改为 `ListView.builder` 按需构建与解码；含阻塞性未复核项的队列卡片显示 `#D97706` 琥珀边框与 `#9A5700` 徽标；精简 L175 与 L541 的冗余副标题。

##### 12. `lib/ui/settings/settings_screen.dart` (Modify)

*   **Type / Scope**: Settings Screen
*   **Proposed Changes**:
    *   切换为 `GlassPageScaffold` 与单层 `GlassCard`；移除 `_StatMetric` 内部底盒改为 `1px` 淡墨竖线三列排版。
    *   新增「外观色调」`GlassCard` 与 `SegmentedButton<GlassThemeMode>`（`Key('seg_glass_theme')`），选中值直接读取 `LiquidGlassTheme.of(context).mode`，新增可选 `ValueChanged<GlassThemeMode>? onThemeModeChanged`。
    *   保留「加密词库」、「临时导出缓存」、「零权限验真」与 iOS `prov != null` 自签倒计时卡片；诊断标题精简为「离线运行诊断」；页脚版本号更新为 `io.piiredactor.mobile · v0.4.0 (11)`。

##### 13. `lib/ui/vault/vault_screen.dart` (Modify — 视觉部分)

*   **Type / Scope**: Encrypted Vault Screen UI
*   **Proposed Changes**:
    *   切换为 `GlassPageScaffold` 与 `GlassCard`，标题精简为「加密词库」，色值统一对齐 `AppTokens` 与 `LiquidGlassTheme`。

##### 14. `pubspec.yaml` & `assets/icon/app_icon.png` (Modify / Delete)

*   **Type / Scope**: Package Metadata & Brand Asset Cleanup
*   **Proposed Changes**:
    *   `version` 从 `0.3.7+10` 递增至 `0.4.0+11`。
    *   已核验 `scripts/verify_apk_gates.py` 与 `scripts/verify_ipa_gates.py` 均不引用 `assets/icon/app_icon.png`；确认 `test/` 无硬引用后从 `pubspec.yaml` 移除该资产声明并删除旧位图文件。

##### 15. `android/app/src/main/kotlin/io/piiredactor/mobile/MainActivity.kt` (Modify)

*   **Type / Scope**: Android Activity Edge-to-Edge Chrome
*   **Proposed Changes**:
    *   在 `onCreate()` 中调用 `WindowCompat.setDecorFitsSystemWindows(window, false)`；在 API 29–34 显式设置 `window.statusBarColor = Color.TRANSPARENT`、`window.navigationBarColor = Color.TRANSPARENT` 与 `window.isNavigationBarContrastEnforced = false`；通过 `WindowInsetsControllerCompat` 启用深色状态栏与导航栏图标（不新增 Gradle 依赖或权限）。

##### 16. Android Adaptive Icon 与 Splash 资源组 (Create / Modify / Delete)

*   **Files**:
    *   `android/app/src/main/res/drawable/ic_launcher_background_gradient.xml` (Create)
    *   `android/app/src/main/res/drawable/ic_launcher_foreground_v4.xml` (Create)
    *   `android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml` (Modify)
    *   `android/app/src/main/res/drawable/launch_background.xml` (Modify)
    *   `android/app/src/main/res/values/styles.xml` (Modify)
    *   `android/app/src/main/res/values-v31/styles.xml` (Create)
    *   `android/app/src/main/res/values-night/styles.xml` (Delete — 避免 `-night` 优先级覆盖 `-v31`)
    *   `android/app/src/main/res/values/ic_launcher_background.xml` (Delete — `minSdk = 29` 死资源)
    *   `android/app/src/main/res/drawable-v21/launch_background.xml` (Delete — `minSdk = 29` 冗余副本)
    *   `android/app/src/main/res/drawable-xxxhdpi/ic_launcher_foreground.png` (Delete — 旧暖岩陶土孤儿资源)
    *   `android/app/src/main/res/mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher.png` (Delete 或以方案 4 PNG 同步替换)
*   **Proposed Changes**:
    *   Adaptive Icon 背景渐变 `#FFFFFF → #DCEEFF`，前景 108dp VectorDrawable 将方案 4 元素精确置于中心 `72dp` 安全区。
    *   `values/styles.xml` 的 `LaunchTheme` 与 `NormalTheme` 统一为 `Theme.Light.NoTitleBar` + `#F6FAFF`；`launch_background.xml` 与 `values-v31/styles.xml` 统一引用 `#F6FAFF` 与 `@drawable/ic_launcher_foreground_v4`。

##### 17. 自动化测试套件 (Create / Modify)

*   **Files**:
    *   `test/core/ui_preferences_repository_test.dart` (Create)
    *   `test/core/session_controller_risk_export_test.dart` (Create)
    *   `test/` 下既有首页、设置页、词库页、画布页 Widget 测试文件（编码阶段起手先跑 `flutter test` 定位并更新受文案收口影响的断言，补充双色调切换、0ms 减动画、`VaultScreen` `Semantics` 隔离与 `onInactive`/`onHidden` 生物识别守卫断言）

### Verification Plan

*   **Formatting & Static Analysis**:
    *   `dart format --output=none --set-exit-if-changed lib test`
    *   `flutter analyze --fatal-infos --fatal-warnings`
*   **Unit & Widget Tests + Core Coverage Gate**:
    *   `flutter test --coverage`
    *   `python3 scripts/check_lcov_threshold.py coverage/lcov.info --include lib/core/ --min-line-rate 0.85`
*   **Android Native Unit Tests**:
    *   `(cd android && ./gradlew testDebugUnitTest)`
*   **Android Release APK Build & Hard Gates**:
    *   `flutter build apk --release --target-platform android-arm64`
    *   `python scripts/verify_apk_gates.py --profile v0.3 build/app/outputs/flutter-apk/app-release.apk`（验证权限白名单零新增、`allowBackup=false`、16 KB 对齐、APK `<= 65 MB`、许可与 5 模型 SHA-256 全部通过）。
*   **Android 真机 / 模拟器 6 项视觉与交互冒烟核验（对齐桌面端 v1.3 移动端 Handoff 第 7 节）**:
    1. **零多余副标题**：首屏、空态、设置页无冗余营销或括号说明文案，设置页保留「零权限验真」。
    2. **双色调持久化与冷启动连续性**：设置页切换清透冰白 / 晴空冰蓝即时生效，强制终止进程并重新冷启动后保持；系统深色/浅色模式下冷启动均无黑屏闪屏。
    3. **单选色系一致**：全 App 4 处分段单选激活态统一 `#0F172A`；3 键导航与手势导航下 Edge-to-Edge 透明系统栏与深色图标无遮挡。
    4. **Logo 统一**：桌面 Adaptive Icon（圆形/圆角矩形/Squircle 裁切）、冷启动页与首屏顶栏全部呈现方案 4 极简涂黑文档标。
    5. **性能与空态**：空闲隐藏进度胶囊（零常驻动画）；20 页 PDF 缩略图队列滑动以 `adb shell dumpsys gfxinfo io.piiredactor.mobile`（或 Flutter Performance Overlay）抽检无明显掉帧，画布白底文档边界清晰、选框与手涂为冰蓝色。
    6. **隐私与高风险导出红线**：开启 TalkBack 校验加密词库解锁态不朗读敏感词原文；生物识别弹窗出现时不误清输入，切后台立即重新掩码且清空输入框/搜索框；多页 PDF 在选页弹窗重新勾选高风险页后仍触发二次确认门禁，原件零修改。

--------------------------------------------------------------------------------

*Drafted & Revised with EGM*
