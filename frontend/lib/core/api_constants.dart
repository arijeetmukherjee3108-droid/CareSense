import 'package:shared_preferences/shared_preferences.dart';

class ApiConstants {
  /// Override at compile time via `--dart-define=API_BASE_URL=https://...`
  static const String defaultBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://127.0.0.1:8000',
  );

  static String baseUrl = defaultBaseUrl;

  static String get predictEndpoint => '$baseUrl/screening/predict';
  static String get extractMedsEndpoint => '$baseUrl/meds/extract';
  static String get medsEndpoint => '$baseUrl/meds';
  static String get medsSyncEndpoint => '$baseUrl/meds/sync';
  static String get doseLogsEndpoint => '$baseUrl/dose-logs';
  static String get doseLogsSyncEndpoint => '$baseUrl/dose-logs/sync';
  static String get userAccountEndpoint => '$baseUrl/user';
  static String get userDataEndpoint => '$baseUrl/user/data';
  static String get usersSyncEndpoint => '$baseUrl/users/sync';
  static String get usersMeEndpoint => '$baseUrl/users/me';
  static String get usersProfileEndpoint => '$baseUrl/users/profile';
  static String get authCheckEmailEndpoint => '$baseUrl/auth/check-email';
  static String get chatEndpoint => '$baseUrl/chat';

  static Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    baseUrl = prefs.getString('custom_backend_url') ?? defaultBaseUrl;
  }

  static Future<void> updateBaseUrl(String newUrl) async {
    var trimmed = newUrl.trim();
    if (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    baseUrl = trimmed;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('custom_backend_url', trimmed);
  }
}
