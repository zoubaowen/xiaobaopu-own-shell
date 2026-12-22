# 小宝噗·自研独立版 · iOS 工程（起点）

本目录是在 Windows 上通过 `flutter create --platforms=ios` 生成的 iOS 平台工程，
已做以下品牌与接入准备：

- Info.plist：`CFBundleDisplayName = 小宝噗·自研独立版`，`CFBundleName = 小宝噗`
- Info.plist：`UIBackgroundModes = [audio]`（为听书后台/锁屏继续朗读预留）
- AppIcon.appiconset：15 个尺寸图标已由 `assets/branding/app_icon_source.png` 生成
- Bundle ID（模板生成）：`com.xiaobaokeji.xbpShell`（可在 Xcode 的 Signing & Capabilities 修改）
- Deployment Target：iOS 15.0
- Flutter 插件通过 Swift Package Manager 接入（模板未生成 Podfile）

**Windows 上只完成了工程生成、品牌资源与 Dart/原生接入代码，无法编译、签名、运行或真机测试 iOS。**

## 用 GitHub Actions 的免费 macOS Runner 云端编译（无需自己有 Mac）

仓库已提供 workflow：`.github/workflows/own-shell-ios.yml`。

- **免费额度**：GitHub 公开仓库使用 GitHub 托管 Runner 免费；私有仓库会消耗账户免费额度，且 macOS 按倍率计费，请先在 GitHub 账单页确认额度。
- **Runner 选择**：workflow 使用 `macos-15-intel`（Intel x64）。2026-12 实测首次用 `macos-latest`（GitHub 已指向 macOS 26 arm64）时，等待约 15 分钟后因“macOS arm64 容量限制、未能被托管 Runner 获取”而失败；改用 Intel 标签避免该队列。
- **触发方式**：
  1. 把仓库推到 GitHub（默认分支为 `main` 或 `master`）；
  2. 在仓库 **Actions → own_shell iOS unsigned build → Run workflow** 手动运行；
  3. 或推送改动到 `own_shell/**`、`xiaobaopu_core/**`、workflow 文件本身时自动运行。
- **Workflow 做了什么**：
  1. `actions/checkout` 拉取代码
  2. `dtolnay/rust-toolchain` 安装 Rust + `aarch64-apple-ios`
  3. `subosito/flutter-action` 安装 Flutter stable 并缓存
  4. `own_shell` 内 `flutter pub get`、`dart analyze lib test`、`flutter test`
  5. `bash own_shell/scripts/build_ios_core.sh`（`IOS_CORE_DEVICE_ONLY=1`，只构建真机静态库切片，节省时间）
  6. `flutter build ios --release --no-codesign --no-pub`
  7. 上传未签名 `Runner.app` 为 Actions Artifact（保留 14 天）
