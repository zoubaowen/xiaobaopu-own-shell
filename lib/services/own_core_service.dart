import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_io.dart'
    show ExternalLibrary;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:xiaobaopu_core_bindings/xiaobaopu_core.dart' as own;

/// 小宝核心（自研）调用失败时抛出，message 可直接展示给用户。
class OwnCoreException implements Exception {
  OwnCoreException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 小宝科技自研核心的独立客户端。
///
/// 与原作者核心（`fqapi_core`）完全并存：只在自己首次被调用时加载
/// `xiaobaopu_core` 动态库，不触碰原作者的 FRB 绑定或二进制。
class OwnCoreService {
  OwnCoreService._();

  static final OwnCoreService instance = OwnCoreService._();

  Future<void>? _starting;
  bool _started = false;
  int _requestSequence = 0;

  Future<void> ensureStarted() {
    if (_started) return Future<void>.value();
    return _starting ??= _start().catchError((Object error) {
      _starting = null;
      throw error;
    });
  }

  String get _libraryFileName {
    if (Platform.isWindows) return 'xiaobaopu_core.dll';
    if (Platform.isMacOS) return 'libxiaobaopu_core.dylib';
    return 'libxiaobaopu_core.so';
  }

  String? _resolveLibraryPath() {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final candidates = <String>[
      if (Platform.environment['XIAOBAOPU_CORE_LIBRARY'] case final String env)
        env,
      p.join(exeDir, _libraryFileName),
      p.join(exeDir, 'lib', _libraryFileName),
      p.join(Directory.current.path, 'xiaobaopu_core', 'target', 'release',
          _libraryFileName),
      p.join(Directory.current.parent.path, 'xiaobaopu_core', 'target', 'release',
          _libraryFileName),
    ];
    for (final candidate in candidates) {
      if (File(candidate).existsSync()) return candidate;
    }
    return null;
  }

  Future<void> _start() async {
    final supported =
        Platform.isAndroid ||
        Platform.isWindows ||
        Platform.isLinux ||
        Platform.isMacOS;
    if (!supported) {
      throw OwnCoreException('自研核心目前仅在电脑版和 Android 版提供已构建的本地书架；此平台仍使用原有核心。');
    }
    try {
      if (Platform.isAndroid) {
        // Android 从 APK 的 jniLibs 自动加载 libxiaobaopu_core.so（FRB 默认加载器）。
        await own.RustLib.init();
      } else {
        final libraryPath = _resolveLibraryPath();
        if (libraryPath == null) {
          throw OwnCoreException(
            '未找到自研核心动态库 $_libraryFileName。请先构建 xiaobaopu_core，或将它放到应用可执行文件同目录。',
          );
        }
        await own.RustLib.init(
          externalLibrary: ExternalLibrary.open(libraryPath),
        );
      }
    } catch (error) {
      if (error is OwnCoreException) rethrow;
      throw OwnCoreException('加载自研核心失败：$error');
    }

    final support = await getApplicationSupportDirectory();
    final runtimeDir = Directory(p.join(support.path, 'xiaobaopu_core'));
    await runtimeDir.create(recursive: true);
    final status = await own.init(
      configPath: '',
      poolPath: '',
      filterPath: '',
      runtimeDir: runtimeDir.path,
      port: 0,
      lanShare: false,
      mockUpstreamOrigin: '',
    );
    if (status != 'running' && await own.status() != 'running') {
      throw OwnCoreException('自研核心初始化失败：$status');
    }
    _started = true;
  }

  Future<own.BridgeResponse> _send(
    String method,
    String path, {
    String query = '',
    List<int> body = const <int>[],
  }) async {
    await ensureStarted();
    _requestSequence++;
    final response = await own.request(
      requestId: 'own-core-$_requestSequence',
      method: method,
      path: path,
      query: query,
      body: body,
      timeoutMs: 15000,
    );
    return response;
  }

  Future<Map<String, dynamic>> _sendJson(
    String method,
    String path, {
    String query = '',
    List<int> body = const <int>[],
  }) async {
    final response = await _send(method, path, query: query, body: body);
    final text = utf8.decode(response.body, allowMalformed: true);
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      decoded = null;
    }
    if (response.status < 200 || response.status >= 300) {
      final message = decoded is Map<String, dynamic>
          ? (decoded['message'] ?? decoded['error'] ?? text)
          : text;
      throw OwnCoreException('自研核心请求失败（${response.status}）：$message');
    }
    if (decoded is! Map<String, dynamic>) {
      throw OwnCoreException('自研核心返回了无法识别的响应');
    }
    return decoded;
  }

