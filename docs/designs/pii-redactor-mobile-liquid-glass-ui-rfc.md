# pii-redactor-mobile v1.3 清透冰玻 UI 重构（Android 先行）

* **Author:** potongyou
* **Date:** 2026-12-23
* **Status:** RFC（7/7 Goldfish 评审收口，待正式设计 `/egm-draft`）

## Overview

本方案将 `pii-redactor-mobile` 的共享 Flutter UI（`HomeScreen`、`RedactionPreviewScreen`、`SettingsScreen`、`VaultScreen` 及画布绘制层 `VirtualizedMaskCanvas`）从旧版 Warm Mineral（暖岩陶土）体系迁移至 v1.3 清透冰玻（Clear Liquid Glass）设计规范，并率先完成 Android 原生视觉与打包门禁交付（Adaptive Icon、冷启动页、Android 15 Edge-to-Edge 与 APK 门禁）。

目标用户是在手机端对截图、照片或 PDF 做离线隐私涂黑的个人与办公用户。本次重构在保留现有「原图不落盘、会话即画布」零持久化架构与「零多余权限」红线的前提下，统一双端视觉语言、补齐双冰玻色调（清透冰白 / 晴空冰蓝）本地持久化、收口冗余文案，并修复代码库核验暴露的词库无障碍明文泄漏与多页高风险导出校验缺口。iOS 原生 `AppIcon`、`LaunchScreen.storyboard` 与 IPA 门禁留待后续阶段单独交付。

## Analysis

### 1. 代码库实测暴露的 6 项高优先级风险与差异

1. **高风险：多页与单页会话的「复核件默认不勾选导出」行为冲突（`egm-design`）**
   - 现状：`lib/core/session_controller.dart`（L578–583）中 `page.excludedFromExport` 默认始终为 `false`，且 `lib/ui/canvas/redaction_preview_screen.dart`（L240–261）的 `_triggerExport()` 仅检查当前页 `activePage` 的未复核项，会漏检同批次其他页面的未复核项。
   - 陷阱：若对单页会话（`totalPageCount == 1`）也自动设 `excludedFromExport = true`，由于单页会话不展示队列面板，用户无法重新勾选，点击导出会直接触发 `errExportWriteFailed`。
   - 方案：按会话页数分流——多页/多文档会话（`totalPageCount > 1`）自动将含未复核项的页面标记为 `excludedFromExport = true`（队列卡片琥珀边框 + 未勾选态，复核完成或点「放行」后自动恢复勾选）；单页会话保持可导出，但外框琥珀提示且主 CTA 降级为复核门禁态，`_triggerExport()` 改为扫描全部待导出页。

2. **严重隐私缺口：`VaultScreen` 无障碍节点明文泄漏（`egm-design`）**
   - 现状：`lib/ui/vault/vault_screen.dart`（L633–640）的 `Text(_maskWord(w))` 未做无障碍语义隔离。生物识别解锁显示明文（`_revealWords == true`）期间，敏感词原文会直接进入系统无障碍树（TalkBack / 第三方无障碍服务可读取）。
   - 方案：用 `Semantics(label: '已加密词条', excludeSemantics: true, child: Text(_maskWord(w)))` 包裹词条文本，使视觉展示与无障碍树解耦；同时在 `lib/main.dart`（L90–101）的 `AppLifecycleListener` 补挂 `onHidden`，覆盖 Android 14/15 多窗口与最近任务切屏。

3. **依赖与 Lint 门禁陷阱（`egm-codebase-details`）**
   - 仓库全局引入的是 `package:material_ui/material_ui.dart`（`pubspec.yaml` L12），而非 `package:flutter/material.dart`。
   - 规范代码示例中的 `.withOpacity(0.55)` 在 `flutter_lints: 6.0.0` 与 `--fatal-infos --fatal-warnings` 下会直接报错，必须统一改为 `.withValues(alpha: ...)`。
   - `lib/ui/theme.dart`（L48–107）未配置全局 `segmentedButtonTheme`，导致现有 4 处 `SegmentedButton` 回退到 M3 默认色而非深墨 `#0F172A`；`lib/ui/canvas/virtualized_mask_canvas.dart`（L251–310）仍硬编码旧陶土色 `AppTokens.terracotta` 作为选框和手涂画笔色，且白底文档容器无描边和阴影。

4. **Android 原生冷启动黑屏闪屏与 Edge-to-Edge 缺口（`egm-codebase-details`）**
   - `android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml` 的 `<background>` 引用纯色 `@color/ic_launcher_background`（`#EAE7DF`），无法承载 Logo 方案 4 的 `#FFFFFF → #DCEEFF` 渐变，需改为渐变 Drawable + 66% 安全区前景 VectorDrawable。
   - `values-night/styles.xml` 使用 `Theme.Black.NoTitleBar`，且缺少面向 Android 12–15（`targetSdk = 35`）的 `values-v31/styles.xml`，系统深色模式下冷启动会闪现纯黑屏。
   - `MainActivity.kt` 未调用 `WindowCompat.setDecorFitsSystemWindows(window, false)`，需在原生层与 Flutter 端 `GlassPageScaffold`（渐变底位于 `SafeArea` 之外 + 深色系统图标 `SystemUiOverlayStyle`）协同完成 Edge-to-Edge，无需新增 Gradle 依赖。