- **产物能做什么**：证明 iOS 工程、自研核心静态库、Flutter 插件在 macOS/Xcode 上能编译链接通过；可下载未签名 `Runner.app` 留档。
- **产物不能做什么**：**未签名，不能直接安装到 iPhone，也不能上传 App Store / TestFlight**；真机安装和上架仍需 Apple Developer 账号、证书、Provisioning Profile（后续可在 workflow 增加 `codesign`/`flutter build ipa` 步骤）。
- 静态库已通过 `ios/Flutter/OwnCore.xcconfig` 自动注入链接参数（Debug/Release 两个 xcconfig 都 include 它）：真机切片用 `libxiaobaopu_core_device.a`，模拟器切片用 `libxiaobaopu_core_sim.a`，并链接 `Security` / `SystemConfiguration` / `CoreFoundation` / `libiconv`。这样 CI 无需手工改 Xcode 工程即可链接。
- 构建静态库时脚本设置了 `CARGO_PROFILE_RELEASE_STRIP=none`，避免裁剪 FRB 导出符号导致 App 链接失败。
- 若 workflow 的 `channel: stable` 下载的 Flutter 版本与项目不兼容，可在 workflow 里改为 `flutter-version: '3.50.0'` 固定版本。
- **GitHub 实际运行记录（2026-12-22）**：已推送到 <https://github.com/zoubaowen/xiaobaopu-own-shell>。
  - 首次运行 run 50931623027（`macos-latest`，当时指向 macOS 26 arm64）未进入任何步骤，因 arm64 托管 Runner 容量不足排队约 15 分钟后获取失败。
  - 改用 `macos-15-intel` 后 run **50934203687** 成功：<https://github.com/zoubaowen/xiaobaopu-own-shell/actions/runs/50934203687>。全部步骤成功（Xcode 16.4；`flutter pub get`、`dart analyze`、`flutter test`、自研核心真机静态库构建、`flutter build ios --release --no-codesign`、上传 Artifact）。
  - 构建日志：`✓ Built build/ios/iphoneos/Runner.app (18.2MB)`；Artifact：`xiaobaopu-own-shell-ios-unsigned-2`（8,009,836 字节，保留 14 天）。
  - 下载后的 `Runner.app` 已校验：`Runner` 为 Mach-O arm64（cputype 16777228），`Info.plist`：显示名 `小宝噗·自研独立版`、Bundle 名 `小宝噗`、Bundle ID `com.xiaobaokeji.xbpShell`、版本 `0.19.0 (19)`、`MinimumOSVersion 15.0`、`UIBackgroundModes ['audio']`、SDK `iphoneos18.5`。
  - 本地产物：`dist/xiaobaopu-own-shell-v0.19.0/xiaobaopu-own-shell-v0.19.0-ios-unsigned.zip`（7.5 MB，SHA-256 `c2271148c7e15117416d914e4e783f67d3e4a8e51c9705c4741e5dd41dea9627`，含 62 个条目）。
  - **v0.20.0 完整绿灯 run 50943712104**：<https://github.com/zoubaowen/xiaobaopu-own-shell/actions/runs/50943712104>，全部步骤 success（`conclusion=success`）：设备免签名包 + 模拟器构建 + 模拟器安装启动截图 + 两个 Artifact 上传。
    - 模拟器启动日志：`com.xiaobaokeji.xbpShell: 39011`
    - 截图 `ios-home.png`（750×1334）：书架页标题完整显示 **「小宝噗 · 自研书架」**，右侧仅搜索图标 +「更多」菜单；空书架视图与导入 TXT / 导入 EPUB 按钮正常。窄屏标题截断问题已在 iOS 模拟器验证修复。
    - 空书架页只有在自研核心 FFI `RustLib.init(process)` + `own.init` + `/api/v1/local/books` 请求成功后才显示（失败会显示「自研核心暂不可用」错误页），因此该截图同时证明 iOS 上自研核心静态库运行时加载与本地书架读取已跑通。
    - 本地产物：`xiaobaopu-own-shell-v0.20.0-ios-unsigned.zip`（设备未签名 `Runner.app`，7.5 MB，SHA-256 `da1f9301cc7ef028275eadf147da6957f433d25a976c7412f7a42eccef6d21ee`）；`xiaobaopu-own-shell-v0.20.0-ios-simulator.zip`（模拟器 `Runner.app` + 截图 + launch.out，64.5 MB，SHA-256 `c88cd25d17a3b1975041d4ab996762d33aa206b1ab7e1b2b557774ff294885f8`）。
  - 早期 run 50939003398 也已完成全部步骤并产出可用截图，但在收尾阶段被主动取消（先发现 lipo 临时目录 bug 已修复），仅作为历史记录。
  - 限制：未签名设备产物只能证明编译/链接通过，不能直接安装到 iPhone、不能上架；真机仍需 Apple Developer 签名；模拟器冒烟只验证了首屏渲染与自研核心初始化，听书发声/后台音频、导入文件、书源/OPDS、系统 TTS 语速音色等尚未在 iOS 上逐项操作验证。

