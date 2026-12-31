import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'core/theme.dart';
import 'screens/splash_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:frontend/services/notification_service.dart';
import 'package:frontend/core/api_constants.dart';
import 'package:frontend/services/sync_service.dart';

final ValueNotifier<ThemeMode> themeNotifier = ValueNotifier(ThemeMode.light);

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      statusBarBrightness: Brightness.light,
    ),
  );
  await Firebase.initializeApp();
  await NotificationService().init();
  await ApiConstants.init();
  final prefs = await SharedPreferences.getInstance();
  final isDarkMode = prefs.getBool('is_dark_mode') ?? false;
  themeNotifier.value = isDarkMode ? ThemeMode.dark : ThemeMode.light;
  final isLoggedIn = prefs.getBool('is_logged_in') ?? false;
  final isOnboarded = await SyncService.isProfileCompletedLocally();
  SyncService.startAutoSync();
  if (isLoggedIn) {
    // Non-blocking initial cloud sync on app launch
    SyncService.syncAll();
  }
  runApp(CareSenseApp(isLoggedIn: isLoggedIn, isOnboarded: isOnboarded));
}

class CareSenseApp extends StatelessWidget {
  final bool isLoggedIn;
  final bool isOnboarded;
  const CareSenseApp({super.key, required this.isLoggedIn, required this.isOnboarded});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeNotifier,
      builder: (_, ThemeMode currentMode, _) {
        return MaterialApp(
          title: 'CareSense',
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: currentMode,
          debugShowCheckedModeBanner: false,
          home: SplashScreen(isOnboarded: isOnboarded),
        );
      },
    );
  }
}