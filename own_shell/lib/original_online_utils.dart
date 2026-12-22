import 'dart:convert';

/// 原作者在线接口返回值的纯解析工具（不依赖 Flutter/原生库，便于单测）。

String _asText(dynamic value) => value == null ? '' : value.toString();

/// 从任意层级里收集带 book_id + book_name 的书目条目，并按 book_id 去重。
List<Map<String, dynamic>> extractOriginalBooks(dynamic node, {int limit = 80}) {
  final result = <Map<String, dynamic>>[];
  final seen = <String>{};
  void visit(dynamic value, int depth) {
    if (depth > 12 || result.length >= limit) return;
    if (value is Map) {
      final id = _asText(value['book_id']).trim();
      final name = _asText(value['book_name']).trim();
      if (id.isNotEmpty && name.isNotEmpty && seen.add(id)) {
        result.add(Map<String, dynamic>.from(value));
        if (result.length >= limit) return;
      }
      // 优先遍历 book_data / cell_data 等常见列表，但也会递归其余字段。
      for (final key in const ['book_data', 'cell_data', 'data', 'item_list', 'book_list']) {
        final child = value[key];
        if (child is List || child is Map) visit(child, depth + 1);
      }
      for (final entry in value.entries) {
        if (const ['book_data', 'cell_data', 'data', 'item_list', 'book_list'].contains(entry.key)) {
          continue;
        }
        final child = entry.value;
        if (child is Map || child is List) visit(child, depth + 1);
      }
    } else if (value is List) {
      for (final child in value) {
        visit(child, depth + 1);
        if (result.length >= limit) return;
      }
    }
  }
  visit(node, 0);
  return result;
}

/// 搜索结果中只取 book_data 列表里的书（避免把推荐/作者等其他带 book_name 的对象混入）。
List<Map<String, dynamic>> extractOriginalSearchBooks(dynamic searchResponse) {
  final result = <Map<String, dynamic>>[];
  final seen = <String>{};
  void collectBooks(dynamic node, int depth) {
    if (depth > 12) return;
    if (node is Map) {
      final bookData = node['book_data'];
      if (bookData is List) {
        for (final item in bookData) {
          if (item is! Map) continue;
          final id = _asText(item['book_id']).trim();
          final name = _asText(item['book_name']).trim();
          if (id.isNotEmpty && name.isNotEmpty && seen.add(id)) {
            result.add(Map<String, dynamic>.from(item));
          }
        }
      }
      for (final value in node.values) {
        if (value is Map || value is List) collectBooks(value, depth + 1);
      }
    } else if (node is List) {
      for (final value in node) {
        if (value is Map || value is List) collectBooks(value, depth + 1);
      }
    }
  }
  collectBooks(searchResponse, 0);
  return result;
}

/// 从 detail 的 data 中提取展示用字段。
Map<String, String> extractOriginalBookInfo(Map<String, dynamic> detailPayload) {
  final raw = detailPayload['data'];
  final data = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
  String pick(List<String> keys) {
    for (final key in keys) {
      final value = _asText(data[key]).trim();
      if (value.isNotEmpty && value != 'null') return value;
    }
    return '';
  }
  return {
    'id': pick(['book_id']),
    'name': pick(['book_name', 'title', 'original_book_name']),
    'author': pick(['author', 'author_name']),
    'abstract': pick(['abstract', 'book_abstract_v2', 'description', 'intro']),
    'category': pick(['category', 'category_v2', 'complete_category']),
    'cover': pick([
      'thumb_url', 'thumb_uri', 'detail_page_thumb_url', 'expand_thumb_url',
      'audio_thumb_url_hd', 'audio_thumb_uri', 'horiz_thumb_url', 'horiz_thumb_uri',
    ]),
    'chapterCount': pick(['chapter_number', 'chapter_count', 'serial_count']),
    'status': pick(['creation_status', 'serial_status', 'status']),
  };
}

