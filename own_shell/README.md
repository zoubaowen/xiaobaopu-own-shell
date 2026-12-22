# xbp_shell — 小宝噗自研独立 App 壳（clean-room MVP）

本目录是「小宝科技」的独立 Flutter App 壳。**页面/业务 UI 均为自研壳代码，没有导入根目录
GPL App 壳的页面/服务**；按用户要求（v0.21.0），独立壳的「原作者在线书城」入口重新接入了
**原作者 `fqapi_core` 在线核心**（原 `prebuilt/core` 成品、未修改）以及复制的原作者 GPL FRB
绑定 `lib/original_rust/`、配置/过滤器资源 `assets/original/`，因此独立壳整体按 GPL-3.0
随附许可证分发（见 `LICENSE`），商用仍需原核心授权与内容合规。本地阅读/听书仍使用自研核心：

- Flutter SDK / `material_ui`
- 自研核心绑定 `xiaobaopu_core_bindings`（path: `../xiaobaopu_core/dart`）
- 自研核心动态库 `xiaobaopu_core.dll`（Windows）/ `libxiaobaopu_core.so`（Android）/
  iOS 静态库 `libxiaobaopu_core.a`（需在 Mac 上构建并链接进 Runner，见 `ios/README-IOS.md`）
- 原作者在线核心 `fqapi_core.dll`（Windows 随包 `windows/runner/resources/fqapi_core.dll`）/
  `libfqapi_core.so`（Android `jniLibs`，由 `prebuilt/core` 复制）与 `lib/original_rust/` GPL 绑定；
  **iOS 暂未接入原在线核心**（自研与原核心 FRB 静态符号冲突待处理）

## 当前 MVP 功能（v0.21.0）

- 本地书架列表（数据来自自研核心 `/api/v1/local/books`）；支持删除本地书、按书名/作者/章节名/正文搜索（核心检索，最多 100 条，点击结果直达书籍或章节）；**书架顶部「继续阅读」**读取核心进度列表（按更新时间优先），点击直达上次章节；
  **书架按最近阅读排序**（有进度的优先，其余保持原顺序）；删除本地书时同时清理该书的
  阅读进度与书签，避免孤立记录
- 导入本地 TXT（原始字节，由核心自动识别 UTF-8/UTF-16/GB18030(GBK)）
- 导入本地 EPUB（核心解析 OPF/spine/XHTML）
- 查看章节目录、阅读章节正文（纯文本）
- **书源引擎界面**（右上角地球图标）：导入/删除用户自己的 Legado 风格 JSON 书源 →
  搜索 → 详情/目录 → 章节正文阅读；支持 HTML/CSS 与 JSON API（JSONPath 子集）书源，
  不内置任何书源，含 JS 的书源会被核心拒绝
- **OPDS 在线书库界面**（右上角云朵图标）：书库列表（内置古腾堡计划 + 自定义添加/删除）
  → 目录/子目录浏览 → 下载 EPUB 自动入本地书架（公共领域/自建书库，不抓取商业平台未授权内容）
- **本地阅读体验**：打开章节自动保存进度（含滚动位置，重开恢复）；目录顶部「继续阅读」；
  阅读页右上角添加书签，目录右上角查看书签/跳转/删除；阅读设置可调字号 14–30 与
  浅色/护眼/深色主题（`own_reader_preferences.dart`，SharedPreferences 独立键持久化）
- **OPDS 分页**：OPDS 目录/书库 feed 支持 Atom `<link rel="next">`，页面底部显示「加载下一页」并追加条目（v0.17.0，自研核心解析 nextUrl）；v0.18.0 起跨页条目按地址/id/标题去重合并
- **书源聚合搜索**：书源页右上角放大镜可一次搜索全部已导入书源，结果附带来源书源名；
  单个书源失败不影响其他书源结果并提示失败数量
- **搜索历史**：单书源搜索与聚合搜索共用最近 12 条历史，去重置顶，可点击复用/删除单条/清空
  （`own_search_history.dart`，SharedPreferences 持久化）
