import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/pages/own_core_listen_page.dart';

void main() {
  test('短文本按行分块并跳过空行', () {
    expect(
      splitOwnTtsChunks('第一段。\n\n  第二段。  \n'),
      ['第一段。', '第二段。'],
    );
  });

  test('空内容返回空列表', () {
    expect(splitOwnTtsChunks('  \n\n  '), isEmpty);
  });

  test('长段落按标点和最大长度切分，内容不丢失', () {
    final content = List.filled(20, '这是一段很长的测试正文，').join();
    final chunks = splitOwnTtsChunks(content, maxChars: 40);
    expect(chunks.length, greaterThan(1));
    expect(chunks.every((chunk) => chunk.isNotEmpty), isTrue);
    expect(chunks.every((chunk) => chunk.length <= 40), isTrue);
    expect(chunks.join(), content);
  });

  test('朗读推进逻辑：优先下一段，最后一段按是否有加载器决定连播/结束', () {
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
