import 'package:flutter_test/flutter_test.dart';
import 'package:xbp_shell/original_online_utils.dart';

void main() {
  test('提取原在线搜索书目并按 book_id 去重', () {
    final payload = {
      'code': 0,
      'search_tabs': [
        {
          'title': '综合',
          'data': [
            {
              'book_data': [
                {'book_id': '1', 'book_name': '书一', 'author': '作者一', 'thumb_url': 'https://a/1.jpg'},
                {'book_id': '1', 'book_name': '书一重复'},
              ],
            },
            {'book_data': [{'book_id': '2', 'book_name': '书二'}]},
            {'other': {'book_id': '3', 'book_name': '嵌套书'}},
          ],
        },
      ],
    };
    final books = extractOriginalSearchBooks(payload);
    expect(books.map((b) => b['book_id']).toList(), ['1', '2']);
    expect(books.first['book_name'], '书一');
    expect(originalBookAuthor(books.first), '作者一');
    expect(originalBookCover(books.first), 'https://a/1.jpg');
  });

  test('提取原在线首页书目并限制数量', () {
    final payload = {
      'data': {
        'tab_item': [
          {
            'cell_data': [
              {'book_data': [{'book_id': 'a', 'book_name': '甲', 'category': '玄幻'}]},
            ],
          },
        ],
        'more': {
          'book_id': 'b',
          'book_name': '乙',
          'abstract': '简介乙',
        },
      },
    };
    final books = extractOriginalBooks(payload, limit: 1);
    expect(books.length, 1);
    expect(books.first['book_name'], '甲');
    final all = extractOriginalBooks(payload, limit: 10);
    expect(all.map((b) => b['book_id']).toList(), ['a', 'b']);
    expect(originalBookCategory(all.first), '玄幻');
    expect(originalBookAbstract(all.last), '简介乙');
  });

  test('提取原在线详情与目录', () {
    final info = extractOriginalBookInfo({
      'data': {
        'book_id': '123',
        'book_name': '测试书',
        'author': '作者',
        'abstract': '简介',
        'category': '都市',
        'chapter_number': 12,
        'thumb_url': 'https://img/cover.jpg',
      },
    });
    expect(info['id'], '123');
    expect(info['name'], '测试书');
    expect(info['chapterCount'], '12');
    expect(info['cover'], 'https://img/cover.jpg');
    final chapters = extractOriginalDirectory({
      'data': {
        'item_data_list': [
          {'item_id': 'c1', 'title': '第一章', 'volume_name': '卷一'},
          {'item_id': 'c1', 'title': '重复'},
          {'item_id': 'c2', 'title': ''},
          'bad',
        ],
      },
    });
    expect(chapters.length, 2);
    expect(chapters[0]['id'], 'c1');
    expect(chapters[0]['volume'], '卷一');
    expect(chapters[1]['title'], '第 2 章');
  });

  test('原在线图文 HTML 转纯文本并解码实体', () {
    const html = '<header><div>第1章</div></header><article>'
        '<p>第一段&nbsp;内容</p><p></p>'
        '<p>第二段 &amp; &lt;标签&gt; &#39;引号&#39; &#x4e2d;</p>'
        '<script>alert(1)</script></article>';
    final text = novelHtmlToText(html);
    expect(text, '第1章\n\n第一段 内容\n\n第二段 & <标签> \'引号\' 中');
    expect(
      extractOriginalNovelText({
        'data': {'content': '<p>正文</p>'},
      }),
      '正文',
    );
    expect(extractOriginalNovelText({'data': <String, dynamic>{}}), '');
  });
}
