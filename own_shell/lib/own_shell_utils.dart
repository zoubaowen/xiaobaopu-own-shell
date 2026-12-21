/// 独立壳听书自动连播的下一章内容。
class OwnTtsChapter {
  const OwnTtsChapter({required this.title, required this.content});

  final String title;
  final String content;
}

enum OwnTtsAdvance { nextChunk, loadNextChapter, stop }

/// 决定当前段朗读完成后下一步做什么（纯逻辑，便于单测）。
OwnTtsAdvance decideOwnTtsAdvance({
  required int index,
  required int chunkCount,
  required bool hasNextLoader,
}) {
  if (index + 1 < chunkCount) return OwnTtsAdvance.nextChunk;
  if (hasNextLoader) return OwnTtsAdvance.loadNextChapter;
  return OwnTtsAdvance.stop;
}

/// 把核心 JSON 响应里的数组字段安全转换为 `List<Map<String, dynamic>>`。
List<Map<String, dynamic>> asMapList(Object? value) {
  if (value is! List) return const [];
  return value.whereType<Map<String, dynamic>>().toList();
}

/// 章节标题：优先用核心返回的 title，否则回退「第 N 章」。
String chapterLabel(Map<String, dynamic> chapter, int fallbackIndex) {
  final title = chapter['title'] as String?;
  if (title != null && title.trim().isNotEmpty) return title;
  return '第 ${fallbackIndex + 1} 章';
}

/// 把正文切成适合 TTS 朗读的短段：优先按换行/标点切，每段不超过 [maxChars]。
List<String> splitOwnTtsChunks(String content, {int maxChars = 120}) {
  final chunks = <String>[];
  for (final rawLine in content.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    if (line.length <= maxChars) {
      chunks.add(line);
      continue;
    }
    final buffer = StringBuffer();
    for (final rune in line.runes) {
      final char = String.fromCharCode(rune);
      buffer.write(char);
      final isPunctuation = '。！？!?；;，,'.contains(char);
      if (buffer.length >= maxChars || (isPunctuation && buffer.length >= 30)) {
        chunks.add(buffer.toString());
        buffer.clear();
      }
    }
    final rest = buffer.toString().trim();
    if (rest.isNotEmpty) chunks.add(rest);
  }
  return chunks;
}

/// 把核心返回的进度列表按 bookId 归并；同一本书只保留最新一条（列表已按时间倒序）。
Map<String, Map<String, dynamic>> progressByBook(
  List<Map<String, dynamic>> progressList,
) {
  final result = <String, Map<String, dynamic>>{};
  for (final item in progressList) {
    final bookId = item['bookId'] as String?;
    if (bookId == null || bookId.isEmpty) continue;
    result.putIfAbsent(bookId, () => item);
  }
  return result;
}

/// 合并 OPDS 分页条目并按地址去重（地址为空时回退 id，再回退标题），保持先后顺序。
List<Map<String, dynamic>> mergeOpdsEntries(
  List<Map<String, dynamic>> existing,
  List<Map<String, dynamic>> more,
) {
  String entryKey(Map<String, dynamic> entry) {
    for (final field in const ['url', 'id', 'title']) {
      final value = (entry[field] as String? ?? '').trim();
      if (value.isNotEmpty) return '$field:$value';
    }
    return '';
  }

  final seen = <String>{};
  final merged = <Map<String, dynamic>>[];
  for (final entry in [...existing, ...more]) {
    final key = entryKey(entry);
    if (key.isNotEmpty && !seen.add(key)) continue;
    merged.add(entry);
  }
  return merged;
}

/// 把一次搜索关键词写入历史：去空白、去重后置顶，最多保留 [maxEntries] 条。
/// 返回新列表，不修改调用方传入的 [existing]。
List<String> addSearchHistory(
  List<String> existing,
  String query, {
  int maxEntries = 12,
}) {
  final trimmed = query.trim();
  if (trimmed.isEmpty || maxEntries <= 0) return List<String>.from(existing);
  final next = <String>[
    trimmed,
    for (final item in existing)
      if (item.trim().isNotEmpty && item.trim() != trimmed) item.trim(),
  ];
  return next.length > maxEntries ? next.sublist(0, maxEntries) : next;
}

