# AGENTS.md — pii-redactor-mobile

- 项目定位：`pii-redactor` 移动端独立开源仓库（`MPL-2.0` 协议，与桌面仓 `D:\Projects\pii-redactor` 的 `AGPL-3.0-only` 物理隔离）
- 权威设计文档：
  - [docs/designs/pii-redactor-mobile.md](docs/designs/pii-redactor-mobile.md)（`Status: Approved`，唯一权威设计）
  - [docs/designs/concepts_brief_mobile.md](docs/designs/concepts_brief_mobile.md)（概念简报基线）
  - [reports/PII脱敏移动端_界面原型设计_20261214.html](reports/PII脱敏移动端_界面原型设计_20261214.html)（定稿视觉方案 A：Warm Mineral × Swiss Minimalism）
- 技术栈：`Flutter / Dart AOT`（双端共享 UI、画布、核心规则与纯 Dart 几何/PDF/PNG 封装）+ 薄原生桥接（Android Kotlin / Phase 2 iOS Swift，Pigeon 强类型通道）+ 单一官方 `onnxruntime-android:1.23.2` + `io.github.zxing-cpp:android:3.0.2`

## 约定与红线

1. **协议与仓库物理隔离红线**：
   - 本仓库采用 **`MPL-2.0`** 协议，**严禁引入** `PyMuPDF` / `MuPDF`（`AGPL-3.0-only`）、`PDFium`、`libheif` 或全量 `libopencv_java4.so`。
   - **严禁在移动端任务中修改桌面仓 `D:\Projects\pii-redactor` 的任何文件**（仅允许只读参考模型与基线文档）。
2. **隐私、样本与密钥隔离红线**：
   - `samples/`、真实用户文档/截图、签名密钥（`*.jks`、`*.keystore`、`key.properties`）以及离线模型二进制（`assets/models/*.onnx`）**严禁提交到 Git**。
   - 输入原图/PDF 全程零明文落盘（只读 FD / `Os.memfd_create` / 有界内存缓冲）；`MainActivity` 全局常驻 `FLAG_SECURE`；`android:allowBackup="false"`；词库解密失败必须 Fail-Closed 阻断。
   - 严禁把原始 `DISPLAY_NAME`、`content://` URI、识别明文或私有词条写入任何日志、`logcat` 或异常栈。
3. **零联网与 Android 15 `16 KB` 硬门禁**：
   - Release 清单必须移除 `INTERNET` 与 `ACCESS_NETWORK_STATE`，v0.1 零网络、零相机、零存储权限。
   - 任何 Release APK 产出必须通过 `python scripts/verify_apk_gates.py <apk>`（权限白名单、`allowBackup=false`、纯 Python ELF64 `16 KB` + `zipalign -c -P 16 4`、APK `≤ 65 MB`、许可与 5 模型 SHA-256 校验）。
4. **精确版本锁定与验证闭环**：
   - Gradle/Pub 依赖禁止使用 `+` 动态通配符；每次代码修改后必须运行对应的静态分析、单测或门禁脚本验证通过。
