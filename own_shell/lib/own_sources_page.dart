import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'own_core_client.dart';
import 'own_reader_preferences.dart';
import 'own_search_history.dart';
import 'own_shell_utils.dart';
import 'own_tts_page.dart';

/// 自研独立壳 · 书源管理：导入用户自己的 JSON 书源（不内置任何书源）。
class OwnSourcesPage extends StatefulWidget {
  const OwnSourcesPage({super.key});

  @override
  State<OwnSourcesPage> createState() => _OwnSourcesPageState();
}

class _OwnSourcesPageState extends State<OwnSourcesPage> {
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
      final sources = await OwnCoreClient.instance.listSources();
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
      final imported = await OwnCoreClient.instance.importSourcesJson(raw);
      _showMessage('已导入 ${imported.length} 个书源');
      await _reload();
    } catch (error) {
      _showMessage('导入书源失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importFromClipboard() async {
    if (_busy) return;
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      _showMessage('剪贴板里没有文本');
      return;
    }
    setState(() => _busy = true);
    try {
      final imported = await OwnCoreClient.instance.importSourcesJson(text);
      _showMessage('已从剪贴板导入 ${imported.length} 个书源');
      await _reload();
    } catch (error) {
      _showMessage('剪贴板书源导入失败：$error');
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
      await OwnCoreClient.instance.deleteSource(id);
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
        title: const Text('小宝噗 · 书源'),
        actions: [
          IconButton(
            tooltip: '聚合搜索全部书源',
            onPressed: _sources.isEmpty
                ? null
                : () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => OwnAggregateSearchPage(
                          sources: _sources,
                        ),
                      ),
                    ),
            icon: const Icon(Icons.search),
          ),
          IconButton(
            tooltip: '从剪贴板粘贴书源 JSON',
            onPressed: _busy ? null : _importFromClipboard,
            icon: const Icon(Icons.content_paste),
          ),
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
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.error_outline, size: 44),
                    const SizedBox(height: 12),
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    FilledButton(onPressed: _reload, child: const Text('重试')),
                  ],
                ),
              ),
            )
          : _sources.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.public, size: 56),
                    const SizedBox(height: 12),
                    Text('还没有导入书源', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 8),
                    const Text(
                      '导入你自己的 Legado 风格 JSON 书源。\n'
                      '自研核心不内置书源，也不支持 JavaScript 规则；请只导入你有权使用的书源。',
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
            )
          : RefreshIndicator(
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
                    subtitle: Text(
                      url,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: IconButton(
                      tooltip: '删除',
                      onPressed: () => _deleteSource(source),
                      icon: const Icon(Icons.delete_outline),
                    ),
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => OwnSourceSearchPage(
                            sourceId: id,
                            sourceName: name,
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
    );
  }
}

class OwnSourceSearchPage extends StatefulWidget {
  const OwnSourceSearchPage({
    super.key,
    required this.sourceId,
    required this.sourceName,
  });

  final String sourceId;
  final String sourceName;

  @override
  State<OwnSourceSearchPage> createState() => _OwnSourceSearchPageState();
}

class _OwnSourceSearchPageState extends State<OwnSourceSearchPage> {
  final TextEditingController _controller = TextEditingController();
  bool _searching = false;
  bool _searched = false;
  String? _error;
  List<Map<String, dynamic>> _results = const [];
  List<String> _history = const [];

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  Future<void> _loadHistory() async {
    final history = await OwnSearchHistory.load();
    if (mounted) setState(() => _history = history);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final key = _controller.text.trim();
    if (key.isEmpty || _searching) return;
    unawaited(
      OwnSearchHistory.add(key).then((history) {
        if (mounted) setState(() => _history = history);
      }),
    );
    setState(() {
      _searching = true;
      _searched = true;
      _error = null;
    });
    try {
      final results = await OwnCoreClient.instance.searchSource(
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
    final theme = Theme.of(context);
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
          if (_history.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final item in _history.take(8))
                    InputChip(
                      label: Text(item, overflow: TextOverflow.ellipsis),
                      onPressed: () {
                        _controller.text = item;
                        _search();
                      },
                      onDeleted: () async {
                        final next = await OwnSearchHistory.remove(item);
                        if (mounted) setState(() => _history = next);
                      },
                    ),
                  ActionChip(
                    avatar: const Icon(Icons.clear_all, size: 16),
                    label: const Text('清空历史'),
                    onPressed: () async {
                      await OwnSearchHistory.clear();
                      if (mounted) setState(() => _history = const []);
                    },
                  ),
                ],
              ),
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
                ? const Center(child: Text('没有搜索到结果'))
                : ListView.separated(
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
                          [
                            if (author.isNotEmpty) author,
                            if (intro.isNotEmpty) intro,
                          ].join('\n'),
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: bookUrl.isEmpty
                            ? null
                            : const Icon(Icons.chevron_right),
                        onTap: bookUrl.isEmpty
                            ? null
                            : () {
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => OwnSourceBookPage(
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
                  ),
          ),
        ],
      ),
    );
  }
}