- **剪贴板导入书源**：书源页可从剪贴板粘贴 Legado JSON 书源直接导入
- **聚合搜索可取消**：搜索中 AppBar 出现取消按钮，取消后迟到结果被忽略并显示「搜索已取消」
- **书源阅读体验**：书源详情页支持「继续阅读」与书签列表/删除；书源章节页自动保存
  进度与滚动位置、可添加书签、可调字号/主题（按 `sourceId + bookUrl` 持久化）
- **自研独立听书 MVP**（本地书架与书源阅读页右上角耳机图标）：使用开源 `flutter_tts`
  朗读正文，支持正文自动分段、播放/暂停/上一段/下一段/停止、语速调节（默认 1.00x）
  与当前段高亮；不依赖原 GPL 壳的 SystemTts/NativePlayer；**当前章节读完后自动加载并
  朗读下一章**（本地书架与书源均支持，并同步推进阅读进度；最后一章显示已读完）
- 独立听书增强：**定时关闭**（15/30/60 分钟或读完本章后停止）、**音色与语言选择**
  （列出系统 TTS 可用 voices，按中文优先排序，选择结果独立持久化）
- **Android 后台听书 / 通知 & 锁屏控制（v0.10.0，自建 clean-room 原生实现）**：
  新增 `OwnTtsBackgroundService`（前台服务 + 平台 MediaSession + MediaStyle 通知，含上一段/
  播放暂停/下一段/停止动作，通过独立 `xbp_shell/tts_bg` MethodChannel 控制 flutter_tts），
  Android 13+ 会请求通知权限；Windows 仍仅前台朗读
- 品牌化：Windows 窗口标题「小宝噗 · 自研独立版」，Android 应用名「小宝噗·自研独立版」；
  Android release 构建优先使用主工程 `android/keystore.properties` 的私有发布签名（缺失时回退 debug 签名）
- 品牌图标：Android 各密度 `ic_launcher.png` 与 Windows `app_icon.ico` 已换为小宝噗品牌图标；
  Windows 文件属性 FileDescription/ProductName 为 `Xiaobaopu Own Shell`；
  Android 主 Manifest 增加 `INTERNET` 权限（书源/OPDS 在线请求在 release 构建也需要）
- **原作者在线功能接入（v0.21.0，Windows / Android）**：独立壳同时加载原作者 `fqapi_core.dll` / `libfqapi_core.so`（原 `prebuilt/core` 成品，未修改）与复制的 GPL 绑定 `lib/original_rust/`；首页新增「原作者在线书城」入口，支持原在线推荐、搜索、详情/目录、正文阅读（`/api/v1/chapters/{id}/novel` 图文 HTML 转纯文本），并可用自研 TTS 朗读原在线正文。
  - **Windows 已实际运行验证（v0.21.0）**：自研壳 Windows Release 打开「原作者在线书城」→ 推荐列表真实加载（封面/书名/作者/分类/简介）→ 打开《截教签到十万年》详情（作者桃枝药药、分类玄幻脑洞、561 章）→ 打开第 1 章正文成功渲染（真实在线内容，经原作者 `fqapi_core` 请求；截图见 `dist/xiaobaopu-own-shell-v0.21.0/` 的 `windows-original-online-*.webp`）。
  - **Android 已构建 APK**：arm64/armv7 包内同时包含 `libfqapi_core.so` 与 `libxiaobaopu_core.so`，原在线核心 `.so` 通过 16KB 对齐检查；尚未真机运行验证。
  - **iOS 上原在线核心尚未接入**（自研与原作者 FRB 静态符号冲突需单独处理）；iOS 仅保留自研本地书架与自建听书。
  - 当前自研 UI 接入的原在线功能为：在线推荐首页、搜索、书籍详情/目录、小说正文阅读（可配自研 TTS）；原作者的短剧/漫画/听书播放器、登录评论、账号书架等原 App 页面尚未在自研 UI 中重做。
