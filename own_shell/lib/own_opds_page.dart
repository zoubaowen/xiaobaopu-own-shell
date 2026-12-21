import 'package:material_ui/material_ui.dart';

import 'own_core_client.dart';
import 'own_shell_utils.dart';

/// 自研独立壳 · OPDS 在线书库（公共领域/自建目录，不抓取商业平台未授权内容）。
class OwnOpdsPage extends StatefulWidget {
  const OwnOpdsPage({super.key});

  @override
  State<OwnOpdsPage> createState() => _OwnOpdsPageState();
}

class _OwnOpdsPageState extends State<OwnOpdsPage> {
  bool _loading = true;
  bool _busy = false;
  String? _error;
  List<Map<String, dynamic>> _catalogs = const [];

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
      final catalogs = await OwnCoreClient.instance.listCatalogs();
      if (!mounted) return;
      setState(() {
        _catalogs = catalogs;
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

  Future<void> _addCatalog() async {
    if (_busy) return;
    final titleController = TextEditingController();
    final urlController = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('添加 OPDS 书库'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: titleController,
              decoration: const InputDecoration(labelText: '名称'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: urlController,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'OPDS 地址（http/https）',
                hintText: 'https://example.com/opds',
              ),
            ),
            const SizedBox(height: 10),
            const Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '仅支持标准 OPDS/Atom 目录，不支持需要登录或 DRM 的书库。',
                style: TextStyle(fontSize: 12),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('添加'),
          ),
        ],
      ),
    );
    final title = titleController.text.trim();
    final url = urlController.text.trim();
    titleController.dispose();
    urlController.dispose();
    if (confirmed != true || !mounted) return;
    if (title.isEmpty || url.isEmpty) {
      _showMessage('名称和 OPDS 地址都不能为空');
      return;
    }
    setState(() => _busy = true);
    try {
      await OwnCoreClient.instance.addCatalog(title: title, url: url);
      _showMessage('已添加书库：$title');
      await _reload();
    } catch (error) {
      _showMessage('添加书库失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteCatalog(Map<String, dynamic> catalog) async {
    final id = catalog['id'] as String? ?? '';
    final title = catalog['title'] as String? ?? '这个书库';
    if (id.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除书库'),
        content: Text('确定删除书库「$title」吗？'),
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
      await OwnCoreClient.instance.deleteCatalog(id);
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
        title: const Text('小宝噗 · 在线书库'),
        actions: [
          IconButton(
            tooltip: '添加 OPDS 书库',
            onPressed: _busy ? null : _addCatalog,
            icon: const Icon(Icons.add),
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
          : ListView.separated(
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: _catalogs.length + 1,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, index) {
                if (index == _catalogs.length) {
                  return Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      '在线书库只提供公共领域或你自己搭建的 OPDS 目录（内置：古腾堡计划）。'
                      '番茄等商业平台内容仍由原小宝噗主 App 的原作者核心提供，自研独立壳不会抓取未授权内容。',
                      style: theme.textTheme.bodySmall,
                    ),
                  );
                }
                final catalog = _catalogs[index];
                final id = catalog['id'] as String? ?? '';
                final title = catalog['title'] as String? ?? '未命名书库';
                final url = catalog['url'] as String? ?? '';
                final builtin = catalog['builtin'] == true;
                return ListTile(
                  leading: Icon(builtin ? Icons.menu_book_outlined : Icons.public),
                  title: Text(title),
                  subtitle: Text(
                    builtin ? '$url · 内置' : url,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: builtin
                      ? const Icon(Icons.chevron_right)
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: '删除书库',
                              onPressed: () => _deleteCatalog(catalog),
                              icon: const Icon(Icons.delete_outline),
                            ),
                            const Icon(Icons.chevron_right),
                          ],
                        ),
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => OwnOpdsFeedPage(
                          catalogId: id,
                          catalogTitle: title,
                        ),
                      ),
                    );
                  },
                );
              },
            ),
    );
  }
}

class OwnOpdsFeedPage extends StatefulWidget {
  const OwnOpdsFeedPage({
    super.key,
    required this.catalogId,
    required this.catalogTitle,
    this.url,
  });

  final String catalogId;
  final String catalogTitle;
  final String? url;

  @override
  State<OwnOpdsFeedPage> createState() => _OwnOpdsFeedPageState();
}