class OwnSourceBookPage extends StatefulWidget {
  const OwnSourceBookPage({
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
  State<OwnSourceBookPage> createState() => _OwnSourceBookPageState();
}

class _OwnSourceBookPageState extends State<OwnSourceBookPage> {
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
      final client = OwnCoreClient.instance;
      final book = await client.sourceBook(
        sourceId: widget.sourceId,
        url: widget.bookUrl,
      );
      final tocUrl = book['tocUrl'] as String? ?? widget.bookUrl;
      final chapters = await client.sourceToc(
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
      final progress = await OwnCoreClient.instance.getSourceProgress(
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
        builder: (_) => OwnSourceChapterPage(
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
      bookmarks = await OwnCoreClient.instance.listSourceBookmarks(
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
                                      await OwnCoreClient.instance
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
            key: const ValueKey('own-shell-source-bookmarks'),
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
    if (_loading) return const Center(child: CircularProgressIndicator());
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
        if (savedIndex != null &&
            savedIndex >= 0 &&
            savedIndex < chapters.length) {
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
            key: const ValueKey('own-shell-source-continue-reading'),
            leading: const Icon(Icons.play_circle_outline),
            title: Text('继续阅读 · ${chapterLabel(resumeChapter, (resumeChapter['index'] as int?) ?? 0)}'),
            subtitle: const Text('已保存的书源阅读进度'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _openChapter(
              resumeChapter!['index'] as int? ?? 0,
              chapterLabel(resumeChapter, (resumeChapter['index'] as int?) ?? 0),
              resumeChapter['url'] as String? ?? '',
            ),
          ),
          const Divider(height: 1),
        ],
        for (var i = 0; i < chapters.length; i++) ...[
          Builder(
            builder: (context) {
              final chapter = chapters[i];
              final chapterTitle = chapterLabel(chapter, i);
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

class OwnSourceChapterPage extends StatefulWidget {
  const OwnSourceChapterPage({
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
  State<OwnSourceChapterPage> createState() => _OwnSourceChapterPageState();
}

class _OwnSourceChapterPageState extends State<OwnSourceChapterPage> {
  late final Future<String> _content;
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
    _content = OwnCoreClient.instance.sourceContent(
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
        OwnCoreClient.instance.getSourceProgress(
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
          OwnCoreClient.instance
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
        OwnCoreClient.instance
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
    final client = OwnCoreClient.instance;
    final book = await client.sourceBook(
      sourceId: widget.sourceId,
      url: widget.bookUrl,
    );
    final tocUrl = book['tocUrl'] as String? ?? widget.bookUrl;
    final chapters = await client.sourceToc(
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
    final nextTitle = chapterLabel(nextChapter, nextIndex);
    final content = await client.sourceContent(
      sourceId: widget.sourceId,
      url: nextUrl,
    );
    unawaited(
      client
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
      await OwnCoreClient.instance.addSourceBookmark(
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
            key: const ValueKey('own-shell-source-tts-open'),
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
            key: const ValueKey('own-shell-source-reader-settings'),
            tooltip: '阅读设置',
            onPressed: _showReaderSettings,
            icon: const Icon(Icons.text_fields),
          ),
          IconButton(
            key: const ValueKey('own-shell-source-add-bookmark'),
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
                    snapshot.data ?? '',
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

/// 自研独立壳 · 聚合搜索：一次输入同时在全部已导入书源中搜索，按来源展示结果。
class OwnAggregateSearchPage extends StatefulWidget {
  const OwnAggregateSearchPage({super.key, required this.sources});

  final List<Map<String, dynamic>> sources;

  @override
  State<OwnAggregateSearchPage> createState() => _OwnAggregateSearchPageState();
}

class _OwnAggregateSearchPageState extends State<OwnAggregateSearchPage> {
  final TextEditingController _controller = TextEditingController();
  bool _searching = false;
  bool _searched = false;
  bool _cancelled = false;
  int _searchSeq = 0;
  String? _error;
  int _failedSources = 0;
  List<Map<String, dynamic>> _results = const [];
  List<String> _history = const [];

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  Future<void> _loadHistory() async {
    final history = await OwnSearchHistory.load();
    if (mounted) setState(() => _history = history);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final key = _controller.text.trim();
    if (key.isEmpty || _searching) return;
    unawaited(
      OwnSearchHistory.add(key).then((history) {
        if (mounted) setState(() => _history = history);
      }),
    );
    final seq = ++_searchSeq;
    setState(() {
      _searching = true;
      _searched = true;
      _cancelled = false;
      _error = null;
      _failedSources = 0;
    });
    var failed = 0;
    final perSource = await Future.wait(
      widget.sources.map((source) async {
        final sourceId = source['id'] as String? ?? '';
        if (sourceId.isEmpty) return const <Map<String, dynamic>>[];
        try {
          return await OwnCoreClient.instance.searchSource(
            sourceId: sourceId,
            key: key,
          );
        } catch (_) {
          failed++;
          return const <Map<String, dynamic>>[];
        }
      }),
    );
    if (!mounted || seq != _searchSeq) return;
    setState(() {
      _results = mergeAggregateSearchResults(widget.sources, perSource);
      _failedSources = failed;
      _searching = false;
      if (failed == widget.sources.length && widget.sources.isNotEmpty) {
        _error = '全部书源搜索失败，请检查书源规则、网络或书源地址';
      }
    });
  }

  void _cancelSearch() {
    if (!_searching) return;
    _searchSeq++;
    setState(() {
      _searching = false;
      _cancelled = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text('聚合搜索 · ${widget.sources.length} 个书源'),
        actions: [
          if (_searching)
            IconButton(
              tooltip: '取消搜索',
              onPressed: _cancelSearch,
              icon: const Icon(Icons.close),
            ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: TextField(
              controller: _controller,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _search(),
              decoration: InputDecoration(
                hintText: '输入书名或作者名，同时搜索全部书源',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: IconButton(
                  tooltip: '搜索',
                  onPressed: _searching ? null : _search,
                  icon: const Icon(Icons.arrow_forward),
                ),
              ),
            ),
          ),
          if (_history.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final item in _history.take(8))
                    InputChip(
                      label: Text(item, overflow: TextOverflow.ellipsis),
                      onPressed: () {
                        _controller.text = item;
                        _search();
                      },
                      onDeleted: () async {
                        final next = await OwnSearchHistory.remove(item);
                        if (mounted) setState(() => _history = next);
                      },
                    ),
                  ActionChip(
                    avatar: const Icon(Icons.clear_all, size: 16),
                    label: const Text('清空历史'),
                    onPressed: () async {
                      await OwnSearchHistory.clear();
                      if (mounted) setState(() => _history = const []);
                    },
                  ),
                ],
              ),
            ),
          if (_failedSources > 0 && !_searching)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                '有 $_failedSources 个书源搜索失败，其余书源结果如下',
                style: theme.textTheme.bodySmall,
              ),
            ),
          Expanded(
            child: _searching
                ? const Center(child: CircularProgressIndicator())
                : _cancelled
                ? const Center(child: Text('搜索已取消'))
                : _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(_error!, textAlign: TextAlign.center),
                    ),
                  )
                : !_searched
                ? Center(
                    child: Text('输入关键词后点击搜索', style: theme.textTheme.bodyMedium),
                  )
                : _results.isEmpty
                ? const Center(child: Text('所有书源都没有搜索到结果'))
                : ListView.separated(
                    itemCount: _results.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final item = _results[index];
                      final sourceId = item['sourceId'] as String? ?? '';
                      final sourceName = item['sourceName'] as String? ?? '书源';
                      final name = item['name'] as String? ?? '未命名';
                      final author = item['author'] as String? ?? '';
                      final intro = item['intro'] as String? ?? '';
                      final bookUrl = item['bookUrl'] as String? ?? '';
                      final subtitleParts = [
                        if (author.isNotEmpty) author,
                        if (intro.isNotEmpty) intro,
                      ];
                      return ListTile(
                        leading: const Icon(Icons.book_outlined),
                        title: Text(name),
                        subtitle: Text(
                          [
                            if (subtitleParts.isNotEmpty) subtitleParts.join('\n'),
                            '书源：$sourceName',
                          ].join('\n'),
                          maxLines: 4,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: bookUrl.isEmpty
                            ? null
                            : const Icon(Icons.chevron_right),
                        onTap: bookUrl.isEmpty
                            ? null
                            : () {
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => OwnSourceBookPage(
                                      sourceId: sourceId,
                                      sourceName: sourceName,
                                      bookUrl: bookUrl,
                                      title: name,
                                    ),
                                  ),
                                );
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
