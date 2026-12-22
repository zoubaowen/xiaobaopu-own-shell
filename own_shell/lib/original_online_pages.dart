import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'original_core_client.dart';
import 'original_online_utils.dart';
import 'own_reader_preferences.dart';
import 'own_tts_page.dart';

/// 自研壳里的「原作者在线书城」：在线内容由原作者 fqapi_core 提供，界面为自研壳自己的 Flutter 页面。

class OriginalOnlineHomePage extends StatefulWidget {
  const OriginalOnlineHomePage({super.key});

  @override
  State<OriginalOnlineHomePage> createState() => _OriginalOnlineHomePageState();
}

class _OriginalOnlineHomePageState extends State<OriginalOnlineHomePage> {
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _books = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final payload = await OriginalCoreClient.instance.homepage();
      final books = extractOriginalBooks(payload, limit: 60);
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('原作者在线书城'),
        actions: [
          IconButton(
            tooltip: '搜索原在线书库',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const OriginalOnlineSearchPage(),
              ),
            ),
            icon: const Icon(Icons.search),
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
                    const Icon(Icons.cloud_off_outlined, size: 44),
                    const SizedBox(height: 12),
                    Text('原作者在线核心暂不可用', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 8),
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    FilledButton(onPressed: _load, child: const Text('重试')),
                  ],
                ),
              ),
            )
          : _books.isEmpty
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.auto_stories_outlined, size: 44),
                  const SizedBox(height: 12),
                  const Text('原作者在线推荐暂时没有返回书目'),
                  const SizedBox(height: 12),
                  FilledButton(onPressed: _load, child: const Text('刷新')),
                ],
              ),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(vertical: 8),
                itemCount: _books.length + 1,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                      child: Text(
                        '在线推荐 · 来自原作者核心（fqapi_core）',
                        style: theme.textTheme.titleSmall,
                      ),
                    );
                  }
                  final book = _books[index - 1];
                  return _OriginalBookTile(book: book);
                },
              ),
            ),
    );
  }
}

class _OriginalBookTile extends StatelessWidget {
  const _OriginalBookTile({required this.book});

  final Map<String, dynamic> book;

  @override
  Widget build(BuildContext context) {
    final id = '${book['book_id']}';
    final title = '${book['book_name'] ?? '未命名'}';
    final author = originalBookAuthor(book);
    final abstract = originalBookAbstract(book);
    final category = originalBookCategory(book);
    final cover = originalBookCover(book);
    final subtitle = [
      if (author.isNotEmpty) author,
      if (category.isNotEmpty) category,
      if (abstract.isNotEmpty) abstract,
    ].join('\n');
    return ListTile(
      leading: _OriginalCover(url: cover, width: 48, height: 64),
      title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: subtitle.isEmpty
          ? null
          : Text(subtitle, maxLines: 3, overflow: TextOverflow.ellipsis),
      trailing: const Icon(Icons.chevron_right),
      onTap: id.isEmpty
          ? null
          : () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => OriginalOnlineDetailPage(
                    bookId: id,
                    initialTitle: title,
                    initialCover: cover,
                  ),
                ),
              ),
    );
  }
}

class _OriginalCover extends StatelessWidget {
  const _OriginalCover({
    required this.url,
    this.width = 48,
    this.height = 64,
  });

  final String url;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final placeholder = Container(
      width: width,
      height: height,
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: const Icon(Icons.menu_book_outlined),
    );
    if (url.isEmpty) return placeholder;
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: Image.network(
        url,
        width: width,
        height: height,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => placeholder,
      ),
    );
  }
}

class OriginalOnlineSearchPage extends StatefulWidget {
  const OriginalOnlineSearchPage({super.key});

  @override
  State<OriginalOnlineSearchPage> createState() => _OriginalOnlineSearchPageState();
}

class _OriginalOnlineSearchPageState extends State<OriginalOnlineSearchPage> {
  final TextEditingController _controller = TextEditingController();
  bool _searching = false;
  bool _searched = false;
  String? _error;
  List<Map<String, dynamic>> _books = const [];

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
      final payload = await OriginalCoreClient.instance.search(key);
      final books = extractOriginalSearchBooks(payload);
      if (!mounted) return;
      setState(() {
        _books = books;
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
      appBar: AppBar(title: const Text('原作者在线 · 搜索')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: TextField(
              controller: _controller,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _search(),
              decoration: InputDecoration(
                hintText: '搜索原在线书库（书名/作者）',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: IconButton(
                  tooltip: '搜索',
                  onPressed: _searching ? null : _search,
                  icon: const Icon(Icons.arrow_forward),
                ),
              ),
            ),
          ),
          Expanded(
            child: _searching
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text('原作者在线搜索失败：$_error', textAlign: TextAlign.center),
                    ),
                  )
                : !_searched
                ? Center(
                    child: Text(
                      '输入书名或作者，调用原作者核心在线搜索',
                      style: theme.textTheme.bodyMedium,
                    ),
                  )
                : _books.isEmpty
                ? const Center(child: Text('没有找到相关书籍'))
                : ListView.separated(
                    itemCount: _books.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) =>
                        _OriginalBookTile(book: _books[index]),
                  ),
          ),
        ],
      ),
    );
  }
}

class OriginalOnlineDetailPage extends StatefulWidget {
  const OriginalOnlineDetailPage({
    super.key,
    required this.bookId,
    required this.initialTitle,
    this.initialCover = '',
  });

