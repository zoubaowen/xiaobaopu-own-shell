import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../services/own_core_service.dart';
import '../services/own_reader_preferences.dart';
import 'own_core_listen_page.dart';
import 'own_core_opds_page.dart';
import 'own_core_sources_page.dart';

/// 小宝核心（自研）本地书架：独立于原作者核心，支持导入 TXT / EPUB 并阅读。
class OwnCorePage extends StatefulWidget {
  const OwnCorePage({super.key});

  @override
  State<OwnCorePage> createState() => _OwnCorePageState();
}

class _OwnCorePageState extends State<OwnCorePage> {
  bool _loading = true;
  bool _busy = false;
  String? _error;
  List<Map<String, dynamic>> _books = const [];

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
      final books = await OwnCoreService.instance.listBooks();
      if (!mounted) return;
      setState(() {
        _books = books;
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

  Future<void> _pickAndImport({required bool epub}) async {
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
      final title = p.basenameWithoutExtension(file.name);
      if (epub) {
        await OwnCoreService.instance.importEpub(
          title: title.isEmpty ? '未命名书籍' : title,
          author: '',
          bytes: bytes,
        );
      } else {
        // 原始字节交给自研核心自动识别 UTF-8 / UTF-16 / GB18030(GBK)，不再在
        // Dart 侧强按 UTF-8 解码，避免中文 TXT 乱码。
        await OwnCoreService.instance.importTxtBytes(
          title: title.isEmpty ? '未命名书籍' : title,
          author: '',
          bytes: bytes,
        );
      }
      _showMessage('已导入：$title');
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
        content: Text('确定从自研核心书架删除《$title》吗？此操作不可恢复。'),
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
      await OwnCoreService.instance.deleteBook(id);
      _showMessage('已删除：$title');
      await _reload();
    } catch (error) {
      _showMessage('删除失败：$error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('小宝核心 · 本地书架'),
        actions: [
          IconButton(
            tooltip: '在线书库（OPDS）',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const OwnCoreOpdsPage(),
              ),
            ),
            icon: const Icon(Icons.cloud_outlined),
          ),
          IconButton(
            tooltip: '书源引擎',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const OwnCoreSourcesPage(),
              ),
            ),
            icon: const Icon(Icons.public),
          ),
          IconButton(
            tooltip: '导入 TXT',
            onPressed: _busy ? null : () => _pickAndImport(epub: false),
            icon: const Icon(Icons.text_snippet_outlined),
          ),
          IconButton(
            tooltip: '导入 EPUB',
            onPressed: _busy ? null : () => _pickAndImport(epub: true),
            icon: const Icon(Icons.auto_stories_outlined),
          ),
          IconButton(
            tooltip: '刷新',
            onPressed: _busy ? null : _reload,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _buildBody(theme),
    );
  }