class _OwnOpdsFeedPageState extends State<OwnOpdsFeedPage> {
  bool _loading = true;
  String? _error;
  String _feedTitle = '';
  String? _downloadingUrl;
  String? _nextUrl;
  bool _loadingMore = false;
  List<Map<String, dynamic>> _entries = const [];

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
      final feed = await OwnCoreClient.instance.opdsFeed(
        widget.catalogId,
        url: widget.url,
      );
      if (!mounted) return;
      setState(() {
        _feedTitle = feed['title'] as String? ?? '';
        _entries = asMapList(feed['entries']);
        _nextUrl = feed['nextUrl'] as String?;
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

  Future<void> _loadNextPage() async {
    final nextUrl = _nextUrl;
    if (nextUrl == null || _loadingMore) return;
    setState(() => _loadingMore = true);
    try {
      final feed = await OwnCoreClient.instance.opdsFeed(
        widget.catalogId,
        url: nextUrl,
      );
      if (!mounted) return;
      final more = asMapList(feed['entries']);
      setState(() {
        _entries = mergeOpdsEntries(_entries, more);
        _nextUrl = feed['nextUrl'] as String?;
        _loadingMore = false;
        if (_feedTitle.isEmpty) {
          _feedTitle = feed['title'] as String? ?? '';
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
      _showMessage('加载下一页失败：$error');
    }
  }

  Future<void> _download(Map<String, dynamic> entry) async {
    if (_downloadingUrl != null) return;
    final acquisitionUrl = entry['acquisitionUrl'] as String? ?? '';
    if (acquisitionUrl.isEmpty) return;
    final title = entry['title'] as String? ?? '';
    final author = entry['author'] as String? ?? '';
    setState(() => _downloadingUrl = acquisitionUrl);
    try {
      final book = await OwnCoreClient.instance.importOpdsBook(
        catalogId: widget.catalogId,
        acquisitionUrl: acquisitionUrl,
        title: title,
        author: author,
      );
      _showMessage('已加入本地书架：${book['title'] ?? title}');
    } catch (error) {
      _showMessage('下载失败：$error');
    } finally {
      if (mounted) setState(() => _downloadingUrl = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = _feedTitle.isEmpty ? widget.catalogTitle : _feedTitle;
    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        actions: [
          IconButton(
            tooltip: '刷新目录',
            onPressed: _downloadingUrl != null ? null : _load,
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
                    Text('加载目录失败：$_error', textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    FilledButton(onPressed: _load, child: const Text('重试')),
                  ],
                ),
              ),
            )
          : _entries.isEmpty
          ? const Center(child: Text('这个目录没有条目'))
          : ListView.separated(
              itemCount: _entries.length + (_nextUrl != null ? 1 : 0),
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, index) {
                if (index >= _entries.length) {
                  return Padding(
                    padding: const EdgeInsets.all(16),
                    child: Center(
                      child: _loadingMore
                          ? const CircularProgressIndicator()
                          : OutlinedButton.icon(
                              onPressed: _loadNextPage,
                              icon: const Icon(Icons.expand_more),
                              label: const Text('加载下一页'),
                            ),
                    ),
                  );
                }
                final entry = _entries[index];
                final entryTitle = entry['title'] as String? ?? '未命名';
                final author = entry['author'] as String? ?? '';
                final summary = entry['summary'] as String? ?? '';
                final navigationUrl = entry['navigationUrl'] as String? ?? '';
                final acquisitionUrl = entry['acquisitionUrl'] as String? ?? '';
                final downloading = _downloadingUrl == acquisitionUrl;
                final subtitleParts = [
                  if (author.isNotEmpty) author,
                  if (summary.isNotEmpty) summary,
                ];
                if (navigationUrl.isNotEmpty) {
                  return ListTile(
                    leading: const Icon(Icons.folder_outlined),
                    title: Text(entryTitle),
                    subtitle: subtitleParts.isEmpty
                        ? null
                        : Text(
                            subtitleParts.join('\n'),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => OwnOpdsFeedPage(
                            catalogId: widget.catalogId,
                            catalogTitle: entryTitle,
                            url: navigationUrl,
                          ),
                        ),
                      );
                    },
                  );
                }
                return ListTile(
                  leading: const Icon(Icons.menu_book_outlined),
                  title: Text(entryTitle),
                  subtitle: subtitleParts.isEmpty
                      ? null
                      : Text(
                          subtitleParts.join('\n'),
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                        ),
                  trailing: acquisitionUrl.isEmpty
                      ? null
                      : downloading
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : IconButton(
                          tooltip: '下载 EPUB 并加入本地书架',
                          onPressed: () => _download(entry),
                          icon: const Icon(Icons.download_outlined),
                        ),
                );
              },
            ),
    );
  }
}
