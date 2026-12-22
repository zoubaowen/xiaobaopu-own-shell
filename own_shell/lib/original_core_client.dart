import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_io.dart'
    show ExternalLibrary;
import 'package:path_provider/path_provider.dart';

import 'original_online_utils.dart';
import 'original_rust/api.dart' as orig;
import 'original_rust/frb_generated.dart' as orig_frb;

/// 原作者在线核心（fqapi_core）的接入客户端。
///
/// GPL 代码/二进制归属见仓库根目录 LICENSE 与原 prebuilt/core；本文件只做加载与请求转发，
/// 不修改原核心二进制、原 `lib/src/rust` 绑定。
class OriginalCoreClient {
  OriginalCoreClient._();

  static final OriginalCoreClient instance = OriginalCoreClient._();

  static const int originalPort = 18931;
  static String? libraryPathOverride;
  static String? runtimeDirOverride;

  Future<void>? _starting;
  bool _started = false;
  int _seq = 0;

  bool get isStarted => _started;

  Future<void> ensureStarted() {
    if (_started) return Future<void>.value();
    return _starting ??= _start();
  }

  Future<void> _start() async {
    try {
      if (Platform.isIOS) {
        throw StateError('原作者在线核心在 iOS 上暂未接入（自研核心与原作者核心的 FRB 静态符号需单独处理）');
      }
      String dirPath;
      if (runtimeDirOverride != null) {
        dirPath = runtimeDirOverride!;
      } else {
        final support = await getApplicationSupportDirectory();
        dirPath = '${support.path}${Platform.pathSeparator}own_shell_original';
      }
      final dir = Directory(dirPath);
      await dir.create(recursive: true);
      await _deploy(dirPath);

      if (Platform.isAndroid) {
        await orig_frb.RustLib.init();
      } else if (Platform.isWindows) {
        final exeDir = File(Platform.resolvedExecutable).parent.path;
        final candidates = <String>[
          if (libraryPathOverride case final String p) p,
          if (Platform.environment['FQAPI_CORE_LIBRARY'] case final String env) env,
          '$exeDir${Platform.pathSeparator}fqapi_core.dll',
          '${Directory.current.path}${Platform.pathSeparator}windows${Platform.pathSeparator}runner${Platform.pathSeparator}resources${Platform.pathSeparator}fqapi_core.dll',
          '${Directory.current.path}${Platform.pathSeparator}..${Platform.pathSeparator}prebuilt${Platform.pathSeparator}core${Platform.pathSeparator}fqapi_core-1.0.207+220-windows-x64.dll',
        ];
        String? libraryPath;
        for (final candidate in candidates) {
          if (File(candidate).existsSync()) {
            libraryPath = candidate;
            break;
          }
        }
        if (libraryPath == null) {
          throw StateError('未找到原作者核心 fqapi_core.dll');
        }
        await orig_frb.RustLib.init(
          externalLibrary: ExternalLibrary.open(libraryPath),
        );
      } else {
        throw StateError('原作者在线核心仅支持 Windows / Android');
      }

      final sep = Platform.pathSeparator;
      final result = await orig.init(
        configPath: '$dirPath${sep}config${sep}config.json',
        poolPath: '$dirPath${sep}config${sep}device_pool.json',
        filterPath: '$dirPath${sep}config${sep}filter.json',
        runtimeDir: dirPath,
        port: originalPort,
        lanShare: false,
        mockUpstreamOrigin: '',
      );
      if (result != 'running' && await orig.status() != 'running') {
        throw StateError('原作者核心初始化失败：$result');
      }
      _started = true;
    } catch (error) {
      _starting = null;
      rethrow;
    }
  }

  Future<void> shutdown() async {
    _started = false;
    _starting = null;
    try {
      await orig.shutdown();
    } catch (_) {}
  }

