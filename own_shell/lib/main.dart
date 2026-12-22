import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import 'own_core_client.dart';
import 'own_opds_page.dart';
import 'original_online_pages.dart';
import 'own_reader_preferences.dart';
import 'own_shell_utils.dart';
import 'own_sources_page.dart';
import 'own_tts_page.dart';

void main() {
  runApp(const XbpShellApp());
}

/// 小宝噗自研独立 App 壳（clean-room MVP）：只依赖 xiaobaopu_core。
class XbpShellApp extends StatelessWidget {
  const XbpShellApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '小宝噗 · 自研独立版',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFFD32F2F),
        useMaterial3: true,
      ),
      home: const OwnShelfPage(),
    );
  }
}

class OwnShelfPage extends StatefulWidget {
  const OwnShelfPage({super.key});

  @override
  State<OwnShelfPage> createState() => _OwnShelfPageState();
}

class _OwnShelfPageState extends State<OwnShelfPage> {
  bool _loading = true;
  bool _busy = false;
  String? _error;
  List<Map<String, dynamic>> _books = const [];
  Map<String, Map<String, dynamic>> _progress = const {};

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final books = await OwnCoreClient.instance.listBooks();
      List<Map<String, dynamic>> progress = const [];
      try {
        progress = await OwnCoreClient.instance.listProgress();
      } catch (_) {
        // 进度读取失败不影响书架列表。
      }
      if (!mounted) return;
      final progressMap = progressByBook(progress);
      setState(() {
        _progress = progressMap;
        _books = sortShelfBooksByRecentProgress(books, progressMap);
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _importBook({required bool epub}) async {
    if (_busy) return;
    final extension = epub ? 'epub' : 'txt';
    final file = await openFile(
      acceptedTypeGroups: [
        XTypeGroup(label: extension.toUpperCase(), extensions: [extension]),
      ],
    );
    if (file == null) return;
    setState(() => _busy = true);
    try {
      final bytes = await file.readAsBytes();
      final title = titleFromFileName(file.name);
      final book = epub
          ? await OwnCoreClient.instance.importEpub(title: title, bytes: bytes)
          : await OwnCoreClient.instance.importTxtBytes(title: title, bytes: bytes);
      _showMessage('已导入：${book['title'] ?? title}');
      await _reload();
    } catch (error) {
      _showMessage('导入失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteBook(Map<String, dynamic> book) async {
    final id = book['id'] as String? ?? '';
    final title = book['title'] as String? ?? '这本书';
    if (id.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除本地书'),
        content: Text('确定从自研书架删除《$title》吗？此操作不可恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      // 先取书签列表，删书后仍可逐个删除，避免留下孤立记录。
      List<Map<String, dynamic>> bookmarks = const [];
      try {
        bookmarks = await OwnCoreClient.instance.listBookmarks(id);
      } catch (_) {}
      await OwnCoreClient.instance.deleteBook(id);
      try {
        await OwnCoreClient.instance.deleteProgress(id);
      } catch (_) {}
      for (final bookmark in bookmarks) {
        final bookmarkId = bookmark['id'] as String?;
        if (bookmarkId == null || bookmarkId.isEmpty) continue;
        try {
          await OwnCoreClient.instance.deleteBookmark(id, bookmarkId);
        } catch (_) {}
      }
      _showMessage('已删除：$title');
      await _reload();
    } catch (error) {
      _showMessage('删除失败：$error');
    }
  }

  void _openOpds() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const OwnOpdsPage()),
    );
  }

  void _openSources() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const OwnSourcesPage()),
    );
  }

  void _openOriginalOnline() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const OriginalOnlineHomePage()),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 手机窄屏：只保留搜索图标，其余入口收进「更多」菜单，避免标题被挤成「小...」。
    final compactActions = MediaQuery.sizeOf(context).width < 560;
    return Scaffold(
      appBar: AppBar(
        title: const Text('小宝噗 · 自研书架'),
        actions: [
          IconButton(
            tooltip: '搜索本地书架',
            onPressed: _books.isEmpty
                ? null
                : () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const OwnLocalSearchPage(),
                      ),
                    ),
            icon: const Icon(Icons.search),
          ),
          if (compactActions)
            PopupMenuButton<String>(
              tooltip: '更多',
              onSelected: (value) {
                switch (value) {
                  case 'original_online':
                    _openOriginalOnline();
                  case 'opds':
                    _openOpds();
                  case 'sources':
                    _openSources();
                  case 'txt':
                    unawaited(_importBook(epub: false));
                  case 'epub':
                    unawaited(_importBook(epub: true));
                  case 'refresh':
                    unawaited(_reload());
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'original_online', child: Text('原作者在线书城')),
                PopupMenuItem(value: 'opds', child: Text('在线书库（OPDS）')),
                PopupMenuItem(value: 'sources', child: Text('书源引擎')),
                PopupMenuItem(value: 'txt', child: Text('导入 TXT')),
                PopupMenuItem(value: 'epub', child: Text('导入 EPUB')),
                PopupMenuItem(value: 'refresh', child: Text('刷新')),
              ],
            )
          else ...[
            IconButton(
              tooltip: '原作者在线书城',
              onPressed: _openOriginalOnline,
              icon: const Icon(Icons.explore_outlined),
            ),
            IconButton(
              tooltip: '在线书库（OPDS）',
              onPressed: _openOpds,
              icon: const Icon(Icons.cloud_outlined),
            ),
            IconButton(
              tooltip: '书源引擎',
              onPressed: _openSources,
              icon: const Icon(Icons.public),
            ),
            IconButton(
              tooltip: '导入 TXT',
              onPressed: _busy ? null : () => _importBook(epub: false),
              icon: const Icon(Icons.text_snippet_outlined),
            ),
            IconButton(
              tooltip: '导入 EPUB',
              onPressed: _busy ? null : () => _importBook(epub: true),
              icon: const Icon(Icons.auto_stories_outlined),
            ),
            IconButton(
              tooltip: '刷新',
              onPressed: _busy ? null : _reload,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ],
      ),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    final theme = Theme.of(context);
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 44),
              const SizedBox(height: 12),
              Text('自研核心暂不可用', style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(onPressed: _reload, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    if (_books.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.menu_book_outlined, size: 56),
              const SizedBox(height: 12),
              Text('自研书架还是空的', style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              const Text(
                '这是小宝噗自研独立 App 壳：本地阅读/听书用自研核心，\n'
                '原作者在线书城使用原作者 fqapi_core。\n'
                '可以直接看原在线书城，或导入本地 TXT/EPUB。',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    key: const ValueKey('own-shell-original-online'),
                    onPressed: _openOriginalOnline,
                    icon: const Icon(Icons.explore_outlined),
                    label: const Text('原作者在线书城'),
                  ),
                  FilledButton.icon(
                    onPressed: _busy ? null : () => _importBook(epub: false),
                    icon: const Icon(Icons.text_snippet_outlined),
                    label: const Text('导入 TXT'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : () => _importBook(epub: true),
                    icon: const Icon(Icons.auto_stories_outlined),
                    label: const Text('导入 EPUB'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }
    Map<String, dynamic>? continueBook;
    Map<String, dynamic>? continueProgress;
    for (final book in _books) {
      final bookId = book['id'] as String?;
      if (bookId == null) continue;
      final progress = _progress[bookId];
      if (progress != null) {
        continueBook = book;
        continueProgress = progress;
        break;
      }
    }
    final hasContinue = continueBook != null && continueProgress != null;
    return RefreshIndicator(
      onRefresh: _reload,
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: _books.length + (hasContinue ? 2 : 0),
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, rawIndex) {
          if (hasContinue && rawIndex == 0) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text(
                '继续阅读',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            );
          }
          if (hasContinue && rawIndex == 1) {
            final book = continueBook!;
            final progress = continueProgress!;
            final bookId = book['id'] as String? ?? '';
            final bookTitle = book['title'] as String? ?? '未命名';
            final chapterIndex = progress['chapterIndex'] as int? ?? 0;
            final label = progressLabel(progress);
            return ListTile(
              key: const ValueKey('own-shell-shelf-continue'),
              leading: const Icon(Icons.play_circle_outline),
              title: Text(bookTitle),
              subtitle: Text(label),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => OwnChapterPage(
                      bookId: bookId,
                      index: chapterIndex,
                      title: '$bookTitle · $label',
                    ),
                  ),
                );
                if (mounted) unawaited(_reload());
              },
            );
          }
          final index = rawIndex - (hasContinue ? 2 : 0);
          final book = _books[index];
          final id = book['id'] as String? ?? '';
          final title = book['title'] as String? ?? '未命名';
          final author = book['author'] as String? ?? '';
          final chapterCount = book['chapterCount'] as int? ?? 0;
          return ListTile(
            leading: const Icon(Icons.book_outlined),
            title: Text(title),
            subtitle: Text(
              [if (author.isNotEmpty) author, '$chapterCount 章'].join(' · '),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: '删除本地书',
                  onPressed: () => _deleteBook(book),
                  icon: const Icon(Icons.delete_outline),
                ),
                const Icon(Icons.chevron_right),
              ],
            ),
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => OwnBookPage(bookId: id, title: title),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class OwnBookPage extends StatefulWidget {
  const OwnBookPage({super.key, required this.bookId, required this.title});

  final String bookId;
  final String title;

  @override
  State<OwnBookPage> createState() => _OwnBookPageState();
}

class _OwnBookPageState extends State<OwnBookPage> {
  late Future<Map<String, dynamic>> _detail;
  Map<String, dynamic>? _progress;

  @override
  void initState() {
    super.initState();
    _detail = OwnCoreClient.instance.bookDetail(widget.bookId);
    _loadReadingState();
  }

  Future<void> _loadReadingState() async {
    try {
      final progress = await OwnCoreClient.instance.getProgress(widget.bookId);
      if (!mounted) return;
      setState(() => _progress = progress);
    } catch (_) {
      // 进度读取失败不影响目录。
    }
  }

  Future<void> _openChapter(int index, String title) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => OwnChapterPage(
          bookId: widget.bookId,
          index: index,
          title: title,
        ),
      ),
    );
    if (!mounted) return;
    unawaited(_loadReadingState());
    setState(() {
      _detail = OwnCoreClient.instance.bookDetail(widget.bookId);
    });
  }

  Future<void> _showBookmarks() async {
    List<Map<String, dynamic>> bookmarks;
    try {
      bookmarks = await OwnCoreClient.instance.listBookmarks(widget.bookId);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('加载书签失败：$error')),
        );
      }
      return;
    }
    if (!mounted) return;
    if (bookmarks.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('还没有书签，可在阅读页右上角添加')),
      );
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        var items = List<Map<String, dynamic>>.from(bookmarks);
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return SizedBox(
              height: 360,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(14),
                    child: Text(
                      '书签（${items.length}）',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  Expanded(
                    child: items.isEmpty
                        ? const Center(child: Text('没有书签'))
                        : ListView.separated(
                            itemCount: items.length,
                            separatorBuilder: (_, _) => const Divider(height: 1),
                            itemBuilder: (context, index) {
                              final bookmark = items[index];
                              final chapterIndex =
                                  bookmark['chapterIndex'] as int? ?? 0;
                              final title = bookmark['chapterTitle'] as String? ??
                                  '第 ${chapterIndex + 1} 章';
                              final note = bookmark['note'] as String? ?? '';
                              return ListTile(
                                leading: const Icon(Icons.bookmark_outline),
                                title: Text(title),
                                subtitle: Text(
                                  note.isEmpty
                                      ? '第 ${chapterIndex + 1} 章'
                                      : '第 ${chapterIndex + 1} 章 · $note',
                                ),
                                trailing: IconButton(
                                  tooltip: '删除书签',
                                  icon: const Icon(Icons.delete_outline),
                                  onPressed: () async {
                                    try {
                                      await OwnCoreClient.instance.deleteBookmark(
                                        widget.bookId,
                                        bookmark['id'] as String? ?? '',
                                      );
                                      if (!mounted) return;
                                      setSheetState(() => items.removeWhere(
                                            (item) =>
                                                item['id'] == bookmark['id'],
                                          ));
                                    } catch (error) {
                                      if (mounted) {
                                        ScaffoldMessenger.of(this.context)
                                            .showSnackBar(
                                          SnackBar(
                                            content: Text('删除书签失败：$error'),
                                          ),
                                        );
                                      }
                                    }
                                  },
                                ),
                                onTap: () {
                                  Navigator.of(sheetContext).pop();
                                  _openChapter(chapterIndex, title);
                                },
                              );
                            },
                          ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          IconButton(
            key: const ValueKey('own-shell-bookmarks'),
            tooltip: '书签',
            onPressed: _showBookmarks,
            icon: const Icon(Icons.bookmark_border),
          ),
        ],
      ),
      body: FutureBuilder<Map<String, dynamic>>(
        future: _detail,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text('加载目录失败：${snapshot.error}'),
              ),
            );
          }
          final book = snapshot.data ?? const <String, dynamic>{};
          final author = book['author'] as String? ?? '';
          final chapters = asMapList(book['chapters']);
          final savedChapter = _progress?['chapterIndex'] as int?;
          final resumeIndex = savedChapter != null &&
                  savedChapter >= 0 &&
                  savedChapter < chapters.length
              ? savedChapter
              : null;
          final resumeTitle = resumeIndex == null
              ? ''
              : chapterLabel(chapters[resumeIndex], resumeIndex);
          final hasResume = resumeIndex != null;
          return ListView.separated(
            itemCount: chapters.length + (hasResume ? 2 : 1),
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, rawIndex) {
              if (rawIndex == 0) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                  child: Text(
                    [
                      if (author.isNotEmpty) author,
                      '共 ${chapters.length} 章',
                    ].join(' · '),
                  ),
                );
              }
              if (hasResume && rawIndex == 1) {
                return ListTile(
                  key: const ValueKey('own-shell-continue-reading'),
                  leading: const Icon(Icons.play_circle_outline),
                  title: Text('继续阅读 · $resumeTitle'),
                  subtitle: const Text('已保存的阅读进度'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _openChapter(resumeIndex, resumeTitle),
                );
              }
              final index = rawIndex - (hasResume ? 2 : 1);
              final chapter = chapters[index];
              final title = chapterLabel(chapter, index);
              return ListTile(
                title: Text(title),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _openChapter(
                  chapter['index'] as int? ?? index,
                  title,
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class OwnChapterPage extends StatefulWidget {
  const OwnChapterPage({
    super.key,
    required this.bookId,
    required this.index,
    required this.title,
  });

  final String bookId;
  final int index;
  final String title;

  @override
  State<OwnChapterPage> createState() => _OwnChapterPageState();
}

class _OwnChapterPageState extends State<OwnChapterPage> {
  late final Future<Map<String, dynamic>> _chapter;
  final ScrollController _scrollController = ScrollController();
  double _fontSize = OwnReaderPreferences.defaultFontSize;
  OwnReaderTheme _theme = OwnReaderTheme.light;
  bool _restoring = true;
  Timer? _saveTimer;
  double _pendingOffset = 0;
  String _listenContent = '';

  @override
  void initState() {
    super.initState();
    _chapter = OwnCoreClient.instance.chapter(widget.bookId, widget.index);
    _initReader();
  }

  Future<void> _initReader() async {
    try {
      final results = await Future.wait<Object?>([
        OwnReaderPreferences.loadFontSize(),
        OwnReaderPreferences.loadTheme(),
        OwnCoreClient.instance.getProgress(widget.bookId),
      ]);
      if (!mounted) return;
      _fontSize = results[0] as double;
      _theme = results[1] as OwnReaderTheme;
      final progress = results[2] as Map<String, dynamic>?;
      final sameChapter =
          progress != null && (progress['chapterIndex'] as int?) == widget.index;
      _pendingOffset = sameChapter
          ? ((progress['offset'] as num?)?.toDouble() ?? 0)
          : 0;
      setState(() {});
      if (!sameChapter) {
        unawaited(
          OwnCoreClient.instance
              .saveProgress(widget.bookId, widget.index)
              .catchError((Object _) {}),
        );
      }
    } catch (_) {
      _pendingOffset = 0;
      _restoring = false;
    }
    try {
      final chapter = await _chapter;
      if (mounted) {
        setState(() => _listenContent = chapter['content'] as String? ?? '');
      }
    } catch (_) {}
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final controller = _scrollController;
      if (_pendingOffset > 0 && controller.hasClients) {
        final target = _pendingOffset
            .clamp(0.0, controller.position.maxScrollExtent)
            .toDouble();
        controller.jumpTo(target);
      }
      _restoring = false;
    });
  }

  void _scheduleSaveOffset() {
    if (_restoring) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 450), () {
      if (!mounted || !_scrollController.hasClients) return;
      final offset = _scrollController.offset.round();
      unawaited(
        OwnCoreClient.instance
            .saveProgress(
              widget.bookId,
              widget.index,
              offset: offset < 0 ? 0 : offset,
            )
            .catchError((Object _) {}),
      );
    });
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  Future<OwnTtsChapter?> _loadNextChapterForListen() async {
    final client = OwnCoreClient.instance;
    final detail = await client.bookDetail(widget.bookId);
    final chapters = asMapList(detail['chapters']);
    final nextIndex = widget.index + 1;
    Map<String, dynamic>? nextChapter;
    for (final chapter in chapters) {
      if ((chapter['index'] as int?) == nextIndex) {
        nextChapter = chapter;
        break;
      }
    }
    if (nextChapter == null) return null;
    final nextTitle = chapterLabel(nextChapter, nextIndex);
    final chapter = await client.chapter(widget.bookId, nextIndex);
    unawaited(
      client
          .saveProgress(widget.bookId, nextIndex)
          .catchError((Object _) {}),
    );
    return OwnTtsChapter(
      title: nextTitle,
      content: chapter['content'] as String? ?? '',
    );
  }

  Future<void> _addBookmark() async {
    try {
      await OwnCoreClient.instance.addBookmark(
        widget.bookId,
        chapterIndex: widget.index,
        title: widget.title,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已添加书签')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('添加书签失败：$error')),
      );
    }
  }

  Future<void> _showReaderSettings() async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '阅读设置',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        const Text('字号'),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Slider(
                            value: _fontSize,
                            min: OwnReaderPreferences.minFontSize,
                            max: OwnReaderPreferences.maxFontSize,
                            divisions: 16,
                            label: '${_fontSize.round()}',
                            onChanged: (value) {
                              setState(() => _fontSize = value);
                              setSheetState(() {});
                              unawaited(OwnReaderPreferences.saveFontSize(value));
                            },
                          ),
                        ),
                        Text('${_fontSize.round()}'),
                      ],
                    ),
                    const SizedBox(height: 12),
                    const Text('主题'),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 10,
                      children: OwnReaderTheme.values.map((theme) {
                        final selected = _theme == theme;
                        return ChoiceChip(
                          label: Text(OwnReaderPreferences.labelOf(theme)),
                          selected: selected,
                          onSelected: (_) {
                            setState(() => _theme = theme);
                            setSheetState(() {});
                            unawaited(OwnReaderPreferences.saveTheme(theme));
                          },
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  ({Color background, Color foreground}) _readerColors() {
    return switch (_theme) {
      OwnReaderTheme.light => (
        background: const Color(0xFFFFFFFF),
        foreground: const Color(0xFF1A1A1A),
      ),
      OwnReaderTheme.sepia => (
        background: const Color(0xFFF5ECD8),
        foreground: const Color(0xFF4B3A2A),
      ),
      OwnReaderTheme.dark => (
        background: const Color(0xFF161616),
        foreground: const Color(0xFFD8D8D8),
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = _readerColors();
    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          IconButton(
            key: const ValueKey('own-shell-tts-open'),
            tooltip: '听书',
            onPressed: _listenContent.isEmpty
                ? null
                : () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => OwnTtsPage(
                          title: widget.title,
                          content: _listenContent,
                          onLoadNext: _loadNextChapterForListen,
                        ),
                      ),
                    ),
            icon: const Icon(Icons.headphones),
          ),
          IconButton(
            key: const ValueKey('own-shell-reader-settings'),
            tooltip: '阅读设置',
            onPressed: _showReaderSettings,
            icon: const Icon(Icons.text_fields),
          ),
          IconButton(
            key: const ValueKey('own-shell-add-bookmark'),
            tooltip: '添加书签',
            onPressed: _addBookmark,
            icon: const Icon(Icons.bookmark_add_outlined),
          ),
        ],
      ),
      body: FutureBuilder<Map<String, dynamic>>(
        future: _chapter,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  '加载正文失败：${snapshot.error}',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: colors.foreground),
                ),
              ),
            );
          }
          final chapter = snapshot.data ?? const <String, dynamic>{};
          final content = chapter['content'] as String? ?? '';
          return NotificationListener<ScrollNotification>(
            onNotification: (_) {
              _scheduleSaveOffset();
              return false;
            },
            child: SingleChildScrollView(
              controller: _scrollController,
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    chapter['title'] as String? ?? widget.title,
                    style: theme.textTheme.titleLarge?.copyWith(
                      color: colors.foreground,
                    ),
                  ),
                  const SizedBox(height: 16),
                  SelectableText(
                    content,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      height: 1.8,
                      fontSize: _fontSize,
                      color: colors.foreground,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 自研独立壳 · 本地书架搜索（书名/作者/章节名/正文，由核心检索）。
class OwnLocalSearchPage extends StatefulWidget {
  const OwnLocalSearchPage({super.key});

  @override
  State<OwnLocalSearchPage> createState() => _OwnLocalSearchPageState();
}

class _OwnLocalSearchPageState extends State<OwnLocalSearchPage> {
  final TextEditingController _controller = TextEditingController();
  bool _searching = false;
  bool _searched = false;
  String? _error;
  List<Map<String, dynamic>> _results = const [];
  bool _truncated = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final key = _controller.text.trim();
    if (key.isEmpty || _searching) return;
    setState(() {
      _searching = true;
      _searched = true;
      _error = null;
    });
    try {
      final json = await OwnCoreClient.instance.searchLocal(key);
      if (!mounted) return;
      setState(() {
        _results = asMapList(json['results']);
        _truncated = json['truncated'] == true;
        _searching = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _searching = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('搜索本地书架')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: TextField(
              controller: _controller,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _search(),
              decoration: InputDecoration(
                hintText: '输入书名、作者或正文关键词',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: IconButton(
                  tooltip: '搜索',
                  onPressed: _searching ? null : _search,
                  icon: const Icon(Icons.arrow_forward),
                ),
              ),
            ),
          ),
          if (_truncated)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text('结果较多，仅显示前 100 条', style: theme.textTheme.bodySmall),
            ),
          Expanded(
            child: _searching
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text('搜索失败：$_error', textAlign: TextAlign.center),
                    ),
                  )
                : !_searched
                ? Center(
                    child: Text('输入关键词后点击搜索', style: theme.textTheme.bodyMedium),
                  )
                : _results.isEmpty
                ? const Center(child: Text('没有找到匹配内容'))
                : ListView.separated(
                    itemCount: _results.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final result = _results[index];
                      final bookId = result['bookId'] as String? ?? '';
                      final isChapter = localSearchResultIsChapter(result);
                      return ListTile(
                        leading: Icon(
                          isChapter ? Icons.article_outlined : Icons.book_outlined,
                        ),
                        title: Text(localSearchResultTitle(result)),
                        subtitle: Text(localSearchResultSubtitle(result)),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: bookId.isEmpty
                            ? null
                            : () {
                                if (isChapter) {
                                  final chapterIndex =
                                      result['chapterIndex'] as int? ?? 0;
                                  Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => OwnChapterPage(
                                        bookId: bookId,
                                        index: chapterIndex,
                                        title: localSearchResultTitle(result),
                                      ),
                                    ),
                                  );
                                } else {
                                  Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => OwnBookPage(
                                        bookId: bookId,
                                        title: localSearchResultTitle(result),
                                      ),
                                    ),
                                  );
                                }
                              },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
