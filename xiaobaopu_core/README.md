# 小宝核心（xiaobaopu_core）

小宝科技独立自研的本地核心库，用来逐步替换 `prebuilt/core/` 里原作者闭源的
`fqapi_core` 二进制。**当前代码不包含、不链接、不反编译原作者核心**；原二进制和
根目录的 GPL 声明保持原样。

## 当前阶段（MVP-0：可构建骨架 + FRB 绑定已生成）

已实现：

- 与 App 壳对齐的公共入口：`set_device_pool_key` / `version` / `init` / `shutdown` /
  `status` / `base_url` / `session_capability` / `request` / `cancel`
- 幂等 `init`，只绑定 `127.0.0.1` 的本机 loopback 适配器（支持 `port = 0` 自动选端口）
- `GET /health` 健康检查与 `GET /api/v1/system/info` 核心自描述
- loopback 会话能力校验：`/_session/<cap>/...` 路径前缀、`Authorization: Bearer <cap>`、
  `Cookie: xbp_session=<cap>` 三种方式
- FFI `request` 的取消语义：取消先于注册也生效（预取消集合），未知业务接口明确返回
  `501 not_implemented`，不伪造成功
- 单元测试（11 项全过）覆盖生命周期、鉴权、未实现接口、取消语义、JSON 转义、
  TXT/EPUB 本地书架（含 GBK 编码识别）、OPDS 在线书库、HTML 与 JSONPath 书源引擎 MVP、
  本地阅读进度/书签与书源阅读进度/书签持久化
- 已用 `flutter_rust_bridge_codegen 2.13.0` 生成 Rust 胶水（`src/frb_generated.rs`）与
  独立 Dart 绑定包（`dart/`），DLL 已导出 FRB 符号并通过 `dart analyze`（零问题）
- 生成绑定入口见 `dart/lib/src/rust/lib.dart`，与 App 原 `lib/src/rust/api.dart` 的
  9 个入口同名同签名；`rustContentHash = -1268323909`

### MVP-1 首个业务模块：本地 TXT 书架（`src/library.rs`）

属于小宝核心自己的扩展路由，不冒充原核心接口，经同一 `request`/loopback 分发：

| 方法与路径 | 作用 |
| --- | --- |
| `POST /api/v1/local/books` | 导入 TXT（JSON：`title`/`author`/`content`），自动按常见章节标题分章 |
| `POST /api/v1/local/books/txt?title=&author=` | 导入原始 TXT 字节：自动识别 UTF-8（含 BOM）、UTF-16 LE/BE、GB18030/GBK 编码，返回 `encoding` 字段 |
| `POST /api/v1/local/books/epub?title=&author=` | 导入 EPUB（请求体为原始 `application/epub+zip` 字节；标题/作者缺省取 OPF 元数据或 query 覆盖） |
| `GET /api/v1/local/books` | 本地书架列表 |
| `GET /api/v1/local/books/{id}` | 书籍详情含章节目录 |
| `GET /api/v1/local/books/{id}/chapters/{index}` | 读取单章正文 |
| `DELETE /api/v1/local/books/{id}` | 删除书籍 |
| `GET /api/v1/local/search?query=` | 在书名、作者、章节名、正文中检索（上限 100 条） |
| `GET /api/v1/reading/progress` | 列出所有本地书的阅读进度（按更新时间倒序） |
| `GET/PUT/DELETE /api/v1/reading/progress/{bookId}` | 读取/保存（`chapterIndex`、`offset`）/清除阅读进度 |
| `GET/POST /api/v1/reading/bookmarks/{bookId}` | 列出/添加书签（`chapterIndex`、`title`、`note`、`offset`） |
| `DELETE /api/v1/reading/bookmarks/{bookId}/{bookmarkId}` | 删除书签 |

- 数据持久化到 `runtimeDir/local_library.json`，阅读进度与书签持久化到
  `runtimeDir/reading_state.json`，重启 `init` 后自动恢复；进度/书签会校验本地书存在且
  章节序号在范围内，书签上限 500 条/本