5. **画布顶栏重叠与缩略图列表性能（`egm-codebase-details`）**
   - `lib/ui/canvas/redaction_preview_screen.dart`（L694–765）中检测进度胶囊（`top: 10`）与 `_statusToast`（`top: 12`）占用同一 `Stack` 坐标，后台检测时触发提示会重叠。
   - 缩略图队列和胶片条目前使用全量 `ListView(children: ...)`，多页 PDF 会一次性触发全部缩略图解码，需改为按需构建的 `ListView.builder`。

6. **对比度与 iOS 兼容性边界（`egm-comprehension` / `egm-zoom-out`）**
   - `#D97706` 琥珀色在浅琥珀底（`#FEF3C7`）上文字对比度仅约 `3.0:1`，不满足 WCAG AA（`4.5:1`）。边框、图标和徽标用 `#D97706`，浅底文字统一用规范已定义的深琥珀 `#9A5700`（`>5.5:1`）。
   - 首页的 `IosPasteControlView`（`lib/ui/widgets/ios_paste_control_view.dart`）有防点击劫持硬约束（零裁剪、零阴影、不可滚动），升级首页样式时严禁将其包进 `GlassCard`。
   - 保留全部现有 `Key(...)` 标识与 `SettingsScreen` 中 `prov != null` 的 iOS 自签倒计时卡片，确保跨端回归测试与后续 iOS 阶段平滑衔接。

### 2. TRIZ 矛盾求解与理想最终结果（`egm-inventive-catalyst`）

| 矛盾点 | 冲突描述 | 求解模式 | 具体技术方案 | 次生权衡 |
| :--- | :--- | :--- | :--- | :--- |
| **玻璃质感 vs 60fps 滚动性能** | 实时 `BackdropFilter` 模糊在 Android 中端机长列表与缩放画布上易掉帧。 | 局部质量 / 物理替代 | Android 端用半透明方向渐变（`#F2FFFFFF → #E6F1F8FF`）+ 1px 顶边高光（`rgba(255,255,255,0.85)`）+ 1px 墨色细框 + 单层柔影模拟玻璃层次；列表切 `ListView.builder`。 | 少了底层动态内容的实时折射，但换来确定性 60fps 且无 GPU 模糊伪影。 |
| **零落盘单页会话 vs 复核件默认不勾选** | 规范要求复核件默认不勾选导出，但单页会话无队列可勾，直接排除会导致导出报错。 | 分割 / 动态化 | 按页数分流：多页会话自动排除高风险页并给 1 键放行；单页会话保留导出资格但加琥珀框与二次确认门禁，导出前校验所有待导出页。 | 会话控制器增加单页/多页分支，需补充两套单元测试。 |
| **主题持久化 vs 冷启动零延迟与零新依赖** | 启动时异步读 `ui_prefs.json` 晚于首帧渲染，若用户选了晴空冰蓝可能闪白；阻塞 `main()` 又拖慢冷启。 | 预先作用 / 连续性 | 第 0 帧直接渲染清透冰白（与原生启动页 `#F6FAFF` 同色），`initState()` 异步读盘后用 150ms 渐变平滑过渡到晴空冰蓝（亮度差约 4%，关闭系统动画时为 0ms）。 | 晴空冰蓝模式冷启动有一次极轻的 150ms 色调过渡，换来零冷启延迟与零新包依赖。 |
| **明文校对词库 vs 无障碍防泄密** | 解锁后用户需肉眼核对词条，但标准 `Text` 会把明文暴露给无障碍服务。 | 隔离 / 空间分离 | 保持屏幕视觉绘制 `_maskWord(w)`，同时通过 `Semantics(label: '已加密词条', excludeSemantics: true)` 屏蔽无障碍树中的原文节点。 | 读屏软件无法朗读具体敏感词（有意为之的安全边界；删除等操作按钮保留无障碍提示）。 |

* **理想最终结果（IFR）**：一套单一真相源的 Flutter 清透冰玻 UI，在 Android 端以零实时模糊开销维持 60fps，零新依赖实现双色调持久化，白底文档在画布上边缘清晰，无无障碍明文泄漏、无深色冷启黑闪、无新增危险权限，且全量通过现有 APK 与覆盖率门禁。

## Goals vs. Non-Goals

