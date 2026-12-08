import 'package:shared_preferences/shared_preferences.dart';
import 'package:whatcanicook/core/config.dart';

class BackendConfigRepository {
  static const _keyBaseUrl = 'backend_base_url';

  Future<String> getBaseUrl() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(_keyBaseUrl)?.trim() ?? '';
    if (stored.isNotEmpty) return _normalize(stored);
    return AppConfig.apiBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  }

  Future<void> setBaseUrl(String value) async {
    final prefs = await SharedPreferences.getInstance();
    final normalized = _normalize(value);
    if (normalized.isEmpty) {
      await prefs.remove(_keyBaseUrl);
    } else {
      await prefs.setString(_keyBaseUrl, normalized);
    }
  }

  static String _normalize(String value) {
    var v = value.trim();
    if (v.isEmpty) return '';
    // Allow user to type host:port without scheme for local dev convenience.
    if (!v.contains('://')) {
      v = 'http://$v';
    }
    return v.replaceAll(RegExp(r'/+$'), '');
  }
}
