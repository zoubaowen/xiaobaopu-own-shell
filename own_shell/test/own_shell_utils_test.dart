import 'package:flutter_test/flutter_test.dart';
import 'package:xbp_shell/own_shell_utils.dart';

void main() {
  test('书名从文件名去除扩展名', () {
    expect(titleFromFileName('小宝历险记.txt'), '小宝历险记');
    expect(titleFromFileName('book.epub'), 'book');
    expect(titleFromFileName('a.b.c.txt'), 'a.b.c');
  });

  test('空文件名回退未命名书籍', () {
    expect(titleFromFileName(''), '未命名书籍');
    expect(titleFromFileName('.txt'), '未命名书籍');
    expect(titleFromFileName('  .txt '), '未命名书籍');
  });

  test('核心数组字段转换忽略非对象项', () {
    final items = asMapList([
      {'title': 'A'},
      'bad',
      42,
      {'title': 'B'},
    ]);
    expect(items.length, 2);
    expect(items[1]['title'], 'B');
    expect(asMapList({'not': 'a list'}), isEmpty);
    expect(asMapList(null), isEmpty);
  });

  test('章节标题空值回退第 N 章', () {
    expect(chapterLabel({'title': '第一章'}, 0), '第一章');
    expect(chapterLabel({'title': '   '}, 4), '第 5 章');
    expect(chapterLabel({}, 2), '第 3 章');
  });

  test('TTS 分块：按行切分、空行跳过、长段按标点限制长度且不丢字', () {
    expect(splitOwnTtsChunks('第一段。\n\n  第二段。  \n'), ['第一段。', '第二段。']);
    expect(splitOwnTtsChunks('  \n\n '), isEmpty);
    final content = List.filled(20, '这是一段很长的测试正文，').join();
    final chunks = splitOwnTtsChunks(content, maxChars: 40);
    expect(chunks.length, greaterThan(1));
    expect(chunks.every((chunk) => chunk.isNotEmpty && chunk.length <= 40), isTrue);
    expect(chunks.join(), content);
  });

  test('阅读进度按书归并并生成展示文案', () {
    final map = progressByBook([
      {'bookId': 'b1', 'chapterIndex': 2, 'updatedAt': 30},
      {'bookId': 'b2', 'chapterIndex': 0, 'updatedAt': 20},
      {'bookId': 'b1', 'chapterIndex': 0, 'updatedAt': 10},
      {'bookId': '', 'chapterIndex': 0},
      {'chapterIndex': 1},
    ]);
    expect(map.keys.toSet(), {'b1', 'b2'});
    expect(map['b1']!['chapterIndex'], 2);
    expect(progressLabel(map['b1']!), '读至第 3 章');
    expect(progressLabel({'chapterIndex': 'bad'}), '有阅读进度');
  });

  test('OPDS 分页合并按地址去重并保留原顺序', () {
    final first = [
      {'url': 'https://a/1', 'title': '一'},
      {'url': 'https://a/2', 'title': '二'},
    ];
    final next = [
      {'url': 'https://a/2', 'title': '二（重复）'},
      {'url': 'https://a/3', 'title': '三'},
      {'url': '', 'id': 'id-4', 'title': '四'},
      {'url': '', 'id': 'id-4', 'title': '四（重复）'},
    ];
    final merged = mergeOpdsEntries(first, next);
    expect(merged.map((e) => e['title']).toList(), ['一', '二', '三', '四']);
    expect(first.length, 2);
  });

  test('搜索历史去重置顶、去空白、截断且不改原列表', () {
    final existing = ['旧词', '小说', '   '];
    final next = addSearchHistory(existing, '  小说  ', maxEntries: 2);
    expect(next, ['小说', '旧词']);
    expect(existing, ['旧词', '小说', '   ']);
    expect(addSearchHistory(existing, '   '), ['旧词', '小说', '   ']);
    expect(addSearchHistory(const ['a', 'b'], 'c', maxEntries: 2), ['c', 'a']);
  });

  test('聚合搜索合并结果并附上书源信息', () {
    final sources = [
      {'id': 's1', 'name': '书源一'},
      {'id': 's2', 'name': '书源二'},
      {'id': 's3', 'name': '书源三'},
    ];
    final merged = mergeAggregateSearchResults(sources, [
      [
        {'name': 'A', 'bookUrl': '/a'},
        {'name': 'B', 'bookUrl': '/b'},
      ],
      [
        {'name': 'C', 'bookUrl': '/c'},
      ],
    ]);
    expect(merged.length, 3);
    expect(merged.map((m) => m['name']).toList(), ['A', 'B', 'C']);
    expect(merged[0]['sourceId'], 's1');
    expect(merged[0]['sourceName'], '书源一');
    expect(merged[2]['sourceId'], 's2');
    expect(merged[2]['sourceName'], '书源二');
  });

  test('书架按最近阅读排序，未读书保持原顺序', () {
    final books = [
      {'id': 'a', 'title': 'A'},
      {'id': 'b', 'title': 'B'},
      {'id': 'c', 'title': 'C'},
    ];
    final progress = {
      'a': {'bookId': 'a', 'chapterIndex': 0, 'updatedAt': 100},
      'c': {'bookId': 'c', 'chapterIndex': 1, 'updatedAt': 300},
    };
    final sorted = sortShelfBooksByRecentProgress(books, progress);
    expect(sorted.map((b) => b['id']).toList(), ['c', 'a', 'b']);
    // 不修改调用方传入的列表。
    expect(books.map((b) => b['id']).toList(), ['a', 'b', 'c']);
  });

  test('本地搜索结果标题/副标题/章节判定', () {
    final chapterHit = {
      'bookId': 'b1',
      'bookTitle': '小宝历险记',
      'chapterIndex': 2,
      'chapterTitle': '第三章 归来',
      'matchedIn': 'content',
      'occurrences': 3,
    };
    expect(localSearchResultIsChapter(chapterHit), isTrue);
    expect(localSearchResultTitle(chapterHit), '第三章 归来');
    expect(localSearchResultSubtitle(chapterHit), '《小宝历险记》· 正文匹配 · 3 处');

    final bookHit = {'bookId': 'b1', 'bookTitle': '小宝历险记', 'author': '小宝', 'matchedIn': 'title'};
    expect(localSearchResultIsChapter(bookHit), isFalse);
    expect(localSearchResultTitle(bookHit), '小宝历险记');
    expect(localSearchResultSubtitle(bookHit), '小宝 · 书名匹配');

    expect(localSearchResultTitle({}), '未命名');
  });

  test('听书推进逻辑：优先下一段，最后一段按是否有加载器决定连播/结束', () {
    expect(
      decideOwnTtsAdvance(index: 0, chunkCount: 2, hasNextLoader: true),
      OwnTtsAdvance.nextChunk,
    );
    expect(
      decideOwnTtsAdvance(index: 1, chunkCount: 2, hasNextLoader: true),
      OwnTtsAdvance.loadNextChapter,
    );
    expect(
      decideOwnTtsAdvance(index: 1, chunkCount: 2, hasNextLoader: false),
      OwnTtsAdvance.stop,
    );
  });
}