  final String bookId;
  final String initialTitle;
  final String initialCover;

  @override
  State<OriginalOnlineDetailPage> createState() => _OriginalOnlineDetailPageState();
}

class _OriginalOnlineDetailPageState extends State<OriginalOnlineDetailPage> {
  bool _loading = true;
  String? _error;
  Map<String, String> _info = const {};
  List<Map<String, String>> _chapters = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final client = OriginalCoreClient.instance;
      final results = await Future.wait<Map<String, dynamic>>([
        client.bookDetail(widget.bookId),
        client.directory(widget.bookId),
      ]);
      if (!mounted) return;
      setState(() {
        _info = extractOriginalBookInfo(results[0]);
        _chapters = extractOriginalDirectory(results[1]);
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final name = (_info['name'] ?? '').isNotEmpty ? _info['name']! : widget.initialTitle;
    final cover = (_info['cover'] ?? '').isNotEmpty ? _info['cover']! : widget.initialCover;
    return Scaffold(
      appBar: AppBar(title: Text(name)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.cloud_off_outlined, size: 44),
                    const SizedBox(height: 12),
                    Text('加载原作者在线详情失败：$_error', textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton(onPressed: _load, child: const Text('重试')),
                  ],
                ),
              ),
            )
          : ListView.separated(
              itemCount: _chapters.length + 1,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, index) {
                if (index == 0) return _buildHeader(context, theme, name, cover);
                final chapter = _chapters[index - 1];
                final title = chapter['title'] ?? '第 $index 章';
                return ListTile(
                  title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => OriginalOnlineReaderPage(
                        bookTitle: name,
                        chapterId: chapter['id'] ?? '',
                        chapterTitle: title,
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }

  Widget _buildHeader(BuildContext context, ThemeData theme, String name, String cover) {
    final author = _info['author'] ?? '';
    final category = _info['category'] ?? '';
    final abstract = _info['abstract'] ?? '';
    final chapterCount = _info['chapterCount'] ?? '';
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _OriginalCover(url: cover, width: 84, height: 112),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, style: theme.textTheme.titleLarge),
                    const SizedBox(height: 6),
                    if (author.isNotEmpty) Text('作者：$author'),
                    if (category.isNotEmpty) Text('分类：$category'),
                    if (chapterCount.isNotEmpty) Text('章节数：$chapterCount'),
                    const SizedBox(height: 6),
                    Text(
                      '在线内容来源：原作者核心 fqapi_core',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (abstract.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(abstract, style: theme.textTheme.bodyMedium),
          ],
          const SizedBox(height: 16),
          Text('目录（${_chapters.length} 章）', style: theme.textTheme.titleMedium),
        ],
      ),
    );
  }
}

class OriginalOnlineReaderPage extends StatefulWidget {
  const OriginalOnlineReaderPage({
    super.key,
    required this.bookTitle,
    required this.chapterId,
    required this.chapterTitle,
  });

  final String bookTitle;
  final String chapterId;
  final String chapterTitle;

  @override
  State<OriginalOnlineReaderPage> createState() => _OriginalOnlineReaderPageState();
}

class _OriginalOnlineReaderPageState extends State<OriginalOnlineReaderPage> {
  bool _loading = true;
  String? _error;
  String _text = '';
  double _fontSize = OwnReaderPreferences.defaultFontSize;
  OwnReaderTheme _theme = OwnReaderTheme.light;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    unawaited(_loadPrefs());
  }

  Future<void> _loadPrefs() async {
    try {
      final fontSize = await OwnReaderPreferences.loadFontSize();
      final theme = await OwnReaderPreferences.loadTheme();
      if (!mounted) return;
      setState(() {
        _fontSize = fontSize;
        _theme = theme;
      });
    } catch (_) {}
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final text = await OriginalCoreClient.instance.novelChapterText(widget.chapterId);
      if (!mounted) return;
      setState(() {
        _text = text;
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

  Future<void> _showSettings() async {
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
                    Text('阅读设置', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        const Text('字号'),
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
                    const SizedBox(height: 8),
                    const Text('主题'),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 10,
                      children: OwnReaderTheme.values.map((theme) {
                        return ChoiceChip(
                          label: Text(OwnReaderPreferences.labelOf(theme)),
                          selected: _theme == theme,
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

  @override
  Widget build(BuildContext context) {
    final colors = _readerColors();
    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        title: Text(widget.chapterTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: '听书（自研 TTS 朗读原在线正文）',
            onPressed: _text.isEmpty
                ? null
                : () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => OwnTtsPage(
                          title: '${widget.bookTitle} · ${widget.chapterTitle}',
                          content: _text,
                        ),
                      ),
                    ),
            icon: const Icon(Icons.headphones),
          ),
          IconButton(
            tooltip: '阅读设置',
            onPressed: _showSettings,
            icon: const Icon(Icons.text_fields),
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
                    Text(
                      '加载原作者在线正文失败：$_error',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: colors.foreground),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(onPressed: _load, child: const Text('重试')),
                  ],
                ),
              ),
            )
          : SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.chapterTitle,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(color: colors.foreground),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    '${widget.bookTitle} · 原作者在线正文',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colors.foreground),
                  ),
                  const SizedBox(height: 16),
                  SelectableText(
                    _text,
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                          height: 1.8,
                          fontSize: _fontSize,
                          color: colors.foreground,
                        ),
                  ),
                ],
              ),
            ),
    );
  }
}
