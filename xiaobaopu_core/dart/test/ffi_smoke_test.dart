import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaobaopu_core_bindings/src/rust/frb_generated.dart';
import 'package:xiaobaopu_core_bindings/src/rust/lib.dart' as core;

/// 端到端验证真实 DLL：Dart → flutter_rust_bridge 2.13 → xiaobaopu_core.dll。
///
/// 需要先在本机执行 `cargo build --release`（产物在 `../target/release/`）。
/// 当前只覆盖 Windows（因为只有该平台的 DLL 已构建）；其他平台自动跳过。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String? findLibrary() {
    final candidates = <String>[
      if (Platform.environment['XIAOBAOPU_CORE_LIBRARY'] case final String env)
        env,
      '${Directory.current.parent.path}${Platform.pathSeparator}target'
          '${Platform.pathSeparator}release${Platform.pathSeparator}xiaobaopu_core.dll',
      '${Directory.current.path}${Platform.pathSeparator}xiaobaopu_core'
          '${Platform.pathSeparator}target${Platform.pathSeparator}release'
          '${Platform.pathSeparator}xiaobaopu_core.dll',
    ];
    for (final candidate in candidates) {
      if (File(candidate).existsSync()) return candidate;
    }
    return null;
  }

  test(
    'Dart FFI 调用自研核心：生命周期、本地 TXT 导入与读取',
    () async {
      final libraryPath = findLibrary();
      if (libraryPath == null) {
        markTestSkipped('xiaobaopu_core.dll 未构建；请先运行 cargo build --release');
        return;
      }
      await RustLib.init(externalLibrary: ExternalLibrary.open(libraryPath));

      expect(await core.version(), startsWith('xiaobaopu_core '));

      final runtimeDir = await Directory.systemTemp.createTemp('xbp-dart-ffi-');
      try {
        final running = await core.init(
          configPath: '',
          poolPath: '',
          filterPath: '',
          runtimeDir: runtimeDir.path,
          port: 0,
          lanShare: false,
          mockUpstreamOrigin: '',
        );
        expect(running, 'running');
        expect(await core.status(), 'running');
        expect(await core.baseUrl(), startsWith('http://127.0.0.1:'));
        expect((await core.sessionCapability()).length, 32);

        final created = await core.request(
          requestId: 'dart-import-1',
          method: 'POST',
          path: '/api/v1/local/books',
          query: '',
          body: utf8.encode(
            jsonEncode({
              'title': 'Dart 到 FRB 的小宝书',
              'author': '小宝科技',
              'content': '第一章 开始\n小宝核心被 Dart 调用了。\n第二章 结束\n一切正常。',
            }),
          ),
          timeoutMs: 0,
        );
        expect(created.status, 201, reason: utf8.decode(created.body));
        final createdJson =
            jsonDecode(utf8.decode(created.body)) as Map<String, dynamic>;
        final book = createdJson['book'] as Map<String, dynamic>;
        expect(book['title'], 'Dart 到 FRB 的小宝书');
        expect(book['chapterCount'], 2);
        final bookId = book['id'] as String;

        final chapter = await core.request(
          requestId: 'dart-chapter-1',
          method: 'GET',
          path: '/api/v1/local/books/$bookId/chapters/0',
          query: '',
          body: const [],
          timeoutMs: 0,
        );
        expect(chapter.status, 200, reason: utf8.decode(chapter.body));
        final chapterJson =
            jsonDecode(utf8.decode(chapter.body)) as Map<String, dynamic>;
        expect(chapterJson['title'], '第一章 开始');
        expect(chapterJson['content'], contains('小宝核心被 Dart 调用了'));

        final listed = await core.request(
          requestId: 'dart-list-1',
          method: 'GET',
          path: '/api/v1/local/books',
          query: '',
          body: const [],
          timeoutMs: 0,
        );
        expect(listed.status, 200);
        final listJson =
            jsonDecode(utf8.decode(listed.body)) as Map<String, dynamic>;
        expect((listJson['books'] as List).length, 1);

        await core.shutdown();
        expect(await core.status(), 'starting');
      } finally {
        try {
          await core.shutdown();
        } catch (_) {}
        await runtimeDir.delete(recursive: true);
      }
    },
    skip: Platform.isWindows ? false : '仅 Windows 自研核心产物已构建',
  );
}
