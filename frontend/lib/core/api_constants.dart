import 'package:shared_preferences/shared_preferences.dart';

class ApiConstants {
  static String baseUrl = 'http://172.70.99.232:8000';
  
  static String get predictEndpoint => '$baseUrl/screening/predict';
  static String get extractMedsEndpoint => '$baseUrl/meds/extract';
  static String get medsEndpoint => '$baseUrl/meds';
  static String get medsSyncEndpoint => '$baseUrl/meds/sync';
  static String get doseLogsEndpoint => '$baseUrl/dose-logs';
  static String get doseLogsSyncEndpoint => '$baseUrl/dose-logs/sync';
  static String get userDataEndpoint => '$baseUrl/user/data';
  static String get usersSyncEndpoint => '$baseUrl/users/sync';
  static String get usersMeEndpoint => '$baseUrl/users/me';
  static String get usersProfileEndpoint => '$baseUrl/users/profile';
  static String get chatEndpoint => '$baseUrl/chat';

  static Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    baseUrl = prefs.getString('custom_backend_url') ?? 'http://172.70.99.232:8000';
  }

  static Future<void> updateBaseUrl(String newUrl) async {
    if (newUrl.endsWith('/')) {
      newUrl = newUrl.substring(0, newUrl.length - 1);
    }
    baseUrl = newUrl;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('custom_backend_url', newUrl);
  }
}