- 校验：标题/正文必填、TXT 8 MiB / EPUB 32 MiB 上限、EPUB 条目数与解压后单条目大小上限（防压缩炸弹）
- EPUB 解析：`META-INF/container.xml` → OPF 元数据/清单/spine → XHTML 章节；去除 script/style/head、解码常见 HTML/XML 实体、按标签断行、取 h1/h2/h3/title 作章节名；不支持 EPUB 加密（DRM）
- 取消/鉴权/错误码沿用核心统一约定（400/404/405/409/413/422/503）
- 测试覆盖 TXT 导入/阅读/搜索/持久化/删除、原始 TXT 的 GB18030(GBK) 与 UTF-8 编码识别，以及 EPUB 构建、元数据、章节正文清洗、query 覆盖标题作者与损坏包错误

### App 接入（Windows 电脑版 + Android 手机版）

- App 的 `pubspec.yaml` 已通过 path 依赖引用 `xiaobaopu_core_bindings`；
  `lib/services/own_core_service.dart` 首次使用时加载 `xiaobaopu_core` 动态库并初始化，
  原作者的 FRB 绑定与核心完全不动。
- 「关于」页新增入口按钮「小宝核心（自研本地书架）」，打开 `lib/pages/own_core_page.dart`：
  导入本地 TXT / EPUB（自动识别 GBK/UTF-16/UTF-8）、查看书架、打开目录、阅读章节、删除本地书；
  打开章节会自动保存阅读进度（含滚动位置 `offset`，重开章节恢复到上次位置），目录顶部
  出现「继续阅读」，阅读页右上角可加书签，目录右上角可查看/删除书签并跳回对应章节；
  阅读页右上角「阅读设置」可调字号（14–30）与浅色/护眼/深色主题，通过
  `own_reader_preferences.dart` 持久化（仅影响自研书架阅读页）；本地书与书源阅读页
  右上角「听书」耳机按钮进入自研听书页（`own_core_listen_page.dart`）：用系统 TTS
  朗读正文，支持分段、播放/暂停/上一段/下一段/停止、语速 0.5–2.0x 持久化、当前段高亮；
  当前章节读完后自动加载并朗读下一章（本地书架与书源均支持），并同步推进阅读进度，
  最后一章读完显示「已读完最后一章」；听书页接入现有 `NativePlayer.startListenForeground`
  与远程命令处理器：Android 通过前台服务/MediaSession 提供后台播放、通知栏与锁屏控制
  （播放/暂停/上一段/下一段/停止，`onBecomingNoisy` 停止）；右上角支持定时关闭
  （15/30/60 分钟或读完本章）；「音色与引擎」面板可选择系统 TTS 引擎/音色并独立持久化
  （`own_listen_engine`/`own_listen_voice`，不覆盖原听书偏好）。
- 自研书架右上角新增「书源引擎」入口（`lib/pages/own_core_sources_page.dart`）：
  导入/删除用户自己的 JSON 书源 → 搜索 → 详情/目录 → 章节正文阅读；不内置任何书源，
  界面会提示仅支持无 JS 的 Legado 风格书源子集。书源详情支持「继续阅读」、书签列表/
  删除，书源阅读页自动保存进度与滚动位置、可加书签、可调字号/主题（与本地书架共用
  `OwnReaderPreferences`）。原有在线频道仍使用原作者核心。
- `windows/CMakeLists.txt` 在检测到 `xiaobaopu_core/target/release/xiaobaopu_core.dll`
  时随 Windows 安装包/绿色版一起复制到可执行文件旁；未构建时 App 仍可正常使用原功能，
  只是该入口提示缺少自研核心库。
- Android 由 FRB 默认加载器从 APK 的 jniLibs 加载 `libxiaobaopu_core.so`；已构建
  arm64-v8a 与 armeabi-v7a 两份并打进签名 APK（与原作者 `libfqapi_core.so` 并存）。
- 其他平台（iOS 等）尚未构建自研核心产物，该入口会提示当前平台仍使用原有核心。

Android 自研核心构建命令（NDK 28.2、minSdk 24）：

```powershell
rustup target add --toolchain stable-x86_64-pc-windows-msvc `
  aarch64-linux-android armv7-linux-androideabi