  Future<List<Map<String, dynamic>>> listBooks() async {
    final json = await _sendJson('GET', '/api/v1/local/books');
    return (json['books'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  Future<Map<String, dynamic>> importTxt({
    required String title,
    required String author,
    required String content,
  }) async {
    final json = await _sendJson(
      'POST',
      '/api/v1/local/books',
      body: utf8.encode(jsonEncode({
        'title': title,
        'author': author,
        'content': content,
      })),
    );
    return (json['book'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
  }

  /// 直接提交原始 TXT 字节，由自研核心自动识别 UTF-8 / UTF-16 / GB18030(GBK)。
  Future<Map<String, dynamic>> importTxtBytes({
    required String title,
    required String author,
    required List<int> bytes,
  }) async {
    final json = await _sendJson(
      'POST',
      '/api/v1/local/books/txt',
      query:
          'title=${Uri.encodeQueryComponent(title)}&author=${Uri.encodeQueryComponent(author)}',
      body: bytes,
    );
    return (json['book'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
  }

  Future<Map<String, dynamic>> importEpub({
    required String title,
    required String author,
    required List<int> bytes,
  }) async {
    final json = await _sendJson(
      'POST',
      '/api/v1/local/books/epub',
      query:
          'title=${Uri.encodeQueryComponent(title)}&author=${Uri.encodeQueryComponent(author)}',
      body: bytes,
    );
    return (json['book'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
  }

  Future<Map<String, dynamic>> bookDetail(String bookId) async {
    final json = await _sendJson(
      'GET',
      '/api/v1/local/books/${Uri.encodeComponent(bookId)}',
    );
    return (json['book'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
  }

  Future<Map<String, dynamic>> chapter(String bookId, int index) {
    return _sendJson(
      'GET',
      '/api/v1/local/books/${Uri.encodeComponent(bookId)}/chapters/$index',
    );
  }

  Future<void> deleteBook(String bookId) async {
    await _sendJson('DELETE', '/api/v1/local/books/${Uri.encodeComponent(bookId)}');
  }

  // ---- 自研在线书库：OPDS 目录浏览与下载入库（公共领域/自建书库） ----

  Future<List<Map<String, dynamic>>> listCatalogs() async {
    final json = await _sendJson('GET', '/api/v1/online/catalogs');
    return (json['catalogs'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  Future<Map<String, dynamic>> addCatalog({
    required String title,
    required String url,
  }) async {
    final json = await _sendJson(
      'POST',
      '/api/v1/online/catalogs',
      body: utf8.encode(jsonEncode({'title': title, 'url': url})),
    );
    return (json['catalog'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
  }

  Future<void> deleteCatalog(String catalogId) async {
    await _sendJson(
      'DELETE',
      '/api/v1/online/catalogs/${Uri.encodeComponent(catalogId)}',
    );
  }

  Future<Map<String, dynamic>> opdsFeed(
    String catalogId, {
    String? url,
  }) async {
    return _sendJson(
      'GET',
      '/api/v1/online/catalogs/${Uri.encodeComponent(catalogId)}/feed',
      query: url == null || url.isEmpty
          ? ''
          : 'url=${Uri.encodeQueryComponent(url)}',
    );
  }

  Future<Map<String, dynamic>> importOpdsBook({
    required String catalogId,
    required String acquisitionUrl,
    String title = '',
    String author = '',
  }) async {
    final json = await _sendJson(
      'POST',
      '/api/v1/online/opds/import',
      body: utf8.encode(jsonEncode({
        'catalogId': catalogId,
        'acquisitionUrl': acquisitionUrl,
        'title': title,
        'author': author,
      })),
    );
    return (json['book'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
  }

  // ---- 本地阅读进度与书签（自研核心持久化） ----

  Future<Map<String, dynamic>?> getProgress(String bookId) async {
    final json = await _sendJson(
      'GET',
      '/api/v1/reading/progress/${Uri.encodeComponent(bookId)}',
    );
    final progress = json['progress'];
    return progress is Map<String, dynamic> ? progress : null;
  }

  Future<void> saveProgress(
    String bookId,
    int chapterIndex, {
    int offset = 0,
  }) async {
    await _sendJson(
      'PUT',
      '/api/v1/reading/progress/${Uri.encodeComponent(bookId)}',
      body: utf8.encode(jsonEncode({
        'chapterIndex': chapterIndex,
        'offset': offset,
      })),
    );
  }

  Future<List<Map<String, dynamic>>> listBookmarks(String bookId) async {
    final json = await _sendJson(
      'GET',
      '/api/v1/reading/bookmarks/${Uri.encodeComponent(bookId)}',
    );
    return (json['bookmarks'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  Future<Map<String, dynamic>> addBookmark(
    String bookId, {
    required int chapterIndex,
    required String title,
    String note = '',
  }) async {
    final json = await _sendJson(
      'POST',
      '/api/v1/reading/bookmarks/${Uri.encodeComponent(bookId)}',
      body: utf8.encode(jsonEncode({
        'chapterIndex': chapterIndex,
        'offset': 0,
        'title': title,
        'note': note,
      })),
    );
    return (json['bookmark'] as Map<String, dynamic>?) ??
        const <String, dynamic>{};
  }

  Future<void> deleteBookmark(String bookId, String bookmarkId) async {
    await _sendJson(
      'DELETE',
      '/api/v1/reading/bookmarks/${Uri.encodeComponent(bookId)}/${Uri.encodeComponent(bookmarkId)}',
    );
  }

  // ---- 书源阅读进度与书签（按 sourceId + bookUrl 持久化） ----

  Future<Map<String, dynamic>?> getSourceProgress(
    String sourceId,
    String bookUrl,
  ) async {
    final json = await _sendJson(
      'GET',
      '/api/v1/reading/source/progress',
      query:
          'sourceId=${Uri.encodeQueryComponent(sourceId)}&bookUrl=${Uri.encodeQueryComponent(bookUrl)}',
    );
    final progress = json['progress'];
    return progress is Map<String, dynamic> ? progress : null;
  }

  Future<void> saveSourceProgress(
    String sourceId, {
    required String bookUrl,
    required String chapterUrl,
    required int chapterIndex,
    required String chapterTitle,
    int offset = 0,
  }) async {
    await _sendJson(
      'PUT',
      '/api/v1/reading/source/progress',
      query:
          'sourceId=${Uri.encodeQueryComponent(sourceId)}&bookUrl=${Uri.encodeQueryComponent(bookUrl)}',
      body: utf8.encode(jsonEncode({
        'chapterUrl': chapterUrl,
        'chapterIndex': chapterIndex,
        'chapterTitle': chapterTitle,
        'offset': offset,
      })),
    );
  }

  Future<List<Map<String, dynamic>>> listSourceBookmarks(
    String sourceId,
    String bookUrl,
  ) async {
    final json = await _sendJson(
      'GET',
      '/api/v1/reading/source/bookmarks',
      query:
          'sourceId=${Uri.encodeQueryComponent(sourceId)}&bookUrl=${Uri.encodeQueryComponent(bookUrl)}',
    );
    return (json['bookmarks'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  Future<Map<String, dynamic>> addSourceBookmark(
    String sourceId, {
    required String bookUrl,
    required String chapterUrl,
    required int chapterIndex,
    required String chapterTitle,
    String note = '',
  }) async {
    final json = await _sendJson(
      'POST',
      '/api/v1/reading/source/bookmarks',
      query:
          'sourceId=${Uri.encodeQueryComponent(sourceId)}&bookUrl=${Uri.encodeQueryComponent(bookUrl)}',
      body: utf8.encode(jsonEncode({
        'chapterUrl': chapterUrl,
        'chapterIndex': chapterIndex,
        'chapterTitle': chapterTitle,
        'note': note,
      })),
    );
    return (json['bookmark'] as Map<String, dynamic>?) ??
        const <String, dynamic>{};
  }

  Future<void> deleteSourceBookmark(
    String sourceId,
    String bookmarkId, {
    required String bookUrl,
  }) async {
    await _sendJson(
      'DELETE',
      '/api/v1/reading/source/bookmarks/${Uri.encodeComponent(bookmarkId)}',
      query:
          'sourceId=${Uri.encodeQueryComponent(sourceId)}&bookUrl=${Uri.encodeQueryComponent(bookUrl)}',
    );
  }

  // ---- 自研书源引擎（用户自行导入书源；不内置书源） ----

  Future<List<Map<String, dynamic>>> listSources() async {
    final json = await _sendJson('GET', '/api/v1/sources');
    return (json['sources'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  Future<List<Map<String, dynamic>>> importSourcesJson(String rawJson) async {
    final json = await _sendJson(
      'POST',
      '/api/v1/sources',
      body: utf8.encode(rawJson),
    );
    return (json['sources'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  Future<void> deleteSource(String sourceId) async {
    await _sendJson('DELETE', '/api/v1/sources/${Uri.encodeComponent(sourceId)}');
  }

  Future<List<Map<String, dynamic>>> searchSource({
    required String sourceId,
    required String key,
  }) async {
    final json = await _sendJson(
      'GET',
      '/api/v1/sources/${Uri.encodeComponent(sourceId)}/search',
      query: 'key=${Uri.encodeQueryComponent(key)}',
    );
    return (json['results'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  Future<Map<String, dynamic>> sourceBook({
    required String sourceId,
    required String url,
  }) async {
    final json = await _sendJson(
      'GET',
      '/api/v1/sources/${Uri.encodeComponent(sourceId)}/book',
      query: 'url=${Uri.encodeQueryComponent(url)}',
    );
    return (json['book'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
  }

  Future<List<Map<String, dynamic>>> sourceToc({
    required String sourceId,
    required String url,
  }) async {
    final json = await _sendJson(
      'GET',
      '/api/v1/sources/${Uri.encodeComponent(sourceId)}/toc',
      query: 'url=${Uri.encodeQueryComponent(url)}',
    );
    return (json['chapters'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  Future<String> sourceContent({
    required String sourceId,
    required String url,
  }) async {
    final json = await _sendJson(
      'GET',
      '/api/v1/sources/${Uri.encodeComponent(sourceId)}/content',
      query: 'url=${Uri.encodeQueryComponent(url)}',
    );
    return json['content'] as String? ?? '';
  }
}