* **In-Scope Goals:**
  1. 将 `lib/ui/theme.dart`、4 个核心页面（首页、画布预览、设置、加密词库）、`VirtualizedMaskCanvas` 及弹窗/底板统一迁移至 v1.3 清透冰玻体系（清透冰白/晴空冰蓝、四色语义、全局 `#0F172A` 分段控件、去盒中盒套娃）。
  2. 新增零依赖 `UiPreferencesRepository`（`lib/core/preferences/ui_preferences_repository.dart`），在 `${paths.dataDir}/ui_prefs.json` 原子持久化双色调，单元测试覆盖率满足 `lib/core/ >= 85%`。
  3. 用纯 Dart 几何矢量 `BrandLogoV4` 替换旧版 `BrandShutterLogo`；更新 Android Adaptive Icon（渐变背景 Drawable + 66% 安全区前景 VectorDrawable）、`LaunchTheme` / `values-night` / `values-v31` 启动页与 `MainActivity.kt` Edge-to-Edge 透明系统栏。
  4. 落实隐私与交互收口：移除首页绿色宣传条及冗余副标题（保留设置页「零权限验真」键值卡片）；修补 `VaultScreen` 无障碍明文泄漏并补全 `onHidden` 自动上锁；重构应用内顶部动态进度胶囊（消除与 Toast 坐标重叠，空闲隐藏）；按单页/多页分流落地高风险琥珀框与导出校验；画布视口改用 `#E2ECF7` / `#D4E7FA` 冷灰蓝底色加文档 1px 描边与轻阴影。
  5. 全量通过 `dart format`、`flutter analyze --fatal-infos --fatal-warnings`、`flutter test --coverage`、`./gradlew testDebugUnitTest` 及 `python scripts/verify_apk_gates.py --profile v0.3 <apk>`。

* **Out-of-Scope Non-Goals:**
  1. 将 `HomeScreen` 重构为桌面式常驻批量队列（`QueueRow`）或持久化存储输入原图/PDF。
  2. 新增 Android 通知栏进度（`POST_NOTIFICATIONS`）、系统悬浮窗（`SYSTEM_ALERT_WINDOW`）或任何第三方 Pub / Gradle 依赖。
  3. iOS 原生 `AppIcon`、`LaunchScreen.storyboard`、Live Activities、Share Extension 及 IPA 门禁验收（留待下一阶段；仅保证共享 Dart 层不破坏现有 iOS 组件与测试）。
  4. 修改 OCR/ONNX/Vision 推理管线、PDF/PNG 烧录引擎或 `.piivault` 加密存储格式。

## Alternatives Weighed

1. **首页交互模型：保留会话即画布流 vs. 重构为桌面式批处理队列（`QueueRow`）**
   - 驳回队列模型（作者拍板）：会与移动端「原图不落盘、仅会话期持只读句柄」架构直接冲突，且在手机竖屏增加一次列表跳转与开发测试风险。
2. **双端代码切分：共享 Dart UI 单一主题源 vs. Dart 层按平台分支维护两套主题**
   - 驳回平台分支（作者拍板）：为短期过渡维护双套样式会引入无谓技术债，后续改 iOS 仍需拆除。
3. **主题状态传递：`ThemeExtension<LiquidGlassTheme>` 挂载至 `ThemeData` vs. 各页面构造函数逐层透传 `GlassThemeMode`**
   - 选用 `ThemeExtension`：弹窗、BottomSheet 与画布组件可直接通过 `BuildContext` 读取主题，且对现有独立 Widget 测试保持零参数向后兼容。
4. **Android 进度呈现：应用内顶部动态进度胶囊 vs. 增加 Android 通知栏进度**
   - 驳回通知栏进度（作者拍板）：Android 13+ 需新增 `POST_NOTIFICATIONS` 权限，破坏 APK 零多余权限门禁。
5. **Android 玻璃渲染：方向半透明渐变 + 1px 顶边高光 + 单层柔影 vs. 卡片/栏位实时 `BackdropFilter(sigma: 18)`**
   - 驳回 Android 列表/卡片实时模糊：避免中端机滚动与缩放画布掉帧，与规范第 5 节 Android 适配要求一致。
6. **高风险页默认不勾选导出：按单页/多页分流门禁 vs. 无条件全部默认 `excludedFromExport = true`**
   - 驳回无条件排除：单页会话无队列面板，无条件排除会导致用户无法取消排除并在导出时触发 `errExportWriteFailed`。

## Key Decisions & Staging for Next Steps

以下 3 项收口决策已全部锁定，直接带入 `/egm-draft`：

1. **`VaultScreen` 切后台自动上锁的清理深度（已锁定）**：
   - 切后台（`onInactive`/`onPause`/`onHidden`）除强制 `_revealWords = false` 重新掩码外，同步清空 `_inputController` 与 `_searchController` 中未保存的输入内容，防止系统切换缩略图或键盘缓存留存明文。
2. **`assets/icon/app_icon.png` 的去留（已锁定）**：
   - Flutter 渲染彻底改用纯 Dart 几何矢量 `BrandLogoV4`。设计/实现阶段先核查仓库内脚本与测试对该路径的引用：无引用则从 `pubspec.yaml` 移除该 PNG；若有外部脚本或测试引用，则用桌面端方案 4 的 `app_icon_c.png` 覆盖替换。
3. **版本号标注（已锁定）**：
   - `pubspec.yaml` 与设置页底栏版本号从 `0.3.7+10` 同步递增至 `0.4.0+11`，延续移动端版本线并避免与现有 `v0.3` APK 门禁 profile 命名冲突。