cargo install cargo-ndk --locked
$env:ANDROID_NDK_HOME = '<你的 Android SDK>\ndk\28.2.13676358'
# 32 位 armv7 也要 16 KiB ELF 对齐（Android 15+ 设备要求）：
$env:CARGO_TARGET_ARMV7_LINUX_ANDROIDEABI_RUSTFLAGS =
  '-C link-arg=-Wl,-z,max-page-size=16384 -C link-arg=-Wl,-z,common-page-size=16384'
cd xiaobaopu_core
cargo ndk -t arm64-v8a -t armeabi-v7a -P 24 -o ..\android\app\src\main\jniLibs build --release
```

产物只依赖系统 `libdl/libm/libc`，不需要额外打包 libc++_shared；两个 ABI 均通过仓库
`check_native_alignment.cjs` 的 16 KiB ELF 布局检查。

### MVP-2 在线书库：OPDS 目录与下载（`src/online.rs`）

小宝核心自己的第一种在线内容来源，只对接标准 **OPDS/Atom** 目录，不破解、不抓取任何
需要签名/绕过付费墙的第三方平台接口：

| 方法与路径 | 作用 |
| --- | --- |
| `GET /api/v1/online/catalogs` | 列出内置 + 用户添加的 OPDS 目录（内置：古腾堡计划公共领域书库） |
| `POST /api/v1/online/catalogs` | 添加自定义 OPDS 目录（JSON：`title`、`url`，仅允许 http/https） |
| `DELETE /api/v1/online/catalogs/{id}` | 删除用户添加的目录（内置目录不可删） |
| `GET /api/v1/online/catalogs/{id}/feed?url=` | 拉取并解析 OPDS 目录（支持 `url` 进入子目录/搜索 feed） |
| `POST /api/v1/online/opds/import` | 下载 EPub 并交给本地书架入库（JSON：`catalogId`、`acquisitionUrl`、可选 `title`/`author`） |

- 解析：OPDS 导航链接（subsection）、EPUB 获取链接（`http://opds-spec.org/acquisition`）、
  封面链接、作者、摘要；相对链接按 feed 地址解析
- 安全限制：仅允许 http/https、拒绝 `file://` 等协议；feed 最大 4 MiB、EPUB 最大 32 MiB；
  网络超时 8s 连接 / 20s 读取；上游失败统一 502
- 下载后自动复用本地 EPUB 解析器入库，书架、目录、正文、搜索全部可用
- 测试（全部 7 项全过，新增 `online_opds_catalog_browse_and_download_import`）用本地 mock
  OPDS 服务器验证目录添加、feed 解析、相对链接、EPUB 下载导入、读章和非法 URL 拒绝

> 说明：OPDS 主要提供公共领域/自建书库（如古腾堡计划），不等于番茄/书旗等商业平台的
> 授权内容；接商业平台内容仍需走正规授权合作。**App 界面已接入**：自研书架右上角
> 「在线书库（OPDS）」→ 书库列表（内置古腾堡 + 自定义添加/删除）→ 浏览目录/进入子目录 →
> 点下载按钮把 EPUB 直接导入本地书架阅读（`lib/pages/own_core_opds_page.dart`）。

### MVP-3 书源引擎：Legado 风格 JSON 书源（无 JS 子集，`src/sources.rs`）

小宝核心自己的通用书源抓取引擎：用户导入自己的 JSON 书源，核心完成搜索、详情、
目录、正文；**不内置任何书源**，不包含破解/签名/绕过付费墙逻辑。

| 方法与路径 | 作用 |
| --- | --- |
| `GET /api/v1/sources` | 列出已导入书源 |
| `POST /api/v1/sources` | 导入单个/多个书源 JSON（`bookSourceName`、`bookSourceUrl`、`searchUrl`、`ruleSearch`/`ruleBookInfo`/`ruleToc`/`ruleContent`） |
| `DELETE /api/v1/sources/{id}` | 删除书源 |
| `GET /api/v1/sources/{id}/search?key=` | 按书源搜索，返回书名、作者、bookUrl、coverUrl、intro |
| `GET /api/v1/sources/{id}/book?url=` | 解析详情页并返回目录地址 `tocUrl` |
| `GET /api/v1/sources/{id}/toc?url=` | 解析章节目录（标题、地址、序号） |
| `GET /api/v1/sources/{id}/content?url=` | 抓取并清洗章节正文（HTML 转纯文本） |

