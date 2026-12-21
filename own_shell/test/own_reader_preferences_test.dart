import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xbp_shell/own_reader_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('默认字号 18、浅色主题', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await OwnReaderPreferences.loadFontSize(), 18);
    expect(await OwnReaderPreferences.loadTheme(), OwnReaderTheme.light);
  });

  test('字号持久化并夹取 14..30，主题持久化', () async {
    SharedPreferences.setMockInitialValues({});
    await OwnReaderPreferences.saveFontSize(100);
    expect(await OwnReaderPreferences.loadFontSize(), 30);
    await OwnReaderPreferences.saveFontSize(1);
    expect(await OwnReaderPreferences.loadFontSize(), 14);
    await OwnReaderPreferences.saveFontSize(22);
    expect(await OwnReaderPreferences.loadFontSize(), 22);

    await OwnReaderPreferences.saveTheme(OwnReaderTheme.dark);
    expect(await OwnReaderPreferences.loadTheme(), OwnReaderTheme.dark);
  });

  test('损坏数据回落默认', () async {
    SharedPreferences.setMockInitialValues({
      'own_shell_reader_theme': 'unknown',
      'own_shell_reader_font_size': 'bad',
    });
    expect(await OwnReaderPreferences.loadTheme(), OwnReaderTheme.light);
    expect(await OwnReaderPreferences.loadFontSize(), 18);
  });
}
