import 'package:shared_preferences/shared_preferences.dart';

import 'own_shell_utils.dart';

/// 独立壳搜索历史（本地书源搜索/聚合搜索共用），保存在 SharedPreferences。
class OwnSearchHistory {
  OwnSearchHistory._();

  static const String _key = 'own_shell_search_history';
  static const int maxEntries = 12;

  static Future<List<String>> load() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_key) ?? const <String>[];
  }

  static Future<List<String>> add(String query) async {
    final prefs = await SharedPreferences.getInstance();
    final current = prefs.getStringList(_key) ?? const <String>[];
    final next = addSearchHistory(current, query, maxEntries: maxEntries);
    await prefs.setStringList(_key, next);
    return next;
  }

  static Future<List<String>> remove(String query) async {
    final prefs = await SharedPreferences.getInstance();
    final current = prefs.getStringList(_key) ?? const <String>[];
    final next = current.where((item) => item != query).toList();
    await prefs.setStringList(_key, next);
    return next;
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }
}