支持的规则子集：
- 字段：`bookSourceName` / `bookSourceUrl` / `searchUrl`（`{{key}}`）；`ruleSearch`
  （`bookList`/`name`/`author`/`bookUrl`/`coverUrl`/`intro`）、`ruleBookInfo`
  （`name`/`author`/`coverUrl`/`intro`/`tocUrl`）、`ruleToc`
  （`chapterList`/`chapterName`/`chapterUrl`）、`ruleContent`（`content`）
- 选择器：`class.X`、`id.X`、`tag.X[.index]`、`css:...`、`@css:...`
- 提取器：`text`、`ownText`、`href`、`src`、`html`、`attr:name`，缺省 `text`；
  任意 HTML 属性可简写为 `@data-src`/`@content` 等（等价于 `attr:data-src`）
- 字段规则增强：`ruleA || ruleB` 按顺序尝试备选、返回首个非空；`rule##正则##替换`
  对提取结果做正则替换（可多组；`##正则` 等价删除匹配；使用 Rust regex 语法，`$1` 引用分组）；
  `ruleA && ruleB` 依次执行多个规则并按行拼接非空结果（列表规则也支持 `&&` 合并多个选择器）
- URL：相对地址按响应地址解析；GBK/GB18030 页面自动回退解码
- **JSON API 书源（JSONPath 子集）**：规则以 `$` 开头（也支持 `@json:` / `json:` 前缀）
  且页面是 JSON 时按 JSONPath 取值，例如 `bookList: "$.data.list[*]"`、`name: "$.title"`、
  `content: "$.data.content"`；支持 `.key`、`['key']`、`[*]`、`[index]`、负数索引与 `.*`
  （不支持过滤表达式 `[?()]`、切片、递归下降、脚本函数）
- 安全限制：只允许 http/https 书源与地址；书源/字段最多 500/200 条；章节最多 20000；
  单次抓取响应最大 8 MiB；上游失败返回 502；规则错误返回 422

书源阅读进度与书签（`src/source_reading.rs`，持久化到 `runtimeDir/source_reading_state.json`）：

| 方法与路径 | 作用 |
| --- | --- |
| `GET/PUT/DELETE /api/v1/reading/source/progress?sourceId=&bookUrl=` | 读取/保存/清除书源阅读进度（`chapterUrl`、`chapterIndex`、`chapterTitle`、`offset`） |
| `GET/POST /api/v1/reading/source/bookmarks?sourceId=&bookUrl=` | 列出/添加书源书签 |
| `DELETE /api/v1/reading/source/bookmarks/{id}?sourceId=&bookUrl=` | 删除书源书签 |

书源必须存在、URL 仅允许 http/https，书签上限 500 条/本。

**明确不支持（遇到会返回错误，不静默假成功）：**
- `@js:` / `<js>` JavaScript 书源或规则（导入时拒绝）
- 含 JavaScript 的规则/替换、POST/WebView/登录书源、加密正文解密、
  还原/拼接 URL（`<|>` 等 Legado 语法）；JSONPath 过滤表达式/切片/递归下降/函数，
  以及 JSON 字段的无 `$` 简写；正则后处理不支持前瞻/后顾/反向引用等 Rust regex
  不支持的语法；`&&` 目前只做结果拼接/列表合并，不等价于 Legado 的全部语义
- 目录/正文中的 `{{...}}` 模板变量、分页搜索

测试（全部 8 项全过，新增 `legado_style_book_source_search_info_toc_content`）用本地
mock 网站验证书源导入/重复拒绝/JS 拒绝、搜索、详情、目录、正文清洗、相对链接解析与删除。

**尚未实现**：完整 Legado 兼容（JS/正则/登录等）、商业平台授权内容、听书、短剧、漫画、
同步等其余业务接口；iOS/Linux/macOS 自研核心产物；原核心的全面替换。现有在线功能仍由
原作者二进制提供（自研书源引擎/OPDS 目前是独立的自研入口，尚未替换原在线频道）。

