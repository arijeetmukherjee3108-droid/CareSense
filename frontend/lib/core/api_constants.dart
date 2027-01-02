import 'package:shared_preferences/shared_preferences.dart';

class ApiConstants {
  /// Override at compile time via `--dart-define=API_BASE_URL=https://...`
  static const String defaultBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue:
        'https://arijeetmukherjee3108-droid--caresense-api-fastapi-app.us-east.modal.run',
  );

  /// Standard timeout for lightweight sync/profile endpoints (handles cold starts).
  static const Duration syncTimeout = Duration(seconds: 30);

  /// Extended timeout for ML, OCR, and RAG chat endpoints on serverless cold starts.
  static const Duration mlTimeout = Duration(seconds: 60);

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
    // Clear any legacy custom backend URL saved by old Developer Settings so
    // existing installs never stay stuck on a stale local/LAN/tunnel address.
    if (prefs.containsKey('custom_backend_url')) {
      await prefs.remove('custom_backend_url');
    }
    baseUrl = defaultBaseUrl;
  }
}
