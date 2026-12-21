import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../services/own_core_service.dart';
import '../services/own_reader_preferences.dart';
import 'own_core_listen_page.dart';

/// 小宝核心 · 书源管理：用户自行导入 JSON 书源（不内置任何书源）。
class OwnCoreSourcesPage extends StatefulWidget {
  const OwnCoreSourcesPage({super.key});

  @override
  State<OwnCoreSourcesPage> createState() => _OwnCoreSourcesPageState();
}

class _OwnCoreSourcesPageState extends State<OwnCoreSourcesPage> {
  bool _loading = true;
  bool _busy = false;
  String? _error;
  List<Map<String, dynamic>> _sources = const [];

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
      final sources = await OwnCoreService.instance.listSources();
      if (!mounted) return;
      setState(() {
        _sources = sources;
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

  Future<void> _importSourceFile() async {
    if (_busy) return;
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Legado 书源 JSON', extensions: ['json', 'txt']),
      ],
    );
    if (file == null) return;
    setState(() => _busy = true);
    try {
      final raw = utf8.decode(await file.readAsBytes());
      final imported = await OwnCoreService.instance.importSourcesJson(raw);
      _showMessage('已导入 ${imported.length} 个书源');
      await _reload();
    } catch (error) {
      _showMessage('导入书源失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteSource(Map<String, dynamic> source) async {
    final id = source['id'] as String? ?? '';
    final name = source['name'] as String? ?? '这个书源';
    if (id.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除书源'),
        content: Text('确定删除书源「$name」吗？'),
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
      await OwnCoreService.instance.deleteSource(id);
      _showMessage('已删除：$name');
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
        title: const Text('小宝核心 · 书源'),
        actions: [
          IconButton(
            tooltip: '导入书源 JSON',
            onPressed: _busy ? null : _importSourceFile,
            icon: const Icon(Icons.file_upload_outlined),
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
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(onPressed: _reload, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    if (_sources.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.public, size: 48),
              const SizedBox(height: 12),
              Text('还没有导入书源', style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              const Text(
                '点击右上角导入你自己的 Legado 风格 JSON 书源。\n'
                '小宝核心不内置任何书源，也不支持 JavaScript 规则；请只导入你有权使用的书源。',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: _busy ? null : _importSourceFile,
                icon: const Icon(Icons.file_upload_outlined),
                label: const Text('导入书源 JSON'),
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
        itemCount: _sources.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final source = _sources[index];
          final id = source['id'] as String? ?? '';
          final name = source['name'] as String? ?? '未命名书源';
          final url = source['url'] as String? ?? '';
          return ListTile(
            leading: const Icon(Icons.public),
            title: Text(name),
            subtitle: Text(url, maxLines: 2, overflow: TextOverflow.ellipsis),
            trailing: IconButton(
              tooltip: '删除',
              onPressed: () => _deleteSource(source),
              icon: const Icon(Icons.delete_outline),
            ),
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      OwnCoreSourceSearchPage(sourceId: id, sourceName: name),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// 通过自研书源引擎搜索。
class OwnCoreSourceSearchPage extends StatefulWidget {
  const OwnCoreSourceSearchPage({
    super.key,
    required this.sourceId,
    required this.sourceName,
  });

  final String sourceId;
  final String sourceName;

  @override
  State<OwnCoreSourceSearchPage> createState() =>
      _OwnCoreSourceSearchPageState();
}

class _OwnCoreSourceSearchPageState extends State<OwnCoreSourceSearchPage> {
  final TextEditingController _controller = TextEditingController();
  bool _searching = false;
  bool _searched = false;
  String? _error;
  List<Map<String, dynamic>> _results = const [];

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
      final results = await OwnCoreService.instance.searchSource(
        sourceId: widget.sourceId,
        key: key,
      );
      if (!mounted) return;
      setState(() {
        _results = results;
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
    return Scaffold(
      appBar: AppBar(title: Text('搜索 · ${widget.sourceName}')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: TextField(
              controller: _controller,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _search(),
              decoration: InputDecoration(
                hintText: '输入书名或作者名',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: IconButton(
                  tooltip: '搜索',
                  onPressed: _searching ? null : _search,
                  icon: const Icon(Icons.arrow_forward),
                ),
              ),
            ),
          ),
          Expanded(child: _buildResults(Theme.of(context))),
        ],
      ),
    );
  }

  Widget _buildResults(ThemeData theme) {
    if (_searching) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('搜索失败：$_error', textAlign: TextAlign.center),
        ),
      );
    }
    if (!_searched) {
      return Center(
        child: Text('输入关键词后点击搜索', style: theme.textTheme.bodyMedium),
      );
    }
    if (_results.isEmpty) {
      return const Center(child: Text('没有搜索到结果'));
    }
    return ListView.separated(
      itemCount: _results.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final item = _results[index];
        final name = item['name'] as String? ?? '未命名';
        final author = item['author'] as String? ?? '';
        final intro = item['intro'] as String? ?? '';
        final bookUrl = item['bookUrl'] as String? ?? '';
        return ListTile(
          title: Text(name),
          subtitle: Text(
            [if (author.isNotEmpty) author, if (intro.isNotEmpty) intro]
                .join('\n'),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: bookUrl.isEmpty ? null : const Icon(Icons.chevron_right),
          onTap: bookUrl.isEmpty
              ? null
              : () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => OwnCoreSourceBookPage(
                        sourceId: widget.sourceId,
                        sourceName: widget.sourceName,
                        bookUrl: bookUrl,
                        title: name,
                      ),
                    ),
                  );
                },
        );
      },
    );
  }
}

/// 书源详情 + 目录 + 继续阅读 / 书签。
class OwnCoreSourceBookPage extends StatefulWidget {
  const OwnCoreSourceBookPage({
    super.key,
    required this.sourceId,
    required this.sourceName,
    required this.bookUrl,
    required this.title,
  });

  final String sourceId;
  final String sourceName;
  final String bookUrl;
  final String title;

  @override
  State<OwnCoreSourceBookPage> createState() => _OwnCoreSourceBookPageState();
}

class _OwnCoreSourceBookPageState extends State<OwnCoreSourceBookPage> {
  bool _loading = true;
  String? _error;
  String _bookTitle = '';
  String _author = '';
  List<Map<String, dynamic>> _chapters = const [];
  Map<String, dynamic>? _progress;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final service = OwnCoreService.instance;
      final book = await service.sourceBook(
        sourceId: widget.sourceId,
        url: widget.bookUrl,
      );
      final tocUrl = book['tocUrl'] as String? ?? widget.bookUrl;
      final chapters = await service.sourceToc(
        sourceId: widget.sourceId,
        url: tocUrl,
      );
      if (!mounted) return;
      setState(() {
        _bookTitle = book['name'] as String? ?? widget.title;
        _author = book['author'] as String? ?? '';
        _chapters = chapters;
        _loading = false;
      });
      unawaited(_loadProgress());
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  Future<void> _loadProgress() async {
    try {
      final progress = await OwnCoreService.instance.getSourceProgress(
        widget.sourceId,
        widget.bookUrl,
      );
      if (!mounted) return;
      setState(() => _progress = progress);
    } catch (_) {
      // 进度读取失败不影响目录。
    }
  }

  Future<void> _openChapter(int index, String title, String url) async {
    if (url.isEmpty) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => OwnCoreSourceChapterPage(
          sourceId: widget.sourceId,
          bookUrl: widget.bookUrl,
          url: url,
          title: title,
          chapterIndex: index,
        ),
      ),
    );
    if (!mounted) return;
    unawaited(_loadProgress());
  }

  Future<void> _showBookmarks() async {
    List<Map<String, dynamic>> bookmarks;
    try {
      bookmarks = await OwnCoreService.instance.listSourceBookmarks(
        widget.sourceId,
        widget.bookUrl,
      );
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
                                      await OwnCoreService.instance
                                          .deleteSourceBookmark(
                                        widget.sourceId,
                                        bookmark['id'] as String? ?? '',
                                        bookUrl: widget.bookUrl,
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
                                  _openChapter(
                                    chapterIndex,
                                    title,
                                    bookmark['chapterUrl'] as String? ?? '',
                                  );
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
    final title = _bookTitle.isEmpty ? widget.title : _bookTitle;
    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        actions: [
          IconButton(
            key: const ValueKey('source-book-bookmarks'),
            tooltip: '书签',
            onPressed: _showBookmarks,
            icon: const Icon(Icons.bookmark_border),
          ),
        ],
      ),
      body: _buildBody(context, title),
    );
  }

  Widget _buildBody(BuildContext context, String title) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('加载书源详情失败：$_error', textAlign: TextAlign.center),
        ),
      );
    }
    final chapters = _chapters;
    final progress = _progress;
    Map<String, dynamic>? resumeChapter;
    if (progress != null) {
      final savedUrl = progress['chapterUrl'] as String? ?? '';
      for (final chapter in chapters) {
        if (chapter['url'] == savedUrl) {
          resumeChapter = chapter;
          break;
        }
      }
      if (resumeChapter == null) {
        final savedIndex = progress['chapterIndex'] as int?;
        if (savedIndex != null && savedIndex >= 0 && savedIndex < chapters.length) {
          resumeChapter = chapters[savedIndex];
        }
      }
    }
    return ListView(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
          child: Text(
            [
              if (_author.isNotEmpty) _author,
              '共 ${chapters.length} 章 · 书源：${widget.sourceName}',
            ].join(' · '),
          ),
        ),
        if (resumeChapter != null) ...[
          ListTile(
            key: const ValueKey('source-continue-reading'),
            leading: const Icon(Icons.play_circle_outline),
            title: Text(
              '继续阅读 · ${resumeChapter['title'] as String? ?? '第 ${((resumeChapter['index'] as int?) ?? 0) + 1} 章'}',
            ),
            subtitle: const Text('已保存的书源阅读进度'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _openChapter(
              resumeChapter!['index'] as int? ?? 0,
              resumeChapter['title'] as String? ?? title,
              resumeChapter['url'] as String? ?? '',
            ),
          ),
          const Divider(height: 1),
        ],
        for (var i = 0; i < chapters.length; i++) ...[
          Builder(
            builder: (context) {
              final chapter = chapters[i];
              final chapterTitle = chapter['title'] as String? ?? '第 ${i + 1} 章';
              final chapterUrl = chapter['url'] as String? ?? '';
              return ListTile(
                title: Text(chapterTitle),
                trailing: const Icon(Icons.chevron_right),
                onTap: chapterUrl.isEmpty
                    ? null
                    : () => _openChapter(
                          chapter['index'] as int? ?? i,
                          chapterTitle,
                          chapterUrl,
                        ),
              );
            },
          ),
          if (i != chapters.length - 1) const Divider(height: 1),
        ],
        if (chapters.isEmpty)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: Text('这本书没有可读章节')),
          ),
      ],
    );
  }
}