  Future<void> _deploy(String dirPath) async {
    final sep = Platform.pathSeparator;
    final configDir = Directory('$dirPath${sep}config');
    final filtersDir = Directory('$dirPath${sep}filters');
    await configDir.create(recursive: true);
    await filtersDir.create(recursive: true);
    final config = jsonDecode(
      await rootBundle.loadString('assets/original/config.json'),
    ) as Map<String, dynamic>;
    config['port'] = originalPort;
    await File('$dirPath${sep}config${sep}config.json').writeAsString(
      jsonEncode(config),
      flush: true,
    );
    const filterFiles = [
      'article.js', 'audio.js', 'author.js', 'book.js', 'chapter.js',
      'comment.js', 'forum_id.js', 'item.js', 'manga.js', 'novel.js',
      'rank.js', 'recommend.js', 'search.js', 'video.js', 'viewer.js',
    ];
    Future<void> copyAsset(String assetKey, String destPath) async {
      final data = await rootBundle.load(assetKey);
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      await File(destPath).writeAsBytes(bytes, flush: true);
    }
    await copyAsset(
      'assets/original/filter.json',
      '$dirPath${sep}config${sep}filter.json',
    );
    final poolFile = File('$dirPath${sep}config${sep}device_pool.json');
    if (!await poolFile.exists()) {
      await copyAsset(
        'assets/original/device_pool.example.json',
        poolFile.path,
      );
    }
    for (final name in filterFiles) {
      final dest = '$dirPath$sep' 'filters$sep$name';
      await copyAsset('assets/original/filters/$name', dest);
    }
  }

  Future<Map<String, dynamic>> requestJson(
    String method,
    String path, {
    Map<String, String> query = const {},
    List<int> body = const [],
    int timeoutMs = 30000,
  }) async {
    await ensureStarted();
    _seq++;
    final response = await orig.request(
      requestId: 'xbp-orig-$_seq',
      method: method,
      path: path,
      query: _encodeQuery(query),
      body: Uint8List.fromList(body),
      timeoutMs: timeoutMs,
    );
    final text = utf8.decode(response.body, allowMalformed: true);
    if (response.status != 200) {
      throw StateError('原作者核心 HTTP ${response.status}: ${_short(text)}');
    }
    final decoded = jsonDecode(text);
    if (decoded is! Map) {
      throw StateError('原作者核心响应不是 JSON 对象: ${_short(text)}');
    }
    final payload = Map<String, dynamic>.from(decoded);
    final code = payload['code'];
    if (code != null && code != 200 && code != 0) {
      throw StateError('${payload['message'] ?? payload['error'] ?? '原作者核心请求失败'} (code=$code)');
    }
    if (payload['success'] == false) {
      throw StateError('${payload['error'] ?? payload['message'] ?? '原作者核心请求失败'}');
    }
    return payload;
  }

  String _encodeQuery(Map<String, String> query) => query.entries
      .map((e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}')
      .join('&');

  String _short(String text) => text.length > 200 ? '${text.substring(0, 200)}…' : text;

  Future<Map<String, dynamic>> homepage({
    int tabType = 2,
    int offset = 0,
    int tabIndex = 0,
    int lastTabIndex = 0,
  }) => requestJson(
    'GET',
    '/api/v1/recommend/homepage',
    query: {
      'tab_type': '$tabType',
      'offset': '$offset',
      'tab_index': '$tabIndex',
      'last_tab_index': '$lastTabIndex',
    },
  );

  Future<Map<String, dynamic>> search(
    String query, {
    int offset = 0,
    int count = 10,
  }) => requestJson(
    'GET',
    '/api/v1/search',
    query: {'query': query, 'offset': '$offset', 'count': '$count'},
  );

  Future<Map<String, dynamic>> bookDetail(String bookId) => requestJson(
    'GET',
    '/api/v1/books/${Uri.encodeComponent(bookId)}/detail',
  );

  Future<Map<String, dynamic>> directory(String bookId) => requestJson(
    'GET',
    '/api/v1/books/${Uri.encodeComponent(bookId)}/directory',
  );

  Future<Map<String, dynamic>> chapter(String itemId) => requestJson(
    'GET',
    '/api/v1/chapters/${Uri.encodeComponent(itemId)}',
  );

  /// 原在线图文/小说正文：/api/v1/chapters/{id}/novel 返回 HTML 片段，转纯文本。
  Future<String> novelChapterText(String itemId) async {
    final payload = await requestJson(
      'GET',
      '/api/v1/chapters/${Uri.encodeComponent(itemId)}/novel',
    );
    final text = extractOriginalNovelText(payload);
    if (text.trim().isEmpty) {
      throw StateError('原作者在线正文为空');
    }
    return text;
  }
}
