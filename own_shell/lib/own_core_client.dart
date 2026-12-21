import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_io.dart'
    show ExternalLibrary;
import 'package:path_provider/path_provider.dart';
import 'package:xiaobaopu_core_bindings/xiaobaopu_core.dart' as own;

import 'own_shell_utils.dart';

/// 独立自研 App 壳对 xiaobaopu_core 的唯一客户端。
///
/// 不引用原作者 fqapi_core、不引用 root 的 GPL App 壳业务代码。
class OwnCoreClient {
  OwnCoreClient._();

  static final OwnCoreClient instance = OwnCoreClient._();

  Future<void>? _starting;
  bool _started = false;
  int _sequence = 0;

  Future<void> ensureStarted() {
    if (_started) return Future<void>.value();
    return _starting ??= _start();
  }

  Future<void> _start() async {
    try {
      if (Platform.isAndroid) {
        await own.RustLib.init();
      } else if (Platform.isIOS) {
        // iOS 将 xiaobaopu_core 静态库链接进 Runner 主二进制（见 ios/README-IOS.md），
        // 因此通过 process() 在当前进程中解析 FRB 符号。
        await own.RustLib.init(
          externalLibrary: ExternalLibrary.process(iKnowHowToUseIt: true),
        );
      } else if (Platform.isWindows) {
        final exeDir = File(Platform.resolvedExecutable).parent.path;
        final separator = Platform.pathSeparator;
        final candidates = <String>[
          if (Platform.environment['XIAOBAOPU_CORE_LIBRARY'] case final String env)
            env,
          '$exeDir${separator}xiaobaopu_core.dll',
          '${Directory.current.path}${separator}xiaobaopu_core${separator}target${separator}release${separator}xiaobaopu_core.dll',
          '${Directory.current.path}$separator..${separator}xiaobaopu_core${separator}target${separator}release${separator}xiaobaopu_core.dll',
        ];
        String? libraryPath;
        for (final candidate in candidates) {
          if (File(candidate).existsSync()) {
            libraryPath = candidate;
            break;
          }
        }
        if (libraryPath == null) {
          throw StateError('未找到 xiaobaopu_core.dll，请先构建自研核心');
        }
        await own.RustLib.init(
          externalLibrary: ExternalLibrary.open(libraryPath),
        );
      } else {
        throw StateError('自研独立壳目前仅支持 Windows、Android 与 iOS 工程预览');
      }

      final support = await getApplicationSupportDirectory();
      final runtimeDir = Directory(
        '${support.path}${Platform.pathSeparator}own_shell',
      );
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
        throw StateError('自研核心初始化失败：$status');
      }
      _started = true;
    } catch (error) {
      _starting = null;
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _requestJson(
    String method,
    String path, {
    String query = '',
    List<int> body = const <int>[],
  }) async {
    await ensureStarted();
    _sequence++;
    final response = await own.request(
      requestId: 'own-shell-$_sequence',
      method: method,
      path: path,
      query: query,
      body: body,
      timeoutMs: 15000,
    );
    final text = utf8.decode(response.body, allowMalformed: true);
    Object? decoded;
    try {
      decoded = text.isEmpty ? null : jsonDecode(text);
    } catch (_) {
      decoded = null;
    }
    if (response.status < 200 || response.status >= 300) {
      final message = decoded is Map
          ? (decoded['message'] ?? decoded['error'] ?? text)
          : text;
      throw StateError('请求失败（${response.status}）：$message');
    }
    if (decoded is! Map<String, dynamic>) {
      throw StateError('自研核心返回了无法识别的响应');
    }
    return decoded;
  }

  Future<List<Map<String, dynamic>>> listBooks() async {
    final json = await _requestJson('GET', '/api/v1/local/books');
    return (json['books'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  Future<void> deleteBook(String bookId) async {
    await _requestJson(
      'DELETE',
      '/api/v1/local/books/${Uri.encodeComponent(bookId)}',
    );
  }

  /// 在自研本地书架中搜索（书名/作者/章节名/正文），由核心返回匹配结果。
  Future<Map<String, dynamic>> searchLocal(String query) async {
    return _requestJson(
      'GET',
      '/api/v1/local/search',
      query: 'query=${Uri.encodeQueryComponent(query)}',
    );
  }

  Future<Map<String, dynamic>> importTxtBytes({
    required String title,
    required List<int> bytes,
  }) async {
    final json = await _requestJson(
      'POST',
      '/api/v1/local/books/txt',
      query: 'title=${Uri.encodeQueryComponent(title)}&author=',
      body: bytes,
    );
    return (json['book'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
  }

  Future<Map<String, dynamic>> importEpub({
    required String title,
    required List<int> bytes,
  }) async {
    final json = await _requestJson(
      'POST',
      '/api/v1/local/books/epub',
      query: 'title=${Uri.encodeQueryComponent(title)}&author=',
      body: bytes,
    );
    return (json['book'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
  }

  Future<Map<String, dynamic>> bookDetail(String bookId) async {
    final json = await _requestJson(
      'GET',
      '/api/v1/local/books/${Uri.encodeComponent(bookId)}',
    );
    return (json['book'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
  }

  Future<Map<String, dynamic>> chapter(String bookId, int index) async {
    return _requestJson(
      'GET',
      '/api/v1/local/books/${Uri.encodeComponent(bookId)}/chapters/$index',
    );
  }

  // ---- 本地阅读进度与书签（自研核心持久化） ----

  Future<void> deleteProgress(String bookId) async {
    await _requestJson(
      'DELETE',
      '/api/v1/reading/progress/${Uri.encodeComponent(bookId)}',
    );
  }

  Future<List<Map<String, dynamic>>> listProgress() async {
    final json = await _requestJson('GET', '/api/v1/reading/progress');
    return asMapList(json['progress']);
  }

  Future<Map<String, dynamic>?> getProgress(String bookId) async {
    final json = await _requestJson(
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
    await _requestJson(
      'PUT',
      '/api/v1/reading/progress/${Uri.encodeComponent(bookId)}',
      body: utf8.encode(jsonEncode({
        'chapterIndex': chapterIndex,
        'offset': offset,
      })),
    );
  }

  Future<List<Map<String, dynamic>>> listBookmarks(String bookId) async {
    final json = await _requestJson(
      'GET',
      '/api/v1/reading/bookmarks/${Uri.encodeComponent(bookId)}',
    );
    return asMapList(json['bookmarks']);
  }

  Future<Map<String, dynamic>> addBookmark(
    String bookId, {
    required int chapterIndex,
    required String title,
    String note = '',
  }) async {
    final json = await _requestJson(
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
    await _requestJson(
      'DELETE',
      '/api/v1/reading/bookmarks/${Uri.encodeComponent(bookId)}/${Uri.encodeComponent(bookmarkId)}',
    );
  }

  // ---- 自研书源引擎（用户自行导入 JSON 书源；不内置任何书源） ----

  Future<List<Map<String, dynamic>>> listSources() async {
    final json = await _requestJson('GET', '/api/v1/sources');
    return asMapList(json['sources']);
  }

  Future<List<Map<String, dynamic>>> importSourcesJson(String rawJson) async {
    final json = await _requestJson(
      'POST',
      '/api/v1/sources',
      body: utf8.encode(rawJson),
    );
    return asMapList(json['sources']);
  }

  Future<void> deleteSource(String sourceId) async {
    await _requestJson(
      'DELETE',
      '/api/v1/sources/${Uri.encodeComponent(sourceId)}',
    );
  }

  Future<List<Map<String, dynamic>>> searchSource({
    required String sourceId,
    required String key,
  }) async {
    final json = await _requestJson(
      'GET',
      '/api/v1/sources/${Uri.encodeComponent(sourceId)}/search',
      query: 'key=${Uri.encodeQueryComponent(key)}',
    );
    return asMapList(json['results']);
  }

  Future<Map<String, dynamic>> sourceBook({
    required String sourceId,
    required String url,
  }) async {
    final json = await _requestJson(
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
    final json = await _requestJson(
      'GET',
      '/api/v1/sources/${Uri.encodeComponent(sourceId)}/toc',
      query: 'url=${Uri.encodeQueryComponent(url)}',
    );
    return asMapList(json['chapters']);
  }

  Future<String> sourceContent({
    required String sourceId,
    required String url,
  }) async {
    final json = await _requestJson(
      'GET',
      '/api/v1/sources/${Uri.encodeComponent(sourceId)}/content',
      query: 'url=${Uri.encodeQueryComponent(url)}',
    );
    return json['content'] as String? ?? '';
  }

  // ---- 书源阅读进度与书签（按 sourceId + bookUrl 持久化） ----

  Future<Map<String, dynamic>?> getSourceProgress(
    String sourceId,
    String bookUrl,
  ) async {
    final json = await _requestJson(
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
    await _requestJson(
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
    final json = await _requestJson(
      'GET',
      '/api/v1/reading/source/bookmarks',
      query:
          'sourceId=${Uri.encodeQueryComponent(sourceId)}&bookUrl=${Uri.encodeQueryComponent(bookUrl)}',
    );
    return asMapList(json['bookmarks']);
  }

  Future<Map<String, dynamic>> addSourceBookmark(
    String sourceId, {
    required String bookUrl,
    required String chapterUrl,
    required int chapterIndex,
    required String chapterTitle,
    String note = '',
  }) async {
    final json = await _requestJson(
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
    await _requestJson(
      'DELETE',
      '/api/v1/reading/source/bookmarks/${Uri.encodeComponent(bookmarkId)}',
      query:
          'sourceId=${Uri.encodeQueryComponent(sourceId)}&bookUrl=${Uri.encodeQueryComponent(bookUrl)}',
    );
  }

  // ---- 自研在线书库：OPDS 目录浏览与下载入库（公共领域/自建书库） ----

  Future<List<Map<String, dynamic>>> listCatalogs() async {
    final json = await _requestJson('GET', '/api/v1/online/catalogs');
    return asMapList(json['catalogs']);
  }

  Future<Map<String, dynamic>> addCatalog({
    required String title,
    required String url,
  }) async {
    final json = await _requestJson(
      'POST',
      '/api/v1/online/catalogs',
      body: utf8.encode(jsonEncode({'title': title, 'url': url})),
    );
    return (json['catalog'] as Map<String, dynamic>?) ??
        const <String, dynamic>{};
  }

  Future<void> deleteCatalog(String catalogId) async {
    await _requestJson(
      'DELETE',
      '/api/v1/online/catalogs/${Uri.encodeComponent(catalogId)}',
    );
  }

  Future<Map<String, dynamic>> opdsFeed(
    String catalogId, {
    String? url,
  }) async {
    return _requestJson(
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
    final json = await _requestJson(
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
}