/// 书源正文阅读页（自研核心抓取并清洗，支持进度/书签/排版设置）。
class OwnCoreSourceChapterPage extends StatefulWidget {
  const OwnCoreSourceChapterPage({
    super.key,
    required this.sourceId,
    required this.bookUrl,
    required this.url,
    required this.title,
    required this.chapterIndex,
  });

  final String sourceId;
  final String bookUrl;
  final String url;
  final String title;
  final int chapterIndex;

  @override
  State<OwnCoreSourceChapterPage> createState() =>
      _OwnCoreSourceChapterPageState();
}

class _OwnCoreSourceChapterPageState extends State<OwnCoreSourceChapterPage> {
  late Future<String> _content;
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
    _content = OwnCoreService.instance.sourceContent(
      sourceId: widget.sourceId,
      url: widget.url,
    );
    _initReader();
  }

  Future<void> _initReader() async {
    try {
      final results = await Future.wait<Object?>([
        OwnReaderPreferences.loadFontSize(),
        OwnReaderPreferences.loadTheme(),
        OwnCoreService.instance.getSourceProgress(
          widget.sourceId,
          widget.bookUrl,
        ),
      ]);
      if (!mounted) return;
      _fontSize = results[0] as double;
      _theme = results[1] as OwnReaderTheme;
      final progress = results[2] as Map<String, dynamic>?;
      final sameChapter = progress != null && progress['chapterUrl'] == widget.url;
      _pendingOffset = sameChapter
          ? ((progress['offset'] as num?)?.toDouble() ?? 0)
          : 0;
      setState(() {});
      if (!sameChapter) {
        unawaited(
          OwnCoreService.instance
              .saveSourceProgress(
                widget.sourceId,
                bookUrl: widget.bookUrl,
                chapterUrl: widget.url,
                chapterIndex: widget.chapterIndex,
                chapterTitle: widget.title,
              )
              .catchError((Object _) {}),
        );
      }
    } catch (_) {
      _pendingOffset = 0;
      _restoring = false;
    }
    try {
      final content = await _content;
      if (mounted) {
        setState(() => _listenContent = content);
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
            .saveSourceProgress(
              widget.sourceId,
              bookUrl: widget.bookUrl,
              chapterUrl: widget.url,
              chapterIndex: widget.chapterIndex,
              chapterTitle: widget.title,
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
    final book = await service.sourceBook(
      sourceId: widget.sourceId,
      url: widget.bookUrl,
    );
    final tocUrl = book['tocUrl'] as String? ?? widget.bookUrl;
    final chapters = await service.sourceToc(
      sourceId: widget.sourceId,
      url: tocUrl,
    );
    var position =
        chapters.indexWhere((chapter) => chapter['url'] == widget.url);
    if (position < 0) {
      position = chapters.indexWhere(
        (chapter) => (chapter['index'] as int?) == widget.chapterIndex,
      );
    }
    if (position < 0 || position + 1 >= chapters.length) return null;
    final nextChapter = chapters[position + 1];
    final nextUrl = nextChapter['url'] as String? ?? '';
    if (nextUrl.isEmpty) return null;
    final nextIndex = nextChapter['index'] as int? ?? position + 1;
    final nextTitle = nextChapter['title'] as String? ?? '第 ${nextIndex + 1} 章';
    final content = await service.sourceContent(
      sourceId: widget.sourceId,
      url: nextUrl,
    );
    unawaited(
      service
          .saveSourceProgress(
            widget.sourceId,
            bookUrl: widget.bookUrl,
            chapterUrl: nextUrl,
            chapterIndex: nextIndex,
            chapterTitle: nextTitle,
          )
          .catchError((Object _) {}),
    );
    return OwnTtsChapter(title: nextTitle, content: content);
  }

  Future<void> _addBookmark() async {
    try {
      await OwnCoreService.instance.addSourceBookmark(
        widget.sourceId,
        bookUrl: widget.bookUrl,
        chapterUrl: widget.url,
        chapterIndex: widget.chapterIndex,
        chapterTitle: widget.title,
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
            key: const ValueKey('source-tts-open'),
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
            key: const ValueKey('source-reader-settings'),
            tooltip: '阅读设置',
            onPressed: _showReaderSettings,
            icon: const Icon(Icons.text_fields),
          ),
          IconButton(
            key: const ValueKey('source-add-bookmark'),
            tooltip: '添加书签',
            onPressed: _addBookmark,
            icon: const Icon(Icons.bookmark_add_outlined),
          ),
        ],
      ),
      body: FutureBuilder<String>(
        future: _content,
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
          final content = snapshot.data ?? '';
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
                    widget.title,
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