/// 原在线封面字段（搜索/首页条目通用）。
String originalBookCover(Map<String, dynamic> book) {
  for (final key in const [
    'thumb_url', 'thumb_uri', 'detail_page_thumb_url', 'expand_thumb_url',
    'audio_thumb_url_hd', 'audio_thumb_uri', 'horiz_thumb_url', 'horiz_thumb_uri',
    'poster_url', 'cover_url', 'cover_uri',
  ]) {
    final value = _asText(book[key]).trim();
    if (value.startsWith('http://') || value.startsWith('https://')) return value;
  }
  return '';
}

String originalBookAuthor(Map<String, dynamic> book) => _asText(book['author']).trim();

String originalBookAbstract(Map<String, dynamic> book) {
  for (final key in const ['abstract', 'book_abstract_v2', 'book_abstract', 'category']) {
    final value = _asText(book[key]).trim();
    if (value.isNotEmpty && value != 'null') return value;
  }
  return '';
}

String originalBookCategory(Map<String, dynamic> book) => _asText(book['category']).trim();

/// 目录：data.item_data_list 中每项取 item_id/title/volume_name。
List<Map<String, String>> extractOriginalDirectory(Map<String, dynamic> payload) {
  final data = payload['data'];
  if (data is! Map) return const [];
  final list = data['item_data_list'];
  if (list is! List) return const [];
  final result = <Map<String, String>>[];
  final seen = <String>{};
  for (final item in list) {
    if (item is! Map) continue;
    final id = _asText(item['item_id']).trim();
    if (id.isEmpty || !seen.add(id)) continue;
    final title = _asText(item['title']).trim();
    final volume = _asText(item['volume_name']).trim();
    result.add({
      'id': id,
      'title': title.isEmpty ? '第 ${result.length + 1} 章' : title,
      'volume': volume,
    });
  }
  return result;
}

/// 图文正文接口 /api/v1/chapters/{id}/novel 返回 data.content（HTML 片段），转为纯文本。
String extractOriginalNovelText(Map<String, dynamic> payload) {
  final data = payload['data'];
  if (data is! Map) return '';
  final html = _asText(data['content']);
  if (html.trim().isEmpty) return '';
  return novelHtmlToText(html);
}

String novelHtmlToText(String html) {
  var text = html;
  // 段尾换行，保留段落层次。
  text = text.replaceAll(RegExp(r'<\s*br\s*/?>', caseSensitive: false), '\n');
  text = text.replaceAll(RegExp(r'</\s*(p|div|h[1-6]|li|article|section|header)\s*>', caseSensitive: false), '\n');
  // 去掉 script/style 标签内容。
  text = text.replaceAll(RegExp(r'<\s*(script|style)[^>]*>[\s\S]*?<\s*/\s*\1\s*>', caseSensitive: false), '');
  text = text.replaceAll(RegExp(r'<[^>]+>'), '');
  text = text
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'");
  text = text.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
    final code = int.tryParse(m.group(1)!, radix: 16);
    return code == null ? m.group(0)! : String.fromCharCode(code);
  });
  text = text.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
    final code = int.tryParse(m.group(1)!);
    return code == null ? m.group(0)! : String.fromCharCode(code);
  });
  final lines = <String>[];
  for (final raw in text.split('\n')) {
    final line = raw.replaceAll('\u00a0', ' ').trim();
    if (line.isEmpty) {
      if (lines.isNotEmpty && lines.last.isNotEmpty) lines.add('');
    } else {
      lines.add(line);
    }
  }
  while (lines.isNotEmpty && lines.last.isEmpty) {
    lines.removeLast();
  }
  return lines.join('\n');
}

/// 诊断/测试用：JSON 字符串转 Map（不抛格式错误）。
Map<String, dynamic>? decodeJsonMap(String text) {
  try {
    final value = jsonDecode(text);
    return value is Map ? Map<String, dynamic>.from(value) : null;
  } catch (_) {
    return null;
  }
}