/// 聚合多个书源的搜索结果：为每条结果附上 sourceId / sourceName 并合并，
/// 保持「书源顺序 → 各书源结果顺序」。
List<Map<String, dynamic>> mergeAggregateSearchResults(
  List<Map<String, dynamic>> sources,
  List<List<Map<String, dynamic>>> perSourceResults,
) {
  final merged = <Map<String, dynamic>>[];
  for (var i = 0; i < sources.length && i < perSourceResults.length; i++) {
    final sourceId = sources[i]['id'] as String? ?? '';
    final sourceName = sources[i]['name'] as String? ?? '未命名书源';
    for (final item in perSourceResults[i]) {
      merged.add({...item, 'sourceId': sourceId, 'sourceName': sourceName});
    }
  }
  return merged;
}

/// 书架排序：有阅读进度的书按最近阅读时间倒序排前，其余保持原顺序。
List<Map<String, dynamic>> sortShelfBooksByRecentProgress(
  List<Map<String, dynamic>> books,
  Map<String, Map<String, dynamic>> progressByBook,
) {
  final indexed = List<Map<String, dynamic>>.from(books);
  int updatedAt(Map<String, dynamic> book) {
    final id = book['id'] as String?;
    if (id == null) return -1;
    final raw = progressByBook[id]?['updatedAt'];
    return raw is int ? raw : -1;
  }

  indexed.sort((a, b) {
    final cmp = updatedAt(b).compareTo(updatedAt(a));
    if (cmp != 0) return cmp;
    // 同为未读或同一时间：保持原顺序（稳定排序）。
    return books.indexOf(a).compareTo(books.indexOf(b));
  });
  return indexed;
}

/// 目录/书架展示用的进度文案，例如「读至第 3 章」。
String progressLabel(Map<String, dynamic> progress) {
  final index = progress['chapterIndex'];
  if (index is int && index >= 0) return '读至第 ${index + 1} 章';
  return '有阅读进度';
}

/// 本地搜索命中项是否指向某一章节（否则是整本书匹配）。
bool localSearchResultIsChapter(Map<String, dynamic> result) =>
    result['chapterIndex'] is int;

String localSearchResultTitle(Map<String, dynamic> result) {
  final chapterTitle = (result['chapterTitle'] as String? ?? '').trim();
  if (chapterTitle.isNotEmpty) return chapterTitle;
  final bookTitle = (result['bookTitle'] as String? ?? '').trim();
  return bookTitle.isEmpty ? '未命名' : bookTitle;
}

String localSearchResultSubtitle(Map<String, dynamic> result) {
  final bookTitle = result['bookTitle'] as String? ?? '';
  final matchedIn = result['matchedIn'] as String? ?? '';
  final where = switch (matchedIn) {
    'title' => '书名匹配',
    'author' => '作者匹配',
    'chapterTitle' => '章节标题匹配',
    'content' => '正文匹配${result['occurrences'] is int ? ' · ${result['occurrences']} 处' : ''}',
    _ => '匹配',
  };
  if (localSearchResultIsChapter(result)) {
    return '《$bookTitle》· $where';
  }
  final author = result['author'] as String? ?? '';
  return [if (author.isNotEmpty) author, where].join(' · ');
}

/// 从导入文件名生成书名：去掉最后一个扩展名，空名回退「未命名书籍」。
String titleFromFileName(String fileName) {
  final trimmed = fileName.trim();
  if (trimmed.isEmpty) return '未命名书籍';
  final dot = trimmed.lastIndexOf('.');
  final base = dot >= 0 ? trimmed.substring(0, dot) : trimmed;
  final result = base.trim();
  return result.isEmpty ? '未命名书籍' : result;
}
