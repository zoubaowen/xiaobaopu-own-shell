import 'package:shared_preferences/shared_preferences.dart';

/// 自研独立壳阅读器主题。
enum OwnReaderTheme { light, sepia, dark }

/// 自研独立壳阅读排版偏好（只影响 own_shell 的阅读页）。
class OwnReaderPreferences {
  static const _fontSizeKey = 'own_shell_reader_font_size';
  static const _themeKey = 'own_shell_reader_theme';
  static const double defaultFontSize = 18;
  static const double minFontSize = 14;
  static const double maxFontSize = 30;

  static Future<double> loadFontSize() async {
    final preferences = await SharedPreferences.getInstance();
    final saved = preferences.get(_fontSizeKey);
    if (saved is num) {
      return saved.toDouble().clamp(minFontSize, maxFontSize);
    }
    return defaultFontSize;
  }

  static Future<void> saveFontSize(double value) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setDouble(
      _fontSizeKey,
      value.clamp(minFontSize, maxFontSize),
    );
  }

  static Future<OwnReaderTheme> loadTheme() async {
    final preferences = await SharedPreferences.getInstance();
    final saved = preferences.getString(_themeKey);
    return OwnReaderTheme.values.firstWhere(
      (theme) => theme.name == saved,
      orElse: () => OwnReaderTheme.light,
    );
  }

  static Future<void> saveTheme(OwnReaderTheme theme) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_themeKey, theme.name);
  }

  static String labelOf(OwnReaderTheme theme) {
    return switch (theme) {
      OwnReaderTheme.light => '浅色',
      OwnReaderTheme.sepia => '护眼',
      OwnReaderTheme.dark => '深色',
    };
  }
}