## 在 Mac 上构建

### 1. 准备工具

```bash
xcode-select --install
rustup target add aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios
flutter pub get
```

### 2. 构建自研核心静态库（XCFramework）

在仓库根目录执行（脚本也随本壳提供）：

```bash
bash own_shell/scripts/build_ios_core.sh
```

脚本会：

- 用 Cargo 分别构建 `aarch64-apple-ios`（真机）、`aarch64-apple-ios-sim`、`x86_64-apple-ios`（模拟器）
- 用 `lipo` 合并模拟器两种架构
- 用 `xcodebuild -create-xcframework` 生成
  `own_shell/ios/Frameworks/XiaobaopuCore.xcframework`

> 若链接时报缺少 FRB 导出符号，请检查 `xiaobaopu_core/Cargo.toml` 的
> `[profile.release] strip`：静态库可临时设为 `strip = "none"` 再重建。
> 如需要网络/系统库，在 Xcode Runner target「Frameworks, Libraries, and Embedded Content」
> 加入 `Security.framework`、`SystemConfiguration.framework`、`CoreFoundation.framework`、
> `libc++.tbd`（按实际链接错误增补）。

### 3. Xcode 链接自研核心

仓库已通过 `ios/Flutter/OwnCore.xcconfig`（被 Debug.xcconfig / Release.xcconfig `#include`）自动给 Runner 添加链接参数：
真机切片 `ios/Frameworks/libxiaobaopu_core_device.a`，模拟器切片 `ios/Frameworks/libxiaobaopu_core_sim.a`，并附加 `Security`、`SystemConfiguration`、`CoreFoundation`、`libiconv`。因此：

1. 在 Mac 上执行 `bash own_shell/scripts/build_ios_core.sh`（不加 `IOS_CORE_DEVICE_ONLY`），会同时生成设备/模拟器 `.a` 与 `XiaobaopuCore.xcframework`
2. 直接 `flutter build ios --release --no-codesign --no-pub` 可做免签名编译验证
3. 真机/上架：用 Xcode 打开 `own_shell/ios/Runner.xcworkspace`，在 **Signing & Capabilities** 选择你的 Apple 开发团队，连接真机后 `flutter run` 或 `flutter build ipa`
4. `XiaobaopuCore.xcframework` 仍保留作为手动集成备选（若手动添加，请设为 **Do Not Embed**，并避免与 xcconfig 重复链接；一般不需要）

Dart 侧 `OwnCoreClient` 的 iOS 分支使用：

```dart
await own.RustLib.init(
  externalLibrary: ExternalLibrary.process(iKnowHowToUseIt: true),
);
```

这要求 `xiaobaopu_core` 静态库的符号确实链接进 Runner 主二进制。
本独立壳只依赖自研核心绑定，不加载原作者 `fqapi`，因此不存在与原核心的双 FRB 符号冲突。

### 4. 听书（iOS）

- `flutter_tts` 使用系统 `AVSpeechSynthesizer`，`OwnTtsPage` 在 iOS 上会：
  - `setSharedInstance(true)`
  - `setIosAudioCategory(playback, [], defaultMode)`
- 配合 Info.plist `UIBackgroundModes=audio`，设计目标为锁屏/切后台继续朗读
- 与 Android 不同：**iOS 端尚未实现锁屏/控制中心媒体控制**（没有 Now Playing / MPRemoteCommandCenter 桥接）
- 上述行为需在 Mac + 真机验证；本仓库未在 iOS 上实测

### 5. 已知未完成

- 在 Windows 上无法验证 Xcode 编译、静态库链接、签名、真机运行
- iOS 端锁屏/控制中心媒体按钮、后台保活未实现
- 未配置正式 Apple 开发者 Team、Provisioning Profile、App Store 隐私清单
- Windows/Android 已有功能在 iOS 上需逐项回归（文件选择、系统 TTS 中文语音、网络书源/OPDS）
