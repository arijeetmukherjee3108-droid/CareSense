import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'core/theme.dart';
import 'core/user_storage.dart';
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
  final isLoggedIn = prefs.getBool('is_logged_in') ?? false;
  final isDarkMode = isLoggedIn
      ? (prefs.getBool(UserStorage.key('is_dark_mode')) ??
          prefs.getBool('is_dark_mode') ??
          false)
      : (prefs.getBool('is_dark_mode') ?? false);
  themeNotifier.value = isDarkMode ? ThemeMode.dark : ThemeMode.light;
  SystemChrome.setSystemUIOverlayStyle(
    _systemOverlayStyleForBrightness(
      isDarkMode ? Brightness.dark : Brightness.light,
    ),
  );
  final isOnboarded = await SyncService.isProfileCompletedLocally();
  SyncService.startAutoSync();
  if (isLoggedIn) {
    // Non-blocking initial cloud sync on app launch
    SyncService.syncAll();
  }
  runApp(CareSenseApp(isLoggedIn: isLoggedIn, isOnboarded: isOnboarded));
}

SystemUiOverlayStyle _systemOverlayStyleForBrightness(Brightness brightness) {
  final isDark = brightness == Brightness.dark;
  return isDark
      ? const SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.light,
          statusBarBrightness: Brightness.dark,
          systemNavigationBarColor: Color(0xFF16171C),
          systemNavigationBarIconBrightness: Brightness.light,
          systemNavigationBarDividerColor: Colors.transparent,
          systemNavigationBarContrastEnforced: false,
        )
      : const SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.dark,
          statusBarBrightness: Brightness.light,
          systemNavigationBarColor: Color(0xFFFAF9F4),
          systemNavigationBarIconBrightness: Brightness.dark,
          systemNavigationBarDividerColor: Colors.transparent,
          systemNavigationBarContrastEnforced: false,
        );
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
        final isDark = currentMode == ThemeMode.dark;
        final overlayStyle = _systemOverlayStyleForBrightness(
          isDark ? Brightness.dark : Brightness.light,
        );
        SystemChrome.setSystemUIOverlayStyle(overlayStyle);
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlayStyle,
          child: MaterialApp(
            title: 'CareSense',
            theme: AppTheme.lightTheme,
            darkTheme: AppTheme.darkTheme,
            themeMode: currentMode,
            debugShowCheckedModeBanner: false,
            builder: (context, child) {
              final resolvedStyle = _systemOverlayStyleForBrightness(
                Theme.of(context).brightness,
              );
              SystemChrome.setSystemUIOverlayStyle(resolvedStyle);
              return AnnotatedRegion<SystemUiOverlayStyle>(
                value: resolvedStyle,
                child: child ?? const SizedBox.shrink(),
              );
            },
            home: SplashScreen(isOnboarded: isOnboarded),
          ),
        );
      },
    );
  }
}