## 后续接口（按 App 壳调用面逐步实现）

MVP-1 建议顺序：

1. `/api/v1/system/*`：配置、存储目录、本地日志；补 FRB 生成绑定
2. 本地书架与本地书（TXT/EPUB）：`/api/v1/books/batch`、`/api/v1/books/{id}/detail`、
   `/api/v1/books/{id}/directory`、`/api/v1/chapters/{id}`、`/api/v1/novels/{id}`
3. 搜索与推荐：`/api/v1/search`、`/api/v1/search/hot`、`/api/v1/recommend/homepage`
4. 听书与媒体：`/api/v1/audio/books/{id}`、`/api/v1/videos/{id}`、`/api/v1/series/{id}`
5. 插件/外部书源：Legado JSON 书源解析，走自己的适配器，不复制原核心代码
6. 同步/备份/加密设备池：实现 `set_device_pool_key` 对应的落盘加密

> 具体 endpoint 列表由 `lib/services/` 里现有 Dart 调用面汇总，见仓库
> `docs/own-core-plan.md`。实现时只依据公开 Dart 接口与产品行为，不读取原二进制
> 内部实现。

## 构建与测试

需要 Rust 工具链（本机已安装 MSVC 工具链，cargo 位于 `C:\Users\ALIENWARE\.cargo\bin`）：

```powershell
cd xiaobaopu_core
cargo test
cargo build --release
```

Windows 产物为 `target/release/xiaobaopu_core.dll`（约 457 KB，同时产出 `.rlib` / `.a`），
当前尚未接入 App 打包流程。Android 产物后续用 NDK 交叉编译，同样不覆盖
`prebuilt/core/`。

重新生成 FRB 绑定（需要 `cargo install flutter_rust_bridge_codegen --version 2.13.0`）：

```powershell
flutter_rust_bridge_codegen generate -r crate -d dart/lib/src/rust `
  --rust-root . --rust-output src/frb_generated.rs --dart-root dart --no-add-mod-to-lib
```

> Windows 注意：如果工程路径经过目录联接/短路径导致 `\\?\` 前缀不匹配，请把
> `--rust-output` 写成 `\\?\<绝对路径>\src\frb_generated.rs`，或在与真实路径一致的
> 目录下运行。生成后 `lib.rs` 需保留 `mod frb_generated;`。

验证命令：`cargo test`、`cargo build --release`；`dart/` 里执行 `flutter pub get` 后
`dart analyze lib`、`flutter test test/ffi_smoke_test.dart`。

端到端测试 `dart/test/ffi_smoke_test.dart` 会加载真实的
`target/release/xiaobaopu_core.dll`，走完整的 Dart → flutter_rust_bridge → Rust 路径，
验证版本、幂等 init、loopback 地址/会话能力、本地 TXT 导入、读取章节、书架列表与
shutdown（Windows 已通过；其他平台在未构建对应核心库时自动跳过）。

App 侧验证：`flutter analyze`（改动文件零问题）、`flutter test test/about_page_test.dart`
（4 项通过）、`flutter build windows --release` 成功且 `xiaobaopu_core.dll` 自动复制进
Release 目录与安装包/绿色版；`flutter build apk --release --split-per-abi` 重新构建成功，
两个 APK 均通过仓库 `verify_android_apk.py`（签名人、16 KiB 对齐、原生库完整性等），
并包含 `libxiaobaopu_core.so`（arm64 1.13 MB / armv7 694 KB）。

## 许可与边界

- 本目录代码由小宝科技新写，许可沿用 GPL-3.0-only 以兼容 App 壳；如需单独商业
  授权或闭源，只能在完全独立于 GPL 壳的前提下另行安排。
- 不复制原作者核心的代码/数据/私有接口，不逆向其二进制。
- 在线内容必须使用你有权访问的接口或用户自行导入的书源；自研核心不解决内容版权。
- 会话能力当前用非密码学哈希生成，在暴露真实内容前要换 CSPRNG。