- **手机窄屏优化（v0.20.0）**：书架页宽度小于 560 时只保留搜索图标，OPDS/书源/导入 TXT/导入 EPUB/刷新收进「更多」弹出菜单，避免 iOS 窄屏书名标题被挤成「小...」
- **iOS 版本起点（v0.19.0 起）**：已生成 `ios/` 平台工程、品牌名 `小宝噗·自研独立版`、15 个尺寸
  品牌 AppIcon、`UIBackgroundModes=audio`、`flutter_tts` iOS 音频会话配置、
  `OwnCoreClient` iOS 静态库 `ExternalLibrary.process` 接入分支、Mac 构建说明与核心构建脚本；
  **仅在 Windows 完成工程生成与静态检查，尚未在 Mac/Xcode 编译、签名或真机验证**
- **GitHub Actions macOS 免费 Runner 工作流**：`.github/workflows/own-shell-ios.yml`，
  在云端 macOS 上构建自研核心静态库并 `flutter build ios --release --no-codesign`，
  上传未签名 `Runner.app`（仅编译验证，不能直接装 iPhone/上架）。已在 <https://github.com/zoubaowen/xiaobaopu-own-shell>
  用 `macos-15-intel` 实际跑通；v0.20.0 完整绿灯 run 50943712104：设备未签名 `Runner.app`（18.2 MB）
  + 模拟器构建/安装/启动/截图全部成功。截图确认 iOS 模拟器显示「小宝噗 · 自研书架」空书架页（自研核心 FFI 初始化与本地书架 API 成功），窄屏标题不再被截断；真机仍需 Apple 开发者签名

## 构建

先构建自研核心：

```powershell
cd ../xiaobaopu_core
cargo build --release                 # Windows: target/release/xiaobaopu_core.dll
# Android（NDK 28.2）：
#   cargo ndk -t arm64-v8a -t armeabi-v7a -P 24 -o ../own_shell/android/app/src/main/jniLibs build --release
```

再构建本壳：

```powershell
cd ../own_shell
flutter pub get
flutter build windows --release
flutter build apk --release --target-platform android-arm,android-arm64 --split-per-abi
```

Windows 构建本壳需要 `nuget.exe` 在 PATH 中（开源 `flutter_tts` 的 Windows 插件用它
拉取 CppWinRT 包，本机放在 `D:\AI\tools\nuget\nuget.exe`）。Windows 产物在
`build/windows/x64/runner/Release/`，`windows/CMakeLists.txt` 会在检测到
`../xiaobaopu_core/target/release/xiaobaopu_core.dll` 时自动复制进发行目录。

Android release 构建会读取主工程 `android/keystore.properties` 使用私有发布签名
（该文件不入库）；缺失时回退 debug 签名。分发包前请确认签名证书与主工程一致。

## 当前限制

- MVP 有本地书架/导入/阅读（含进度/书签/排版设置）+ 书源引擎（含书源阅读进度/书签/设置）
  + OPDS 在线书库 + 独立听书（含自动连播下一章、定时关闭、音色/语言选择）；
  Android 听书支持后台/通知/锁屏控制（自建 clean-room 服务），Windows 听书仍仅前台朗读；
  Android 通知权限需要用户在系统弹窗允许（Android 13+），未在真机验证
- Android v0.8.0 起使用主工程私有发布签名（证书 SHA-256 `4d200d75…916a`），未在真机验证
- iOS 工程已生成（v0.19.0）但只能在 Mac/Xcode 上构建与签名；Windows 无法编译验证。
  iOS 端锁屏/控制中心媒体控制未实现，TTS 后台朗读与自研核心静态库链接需在 Mac 真机验证
- Linux/macOS 本壳尚未生成平台工程
- 自研核心目前仍按 GPL-3.0-only 发布，本壳代码同样按 GPL-3.0 随整体分发（见 `LICENSE`）；
  若以后要闭源，可仅使用完全不链接 GPL 壳的自研代码/核心（需自行确认核心许可选择）