  Widget _buildBody(ThemeData theme) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 40),
              const SizedBox(height: 12),
              Text('小宝核心暂时不可用', style: theme.textTheme.titleMedium),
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
              const Icon(Icons.menu_book_outlined, size: 48),
              const SizedBox(height: 12),
              Text('自研核心书架还是空的', style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              const Text('点击右上角按钮导入本地 TXT 或 EPUB 电子书（UTF-8 文本）。',
                  textAlign: TextAlign.center),
              const SizedBox(height: 20),
              Wrap(
                spacing: 12,
                children: [
                  FilledButton.icon(
                    onPressed: _busy ? null : () => _pickAndImport(epub: false),
                    icon: const Icon(Icons.text_snippet_outlined),
                    label: const Text('导入 TXT'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : () => _pickAndImport(epub: true),
                    icon: const Icon(Icons.auto_stories_outlined),
                    label: const Text('导入 EPUB'),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              Text(
                '该页面使用小宝科技自研核心（GPL-3.0），与原有在线核心相互独立。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _reload,
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: _books.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final book = _books[index];
          final title = book['title'] as String? ?? '未命名';
          final author = book['author'] as String? ?? '';
          final chapterCount = book['chapterCount'] as int? ?? 0;
          final id = book['id'] as String? ?? '';
          return ListTile(
            leading: const Icon(Icons.book_outlined),
            title: Text(title),
            subtitle: Text(
              [if (author.isNotEmpty) author, '$chapterCount 章'].join(' · '),
            ),
            trailing: IconButton(
              tooltip: '删除',
              onPressed: () => _deleteBook(book),
              icon: const Icon(Icons.delete_outline),
            ),
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => OwnCoreBookPage(bookId: id, title: title),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// 自研核心本地书详情：章节目录。
class OwnCoreBookPage extends StatefulWidget {
  const OwnCoreBookPage({super.key, required this.bookId, required this.title});

  final String bookId;
  final String title;

  @override
  State<OwnCoreBookPage> createState() => _OwnCoreBookPageState();
}

class _OwnCoreBookPageState extends State<OwnCoreBookPage> {
  late Future<Map<String, dynamic>> _detail;
  Map<String, dynamic>? _progress;

  @override
  void initState() {
    super.initState();
    _detail = OwnCoreService.instance.bookDetail(widget.bookId);
    _loadReadingState();
  }

  Future<void> _loadReadingState() async {
    try {
      final progress =
          await OwnCoreService.instance.getProgress(widget.bookId);
      if (!mounted) return;
      setState(() => _progress = progress);
    } catch (_) {
      // 进度读取失败不影响阅读目录本身。
    }
  }

  Future<void> _openChapter(int index, String title) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => OwnCoreChapterPage(
          bookId: widget.bookId,
          index: index,
          title: title,
        ),
      ),
    );
    if (!mounted) return;
    unawaited(_loadReadingState());
    setState(() {
      _detail = OwnCoreService.instance.bookDetail(widget.bookId);
    });
  }

  Future<void> _showBookmarks() async {
    List<Map<String, dynamic>> bookmarks;
    try {
      bookmarks = await OwnCoreService.instance.listBookmarks(widget.bookId);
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
                                      await OwnCoreService.instance.deleteBookmark(
                                        widget.bookId,
                                        bookmark['id'] as String? ?? '',
                                      );
                                      if (!mounted) return;
                                      setSheetState(() => items.removeWhere(
                                            (item) =>
                                                item['id'] == bookmark['id'],
                                          ));
                                      unawaited(_loadReadingState());
                                    } catch (error) {
                                      if (mounted) {
                                        ScaffoldMessenger.of(this.context).showSnackBar(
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
            key: const ValueKey('open-book-bookmarks'),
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
            return Center(child: Text('加载目录失败：${snapshot.error}'));
          }
          final book = snapshot.data ?? const <String, dynamic>{};
          final chapters = (book['chapters'] as List<dynamic>? ?? const [])
              .whereType<Map<String, dynamic>>()
              .toList();
          if (chapters.isEmpty) {
            return const Center(child: Text('这本书没有可读章节'));
          }
          final savedChapter = _progress?['chapterIndex'] as int?;
          final resumeIndex =
              savedChapter != null && savedChapter >= 0 && savedChapter < chapters.length
                  ? savedChapter
                  : null;
          final resumeTitle = resumeIndex == null
              ? ''
              : (chapters[resumeIndex]['title'] as String? ??
                  '第 ${resumeIndex + 1} 章');
          final hasResume = resumeIndex != null;
          return ListView.separated(
            itemCount: chapters.length + (hasResume ? 1 : 0),
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, rawIndex) {
              if (hasResume && rawIndex == 0) {
                return ListTile(
                  key: const ValueKey('continue-reading'),
                  leading: const Icon(Icons.play_circle_outline),
                  title: Text('继续阅读 · $resumeTitle'),
                  subtitle: const Text('已保存的阅读进度'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _openChapter(resumeIndex, resumeTitle),
                );
              }
              final index = hasResume ? rawIndex - 1 : rawIndex;
              final chapter = chapters[index];
              final title = chapter['title'] as String? ?? '第 ${index + 1} 章';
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

/// 自研核心章节正文阅读页。
class OwnCoreChapterPage extends StatefulWidget {
  const OwnCoreChapterPage({
    super.key,
    required this.bookId,
    required this.index,
    required this.title,
  });

  final String bookId;
  final int index;
  final String title;

  @override
  State<OwnCoreChapterPage> createState() => _OwnCoreChapterPageState();
}

class _OwnCoreChapterPageState extends State<OwnCoreChapterPage> {
  late Future<Map<String, dynamic>> _chapter;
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
    _chapter = OwnCoreService.instance.chapter(widget.bookId, widget.index);
    _initReader();
  }

  Future<void> _initReader() async {
    try {
      final results = await Future.wait<Object?>([
        OwnReaderPreferences.loadFontSize(),
        OwnReaderPreferences.loadTheme(),
        OwnCoreService.instance.getProgress(widget.bookId),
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
        // 新章节先记录章节级进度；滚动位置由 _scheduleSaveOffset 继续更新。
        unawaited(
          OwnCoreService.instance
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
        OwnCoreService.instance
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
    final service = OwnCoreService.instance;
    final detail = await service.bookDetail(widget.bookId);
    final chapters = (detail['chapters'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .toList();
    final nextIndex = widget.index + 1;
    Map<String, dynamic>? nextChapter;
    for (final chapter in chapters) {
      if ((chapter['index'] as int?) == nextIndex) {
        nextChapter = chapter;
        break;
      }
    }
    if (nextChapter == null) return null;
    final nextTitle = nextChapter['title'] as String? ?? '第 ${nextIndex + 1} 章';
    final chapter = await service.chapter(widget.bookId, nextIndex);
    unawaited(
      service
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
      await OwnCoreService.instance.addBookmark(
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
            key: const ValueKey('own-tts-open'),
            tooltip: '听书',
            onPressed: _listenContent.isEmpty
                ? null
                : () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => OwnCoreListenPage(
                          title: widget.title,
                          content: _listenContent,
                          onLoadNext: _loadNextChapterForListen,
                        ),
                      ),
                    ),
            icon: const Icon(Icons.headphones),
          ),
          IconButton(
            key: const ValueKey('reader-settings'),
            tooltip: '阅读设置',
            onPressed: _showReaderSettings,
            icon: const Icon(Icons.text_fields),
          ),
          IconButton(
            key: const ValueKey('add-bookmark'),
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
              child: Text(
                '加载正文失败：${snapshot.error}',
                style: TextStyle(color: colors.foreground),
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
